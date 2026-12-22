// Native on-device iOS Accessibility UI Tree client over RSD DTX
// (`com.apple.accessibility.axAuditDaemon.remoteAXService`, iOS 27+).
//
// Runs strictly decoupled on its own cloned tunnel adapter alongside `quick_launch`,
// so it can never block or stall screenshots, HID input, or app launching.
// Protocol details informed by the MIT-licensed `iphone-cli` (`HyunSeob/iphone-cli`)
// and `Poki` remoteAXService documentation.
mod ax_tree {
    use std::collections::{BTreeMap, HashMap, HashSet};
    use std::io::Cursor;
    use std::sync::{Arc, Mutex, OnceLock};
    use std::time::{Duration, Instant};

    use plist::Value;
    use serde::Serialize;
    use tokio::sync::Notify;

    const SERVICE: &str = "com.apple.accessibility.axAuditDaemon.remoteAXService";
    const SUBSCRIBE: &str = "clientNeedsAccessibility:";
    const PUSH: &str = "processDataFromRemoteDevice:";
    const DEFAULT_ARCHIVE_BUDGET: usize = 400_000;
    const MAX_ARCHIVE_DEPTH: usize = 200;
    const MAX_ELEMENTS: usize = 120;
    /// iOS `remoteAXService` typically waits ~1.1s of quiet before replying to a subscribe;
    /// re-sending within the in-flight window restarts that quiet timer.
    const IN_FLIGHT_DEBOUNCE: Duration = Duration::from_millis(2400);
    const FORCE_MIN_GAP: Duration = Duration::from_millis(400);
    /// Ignore status-bar-only non-interactive chrome in the very top strip.
    const TOP_STATUS_BAR_FRACTION: f64 = 0.056;

    static EPOCH: OnceLock<Instant> = OnceLock::new();
    static WAKE: Notify = Notify::const_new();
    static FORCE_FLAG: Mutex<bool> = Mutex::new(false);
    static REOPEN_FLAG: Mutex<bool> = Mutex::new(false);

    fn mono_ms() -> u64 {
        EPOCH
            .get_or_init(Instant::now)
            .elapsed()
            .as_millis()
            .min(u64::MAX as u128) as u64
    }

    #[derive(Default)]
    struct SharedState {
        available: bool,
        connected: bool,
        front_pid: i32,
        seq: u64,
        arrived_ms: u64,
        asked_at: Option<Instant>,
        answer_due: bool,
        initial: Option<Arc<Dump>>,
        latest_json: String,
        status: String,
    }

    static STATE: Mutex<Option<SharedState>> = Mutex::new(None);

    fn with_state<R>(f: impl FnOnce(&mut SharedState) -> R) -> R {
        let mut guard = STATE.lock().unwrap_or_else(|e| e.into_inner());
        let state = guard.get_or_insert_with(SharedState::default);
        f(state)
    }

    struct Owner;
    impl Owner {
        fn register() -> Option<Self> {
            with_state(|s| {
                if s.available {
                    return None;
                }
                s.available = true;
                s.connected = false;
                s.front_pid = 0;
                s.seq = 0;
                s.arrived_ms = 0;
                s.asked_at = None;
                s.answer_due = false;
                s.initial = None;
                s.latest_json.clear();
                s.status = "connecting".into();
                Some(Self)
            })
        }
    }

    impl Drop for Owner {
        fn drop(&mut self) {
            with_state(|s| {
                s.available = false;
                s.connected = false;
                s.front_pid = 0;
                s.answer_due = false;
                s.asked_at = None;
                s.initial = None;
                s.latest_json.clear();
                s.status = "disconnected".into();
            });
        }
    }

    fn set_status(msg: impl Into<String>) {
        let msg = msg.into();
        with_state(|s| s.status = msg);
    }

    // MARK: - C FFI Exports

    /// True when the active paired iPhone exposes `remoteAXService` and the UI-tree worker is live.
    #[unsafe(no_mangle)]
    pub extern "C" fn phonedive_ax_tree_available() -> bool {
        with_state(|s| s.available)
    }

    /// True only when the DTX accessibility channel is actively subscribed and healthy (false while reconnecting).
    #[unsafe(no_mangle)]
    pub extern "C" fn phonedive_ax_connected() -> bool {
        with_state(|s| s.available && s.connected)
    }

    /// Latest known foreground application PID from `remoteAXService` (`0` when unknown/disconnected).
    #[unsafe(no_mangle)]
    pub extern "C" fn phonedive_ax_front_pid() -> i32 {
        with_state(|s| if s.available && s.connected { s.front_pid } else { 0 })
    }

    /// Drops and immediately reopens the `remoteAXService` DTX channel without touching the paired HID/VPN tunnel.
    #[unsafe(no_mangle)]
    pub extern "C" fn phonedive_ax_reopen() {
        if let Ok(mut flag) = REOPEN_FLAG.lock() {
            *flag = true;
        }
        WAKE.notify_one();
    }

    /// Monotonic millisecond clock shared between Swift mutation markers and Rust dump timestamps.
    #[unsafe(no_mangle)]
    pub extern "C" fn phonedive_ax_tree_now_ms() -> u64 {
        mono_ms()
    }

    /// Request a fresh iOS accessibility tree dump without restarting an in-flight quiet timer
    /// (unless `force` is true and the minimum gap has elapsed). Returns the current snapshot seq.
    #[unsafe(no_mangle)]
    pub extern "C" fn phonedive_ax_tree_request(force: bool) -> u64 {
        let (avail, seq) = with_state(|s| (s.available, s.seq));
        if !avail {
            return 0;
        }
        if force {
            if let Ok(mut f) = FORCE_FLAG.lock() {
                *f = true;
            }
        }
        WAKE.notify_one();
        seq
    }

    /// Monotonic sequence number of the latest parsed UI tree (0 if none received yet).
    #[unsafe(no_mangle)]
    pub extern "C" fn phonedive_ax_tree_seq() -> u64 {
        with_state(|s| if s.available { s.seq } else { 0 })
    }

    /// Monotonic timestamp (ms, same clock as `phonedive_ax_tree_now_ms`) when the latest tree arrived.
    #[unsafe(no_mangle)]
    pub extern "C" fn phonedive_ax_tree_arrived_ms() -> u64 {
        with_state(|s| if s.available { s.arrived_ms } else { 0 })
    }

    /// Copy the latest parsed UI tree JSON (UTF-8).
    /// Returns `-1` when no snapshot exists; if `out` is null returns byte length; else copies up to `cap`.
    #[unsafe(no_mangle)]
    pub unsafe extern "C" fn phonedive_ax_tree_copy_json(out: *mut u8, cap: usize) -> i32 {
        with_state(|s| {
            if !s.available || s.latest_json.is_empty() {
                return -1;
            }
            copy_bytes(s.latest_json.as_bytes(), out, cap)
        })
    }

    /// Copy a short diagnostic status string (UTF-8) for PhoneDive logs and UI status.
    #[unsafe(no_mangle)]
    pub unsafe extern "C" fn phonedive_ax_tree_status_copy(out: *mut u8, cap: usize) -> i32 {
        with_state(|s| {
            let msg = if s.status.is_empty() {
                "idle"
            } else {
                s.status.as_str()
            };
            copy_bytes(msg.as_bytes(), out, cap)
        })
    }

    fn copy_bytes(bytes: &[u8], out: *mut u8, cap: usize) -> i32 {
        let total = bytes.len().min(i32::MAX as usize);
        if out.is_null() {
            return total as i32;
        }
        let n = total.min(cap);
        if n > 0 {
            unsafe {
                std::ptr::copy_nonoverlapping(bytes.as_ptr(), out, n);
            }
        }
        n as i32
    }

    // MARK: - Minimal NSKeyedArchiver Decoder

    #[derive(Debug, Clone, PartialEq)]
    pub(crate) enum Ka {
        Null,
        Bool(bool),
        Int(i64),
        UInt(u64),
        Real(f64),
        Str(String),
        Data(Vec<u8>),
        Array(Vec<Ka>),
        Dict(Vec<(Ka, Ka)>),
        Obj {
            class: String,
            fields: Vec<(String, Ka)>,
        },
    }

    impl Ka {
        fn as_str(&self) -> Option<&str> {
            match self {
                Ka::Str(s) => Some(s),
                _ => None,
            }
        }

        fn as_u64(&self) -> Option<u64> {
            match self {
                Ka::UInt(u) => Some(*u),
                Ka::Int(i) if *i >= 0 => Some(*i as u64),
                Ka::Int(i) => Some(*i as u64),
                Ka::Bool(b) => Some(*b as u64),
                _ => None,
            }
        }

        fn as_i64(&self) -> Option<i64> {
            match self {
                Ka::Int(i) => Some(*i),
                Ka::UInt(u) => i64::try_from(*u).ok(),
                Ka::Bool(b) => Some(*b as i64),
                _ => None,
            }
        }

        fn as_array(&self) -> Option<&[Ka]> {
            match self {
                Ka::Array(a) => Some(a),
                _ => None,
            }
        }

        fn class(&self) -> Option<&str> {
            match self {
                Ka::Obj { class, .. } => Some(class),
                _ => None,
            }
        }

        fn get(&self, name: &str) -> Option<&Ka> {
            match self {
                Ka::Obj { fields, .. } => fields.iter().find(|(k, _)| k == name).map(|(_, v)| v),
                Ka::Dict(entries) => entries
                    .iter()
                    .find(|(k, _)| k.as_str() == Some(name))
                    .map(|(_, v)| v),
                _ => None,
            }
        }

        fn text(&self) -> Option<String> {
            match self {
                Ka::Str(s) => Some(s.clone()),
                Ka::Obj { class, .. } if class.contains("AttributedString") => {
                    self.get("NSString").and_then(|s| s.text())
                }
                _ => None,
            }
        }
    }

    fn looks_like_archive(bytes: &[u8]) -> bool {
        bytes.starts_with(b"bplist00")
    }

    pub(crate) fn decode_archive(bytes: &[u8]) -> Result<Ka, String> {
        decode_archive_budget(bytes, DEFAULT_ARCHIVE_BUDGET)
    }

    fn decode_archive_budget(bytes: &[u8], budget: usize) -> Result<Ka, String> {
        let top = Value::from_reader(Cursor::new(bytes))
            .map_err(|e| format!("not a plist: {e}"))?;
        let dict = top
            .as_dictionary()
            .ok_or_else(|| "archive is not a dictionary".to_string())?;
        let objects = dict
            .get("$objects")
            .and_then(|o| o.as_array())
            .ok_or_else(|| "archive has no $objects".to_string())?;
        let root = dict
            .get("$top")
            .and_then(|t| t.as_dictionary())
            .and_then(|t| t.get("root").or_else(|| t.values().next()))
            .ok_or_else(|| "archive has no $top root".to_string())?;
        let mut r = Resolver {
            objects,
            active: vec![false; objects.len()],
            depth: 0,
            left: budget,
        };
        r.value(root)
    }

    struct Resolver<'a> {
        objects: &'a [Value],
        active: Vec<bool>,
        depth: usize,
        left: usize,
    }

    impl Resolver<'_> {
        fn value(&mut self, v: &Value) -> Result<Ka, String> {
            Ok(match v {
                Value::Uid(u) => return self.object(u.get() as usize),
                Value::Boolean(b) => Ka::Bool(*b),
                Value::Integer(i) => match i.as_signed() {
                    Some(s) => Ka::Int(s),
                    None => Ka::UInt(i.as_unsigned().unwrap_or(0)),
                },
                Value::Real(r) => Ka::Real(*r),
                Value::String(s) => Ka::Str(s.clone()),
                Value::Data(d) => Ka::Data(d.clone()),
                Value::Array(a) => Ka::Array(
                    a.iter()
                        .map(|x| self.value(x))
                        .collect::<Result<Vec<_>, _>>()?,
                ),
                Value::Dictionary(d) => Ka::Dict(
                    d.iter()
                        .map(|(k, x)| Ok((Ka::Str(k.clone()), self.value(x)?)))
                        .collect::<Result<Vec<_>, String>>()?,
                ),
                Value::Date(d) => Ka::Str(d.to_xml_format()),
                _ => Ka::Null,
            })
        }

        fn object(&mut self, index: usize) -> Result<Ka, String> {
            if index == 0 {
                return Ok(Ka::Null);
            }
            let Some(obj) = self.objects.get(index) else {
                return Err(format!("archive points at missing object {index}"));
            };
            let Some(dict) = obj.as_dictionary().filter(|d| d.contains_key("$class")) else {
                return self.value(obj);
            };
            if self.active[index] || self.depth >= MAX_ARCHIVE_DEPTH {
                return Ok(Ka::Null);
            }
            if self.left == 0 {
                return Err("archive unfolds into too many objects".to_string());
            }
            self.left -= 1;
            self.active[index] = true;
            self.depth += 1;
            let out = self.instance(dict);
            self.depth -= 1;
            self.active[index] = false;
            out
        }

        fn class_name(&self, dict: &plist::Dictionary) -> String {
            dict.get("$class")
                .and_then(|c| match c {
                    Value::Uid(u) => self.objects.get(u.get() as usize),
                    _ => None,
                })
                .and_then(|c| c.as_dictionary())
                .and_then(|c| c.get("$classname"))
                .and_then(|n| n.as_string())
                .unwrap_or("")
                .to_string()
        }

        fn list(&mut self, dict: &plist::Dictionary, key: &str) -> Result<Vec<Ka>, String> {
            match dict.get(key).and_then(|v| v.as_array()) {
                Some(items) => items.iter().map(|x| self.value(x)).collect(),
                None => Ok(Vec::new()),
            }
        }

        fn instance(&mut self, dict: &plist::Dictionary) -> Result<Ka, String> {
            let class = self.class_name(dict);
            match class.as_str() {
                "NSArray" | "NSMutableArray" | "NSSet" | "NSMutableSet" | "NSOrderedSet"
                | "NSMutableOrderedSet" => Ok(Ka::Array(self.list(dict, "NS.objects")?)),
                "NSDictionary" | "NSMutableDictionary" => {
                    let keys = self.list(dict, "NS.keys")?;
                    let values = self.list(dict, "NS.objects")?;
                    Ok(Ka::Dict(keys.into_iter().zip(values).collect()))
                }
                "NSString" | "NSMutableString" => {
                    if let Some(s) = dict.get("NS.string").and_then(|s| s.as_string()) {
                        Ok(Ka::Str(s.to_string()))
                    } else if let Some(b) = dict.get("NS.bytes").and_then(|b| b.as_data()) {
                        Ok(Ka::Str(String::from_utf8_lossy(b).into_owned()))
                    } else {
                        Ok(Ka::Str(String::new()))
                    }
                }
                "NSData" | "NSMutableData" => Ok(Ka::Data(
                    dict.get("NS.data")
                        .and_then(|d| d.as_data())
                        .map(|d| d.to_vec())
                        .unwrap_or_default(),
                )),
                _ => {
                    let mut fields = Vec::with_capacity(dict.len());
                    for (k, v) in dict.iter() {
                        if k == "$class" {
                            continue;
                        }
                        fields.push((k.clone(), self.value(v)?));
                    }
                    Ok(Ka::Obj { class, fields })
                }
            }
        }
    }

    // MARK: - iOS Accessibility Attributes & Traits

    mod attrs {
        pub const LABEL: i64 = 3;
        pub const CHILDREN: i64 = 8;
        pub const VISIBLE_CHILDREN: i64 = 9;
        pub const FRAME: i64 = 21;
        pub const HINT: i64 = 23;
        pub const IDENTIFIER: i64 = 25;
        pub const LABEL_PLAIN: i64 = 33;
        pub const ROLE: i64 = 45;
        pub const VALUE: i64 = 53;
        pub const TRAITS: i64 = 77;

        pub mod traits {
            pub const BUTTON: u64 = 1 << 0;
            pub const LINK: u64 = 1 << 1;
            pub const IMAGE: u64 = 1 << 2;
            pub const SELECTED: u64 = 1 << 3;
            pub const KEYBOARD_KEY: u64 = 1 << 5;
            pub const STATIC_TEXT: u64 = 1 << 6;
            pub const NOT_ENABLED: u64 = 1 << 8;
            pub const SEARCH_FIELD: u64 = 1 << 10;
            pub const ADJUSTABLE: u64 = 1 << 12;
            pub const TAB_BAR: u64 = 1 << 15;
            pub const HEADER: u64 = 1 << 16;
            pub const TEXT_ENTRY: u64 = 1 << 18;
            pub const IS_EDITING: u64 = 1 << 21;
            pub const SECURE_TEXT: u64 = 1 << 24;
            pub const BACK_BUTTON: u64 = 1 << 27;
            pub const TAB_BUTTON: u64 = 1 << 28;
            pub const TOGGLE: u64 = 1 << 53;
        }

        pub fn role_name(
            role: Option<i64>,
            bits: u64,
            is_application: bool,
            has_text: bool,
        ) -> &'static str {
            if is_application || role == Some(1) {
                return "application";
            }
            if bits & traits::SECURE_TEXT != 0 {
                return "secure_text_field";
            }
            if bits & traits::SEARCH_FIELD != 0 {
                return "search_field";
            }
            if bits & traits::TEXT_ENTRY != 0 {
                return "text_field";
            }
            if bits & traits::TOGGLE != 0 || role == Some(3) {
                return "switch";
            }
            if bits & traits::KEYBOARD_KEY != 0 {
                return "key";
            }
            if bits & traits::TAB_BUTTON != 0 {
                return "tab";
            }
            if bits & traits::ADJUSTABLE != 0 {
                return "adjustable";
            }
            if bits & traits::LINK != 0 {
                return "link";
            }
            if bits & traits::BUTTON != 0 || role == Some(2) {
                return "button";
            }
            if bits & traits::HEADER != 0 {
                return "header";
            }
            if bits & traits::IMAGE != 0 {
                return "image";
            }
            if bits & traits::STATIC_TEXT != 0 {
                return "text";
            }
            if bits & traits::TAB_BAR != 0 {
                return "tab_bar";
            }
            if has_text { "text" } else { "other" }
        }
    }

    // MARK: - Tree Dump Model & Parser

    const REQ_SINGLE: i64 = 3;
    const REQ_APPLICATION: i64 = 4;
    const REQ_BATCH: i64 = 5;

    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord)]
    struct ObjKey {
        pid: i64,
        object_id: u64,
    }

    impl ObjKey {
        fn from_ka(v: &Ka) -> Option<Self> {
            if v.class() != Some("AXPTranslationObject") {
                return None;
            }
            Some(Self {
                pid: v.get("pid")?.as_i64()?,
                object_id: v.get("objectID")?.as_u64()?,
            })
        }
    }

    #[derive(Debug, Clone, Default)]
    struct RawElement {
        is_application: bool,
        attrs: BTreeMap<i64, Ka>,
        singles: BTreeMap<i64, Ka>,
    }

    #[derive(Debug, Clone, PartialEq, Eq)]
    pub(crate) enum DumpKind {
        Initial,
        Additional,
        Other(String),
    }

    #[derive(Debug, Clone)]
    pub(crate) struct Dump {
        pub(crate) kind: DumpKind,
        applications: Vec<ObjKey>,
        elements: HashMap<ObjKey, RawElement>,
        order: Vec<ObjKey>,
    }

    #[derive(Debug, Clone)]
    pub(crate) enum Payload {
        Dump(Dump),
        Notification,
        Answer,
    }

    fn unwrap_layers(bytes: &[u8]) -> Result<Ka, String> {
        let mut current = decode_archive(bytes)?;
        for _ in 0..4 {
            match current {
                Ka::Data(ref inner) if looks_like_archive(inner) => {
                    current = decode_archive(inner)?;
                }
                _ => return Ok(current),
            }
        }
        Err("too many nested archive layers".to_string())
    }

    impl Payload {
        pub(crate) fn parse(bytes: &[u8]) -> Result<Self, String> {
            let root = unwrap_layers(bytes)?;
            let result = root
                .get("resultData")
                .ok_or_else(|| "payload is not a translator response".to_string())?;
            if result.get("treeDump").is_none() {
                let notification = root
                    .get("notification")
                    .and_then(|n| n.as_i64())
                    .unwrap_or(0);
                if notification != 0 {
                    return Ok(Payload::Notification);
                }
                return Ok(Payload::Answer);
            }
            Dump::from_response(result).map(Payload::Dump)
        }
    }

    impl Dump {
        fn from_response(result: &Ka) -> Result<Self, String> {
            let entries = result
                .get("treeDump")
                .and_then(|t| t.as_array())
                .ok_or_else(|| "payload has no treeDump".to_string())?;
            let kind = match result.get("treeDumpType").and_then(|t| t.as_str()) {
                Some("AXPTreeDumpTypeInitialDump") => DumpKind::Initial,
                Some("AXPTreeDumpTypeAdditionalData") => DumpKind::Additional,
                Some(other) => DumpKind::Other(other.to_string()),
                None => DumpKind::Other(String::new()),
            };

            let mut dump = Dump {
                kind,
                applications: Vec::new(),
                elements: HashMap::new(),
                order: Vec::new(),
            };
            for entry in entries {
                let req = entry
                    .get("associatedRequestType")
                    .and_then(|v| v.as_i64())
                    .unwrap_or(-1);
                let attr = entry.get("attribute").and_then(|v| v.as_i64()).unwrap_or(0);
                let data = entry.get("resultData").unwrap_or(&Ka::Null);
                let subject = entry
                    .get("associatedTranslationObject")
                    .and_then(ObjKey::from_ka);
                match req {
                    REQ_APPLICATION => {
                        if let Some(key) = ObjKey::from_ka(data) {
                            dump.touch(key).is_application = true;
                            if !dump.applications.contains(&key) {
                                dump.applications.push(key);
                            }
                        }
                    }
                    REQ_BATCH => {
                        let (Some(key), Ka::Dict(pairs)) = (subject, data) else {
                            continue;
                        };
                        let el = dump.touch(key);
                        for (k, v) in pairs {
                            if let Some(n) = k.as_i64() {
                                el.attrs.insert(n, v.clone());
                            }
                        }
                    }
                    REQ_SINGLE => {
                        if let Some(key) = subject {
                            dump.touch(key).singles.insert(attr, data.clone());
                        }
                    }
                    _ => {}
                }
            }
            Ok(dump)
        }

        fn touch(&mut self, key: ObjKey) -> &mut RawElement {
            if !self.elements.contains_key(&key) {
                self.order.push(key);
            }
            self.elements.entry(key).or_default()
        }

        pub(crate) fn absorb(&mut self, extra: &Dump) {
            for (key, more) in &extra.elements {
                if let Some(el) = self.elements.get_mut(key) {
                    for (n, v) in &more.attrs {
                        el.attrs.entry(*n).or_insert_with(|| v.clone());
                    }
                    for (n, v) in &more.singles {
                        el.singles.entry(*n).or_insert_with(|| v.clone());
                    }
                }
            }
        }

        pub(crate) fn same_elements(&self, other: &Dump) -> bool {
            self.elements.len() == other.elements.len()
                && self.elements.keys().all(|k| other.elements.contains_key(k))
        }
    }

    // MARK: - Normalized Screen JSON Output for Swift

    #[derive(Debug, Clone, Copy)]
    struct Rect {
        x: f64,
        y: f64,
        w: f64,
        h: f64,
    }

    impl Rect {
        fn parse(s: &str) -> Option<Rect> {
            let nums: Vec<f64> = s
                .split(|c: char| c == '{' || c == '}' || c == ',' || c.is_whitespace())
                .filter(|p| !p.is_empty())
                .map(|p| p.parse::<f64>())
                .collect::<Result<_, _>>()
                .ok()?;
            if nums.len() != 4 || nums.iter().any(|n| !n.is_finite()) {
                return None;
            }
            Some(Rect {
                x: nums[0],
                y: nums[1],
                w: nums[2],
                h: nums[3],
            })
        }

        fn intersects(&self, bw: f64, bh: f64) -> bool {
            let x1 = self.x.max(0.0);
            let y1 = self.y.max(0.0);
            let x2 = (self.x + self.w).min(bw);
            let y2 = (self.y + self.h).min(bh);
            (x2 - x1) >= 2.0 && (y2 - y1) >= 2.0
        }
    }

    #[derive(Debug, Clone, Serialize)]
    pub(crate) struct AxElementJson {
        pub(crate) role: String,
        pub(crate) label: String,
        #[serde(skip_serializing_if = "String::is_empty")]
        pub(crate) value: String,
        #[serde(skip_serializing_if = "String::is_empty")]
        pub(crate) hint: String,
        #[serde(skip_serializing_if = "String::is_empty")]
        pub(crate) identifier: String,
        pub(crate) x: f64,
        pub(crate) y: f64,
        pub(crate) w: f64,
        pub(crate) h: f64,
        pub(crate) clickable: bool,
        pub(crate) editable: bool,
        pub(crate) enabled: bool,
        pub(crate) selected: bool,
        pub(crate) focused: bool,
        #[serde(skip_serializing_if = "Vec::is_empty")]
        pub(crate) flags: Vec<String>,
    }

    #[derive(Debug, Clone, Serialize)]
    pub(crate) struct AxScreenJson {
        pub(crate) seq: u64,
        #[serde(rename = "arrivedMs")]
        pub(crate) arrived_ms: u64,
        pub(crate) width: f64,
        pub(crate) height: f64,
        #[serde(rename = "frontApp")]
        pub(crate) front_app: String,
        pub(crate) keyboard: bool,
        pub(crate) elements: Vec<AxElementJson>,
    }

    fn clean_text(raw: &str, max_chars: usize) -> String {
        let mut out = String::with_capacity(raw.len().min(max_chars));
        let mut last_ws = false;
        for ch in raw.chars() {
            if matches!(ch, '\u{200e}' | '\u{200f}' | '\u{202a}'..='\u{202e}') {
                continue;
            }
            if ch.is_whitespace() {
                if !out.is_empty() && !last_ws {
                    out.push(' ');
                    last_ws = true;
                }
            } else {
                out.push(ch);
                last_ws = false;
            }
            if out.chars().count() >= max_chars {
                break;
            }
        }
        out.trim().to_string()
    }

    fn value_text(v: Option<&Ka>) -> Option<String> {
        Some(match v? {
            Ka::Str(s) => s.clone(),
            other @ Ka::Obj { .. } => other.text()?,
            Ka::Int(i) => i.to_string(),
            Ka::UInt(u) => u.to_string(),
            Ka::Real(r) => {
                if r.fract().abs() < 1e-6 {
                    format!("{:.0}", r)
                } else {
                    format!("{:.2}", r)
                }
            }
            _ => return None,
        })
    }

    fn frame_of(raw: &RawElement) -> Option<Rect> {
        raw.attrs
            .get(&attrs::FRAME)
            .and_then(|v| v.get("NS.rectval"))
            .and_then(|v| v.as_str())
            .and_then(Rect::parse)
    }

    fn children_of(raw: &RawElement) -> Vec<ObjKey> {
        let pick = |n: i64| -> Vec<ObjKey> {
            raw.attrs
                .get(&n)
                .and_then(|v| v.as_array())
                .map(|a| a.iter().filter_map(ObjKey::from_ka).collect())
                .unwrap_or_default()
        };
        let visible = pick(attrs::VISIBLE_CHILDREN);
        if visible.is_empty() {
            pick(attrs::CHILDREN)
        } else {
            visible
        }
    }

    fn round1(v: f64) -> f64 {
        (v * 10.0).round() / 10.0
    }

    pub(crate) fn build_screen(dump: &Dump, seq: u64, arrived_ms: u64) -> AxScreenJson {
        let mut width: f64 = 0.0;
        let mut height: f64 = 0.0;
        let mut front_app = String::new();

        for key in &dump.applications {
            if let Some(raw) = dump.elements.get(key) {
                if let Some(f) = frame_of(raw) {
                    width = width.max(f.x + f.w);
                    height = height.max(f.y + f.h);
                }
                if front_app.is_empty() {
                    if let Some(name) = value_text(raw.attrs.get(&attrs::LABEL))
                        .or_else(|| value_text(raw.attrs.get(&attrs::LABEL_PLAIN)))
                    {
                        let c = clean_text(&name, 60);
                        if !c.is_empty() {
                            front_app = c;
                        }
                    }
                }
            }
        }
        if width < 100.0 || height < 100.0 {
            for raw in dump.elements.values() {
                if let Some(f) = frame_of(raw) {
                    width = width.max(f.x + f.w);
                    height = height.max(f.y + f.h);
                }
            }
        }

        let mut seen: HashSet<ObjKey> = HashSet::new();
        let mut dedup: HashSet<String> = HashSet::new();
        let mut stack: Vec<ObjKey> = dump.applications.iter().rev().copied().collect();
        let mut orphans_pushed = false;
        let mut keyboard = false;
        let mut elements: Vec<AxElementJson> = Vec::new();

        loop {
            let Some(key) = stack.pop() else {
                if !orphans_pushed {
                    orphans_pushed = true;
                    let orphans: Vec<ObjKey> = dump
                        .order
                        .iter()
                        .filter(|k| !seen.contains(k))
                        .copied()
                        .collect();
                    if !orphans.is_empty() {
                        for k in orphans.into_iter().rev() {
                            stack.push(k);
                        }
                        continue;
                    }
                }
                break;
            };
            if !seen.insert(key) {
                continue;
            }
            let Some(raw) = dump.elements.get(&key) else {
                continue;
            };
            for child in children_of(raw).into_iter().rev() {
                stack.push(child);
            }
            if raw.is_application {
                continue;
            }
            let Some(frame) = frame_of(raw) else {
                continue;
            };
            if frame.w < 2.0 || frame.h < 2.0 {
                continue;
            }
            if width > 0.0 && height > 0.0 && !frame.intersects(width, height) {
                continue;
            }

            let bits = raw
                .attrs
                .get(&attrs::TRAITS)
                .and_then(|v| v.as_u64())
                .unwrap_or(0);
            let role_num = raw.attrs.get(&attrs::ROLE).and_then(|v| v.as_i64());

            let raw_label = value_text(raw.attrs.get(&attrs::LABEL))
                .or_else(|| value_text(raw.attrs.get(&attrs::LABEL_PLAIN)))
                .map(|s| clean_text(&s, 90))
                .unwrap_or_default();
            let raw_value = value_text(raw.attrs.get(&attrs::VALUE))
                .map(|s| clean_text(&s, 80))
                .unwrap_or_default();
            let hint = value_text(raw.attrs.get(&attrs::HINT))
                .map(|s| clean_text(&s, 80))
                .unwrap_or_default();
            let identifier = value_text(raw.attrs.get(&attrs::IDENTIFIER))
                .map(|s| clean_text(&s, 64))
                .unwrap_or_default();

            let has_text = !raw_label.is_empty() || !raw_value.is_empty();
            let role = attrs::role_name(role_num, bits, false, has_text);

            let editable = (bits
                & (attrs::traits::TEXT_ENTRY
                    | attrs::traits::SEARCH_FIELD
                    | attrs::traits::SECURE_TEXT))
                != 0;
            let clickable = editable
                || (bits
                    & (attrs::traits::BUTTON
                        | attrs::traits::LINK
                        | attrs::traits::TOGGLE
                        | attrs::traits::TAB_BUTTON
                        | attrs::traits::KEYBOARD_KEY
                        | attrs::traits::ADJUSTABLE
                        | attrs::traits::BACK_BUTTON))
                    != 0
                || matches!(role, "button" | "switch" | "tab" | "link" | "key" | "adjustable");
            let enabled = (bits & attrs::traits::NOT_ENABLED) == 0;
            let selected = (bits & attrs::traits::SELECTED) != 0;
            let focused = (bits & attrs::traits::IS_EDITING) != 0;

            if (bits & attrs::traits::KEYBOARD_KEY) != 0 || role == "key" {
                keyboard = true;
            }

            // Skip unlabeled non-interactive structural wrappers.
            if !clickable && !has_text && hint.is_empty() && identifier.is_empty() {
                continue;
            }
            if role == "other" && !has_text && hint.is_empty() && identifier.is_empty() {
                continue;
            }
            // Skip status bar & Dynamic Island chrome so the agent never taps the clock/battery/Live Activity.
            let mid_y = frame.y + frame.h * 0.5;
            if height > 0.0 && mid_y < height * TOP_STATUS_BAR_FRACTION {
                continue;
            }

            // If label is empty, fall back to a readable hint or identifier for interactive controls
            // (e.g. Calculator display `StandardInputView;value:408` or icon buttons with accessibilityIdentifier).
            let label = if !raw_label.is_empty() {
                raw_label
            } else if !hint.is_empty() && clickable {
                hint.clone()
            } else if !identifier.is_empty() {
                identifier.clone()
            } else {
                String::new()
            };
            if label.is_empty() && raw_value.is_empty() && !editable {
                continue;
            }

            // Deduplicate identical elements at the exact same rounded location.
            let cx_bucket = ((frame.x + frame.w * 0.5) / 8.0).round() as i64;
            let cy_bucket = ((frame.y + frame.h * 0.5) / 8.0).round() as i64;
            let dedup_key = format!("{role}|{label}|{raw_value}|{cx_bucket},{cy_bucket}");
            if !dedup.insert(dedup_key) {
                continue;
            }

            let mut flags = Vec::new();
            if editable {
                flags.push("editable".to_string());
            }
            if focused {
                flags.push("focused".to_string());
            }
            if selected {
                flags.push("selected".to_string());
            }
            if !enabled {
                flags.push("disabled".to_string());
            }
            if (bits & attrs::traits::TOGGLE) != 0 {
                flags.push("toggle".to_string());
            }
            if (bits & attrs::traits::BACK_BUTTON) != 0 {
                flags.push("back".to_string());
            }

            elements.push(AxElementJson {
                role: role.to_string(),
                label,
                value: raw_value,
                hint,
                identifier,
                x: round1(frame.x),
                y: round1(frame.y),
                w: round1(frame.w),
                h: round1(frame.h),
                clickable,
                editable,
                enabled,
                selected,
                focused,
                flags,
            });
            if elements.len() >= MAX_ELEMENTS {
                break;
            }
        }

        // Keep top-to-bottom, left-to-right reading order matching Android & VisionEngine.
        elements.sort_by(|a, b| {
            let ay = a.y + a.h * 0.5;
            let by = b.y + b.h * 0.5;
            if (ay - by).abs() > 14.0 {
                ay.total_cmp(&by)
            } else {
                let ax = a.x + a.w * 0.5;
                let bx = b.x + b.w * 0.5;
                ax.total_cmp(&bx)
            }
        });

        AxScreenJson {
            seq,
            arrived_ms,
            width: round1(width),
            height: round1(height),
            front_app,
            keyboard,
            elements,
        }
    }

    // MARK: - Live RSD DTX Worker

    async fn send_subscribe(
        dtx: &mut idevice::dvt::remote_server::RemoteServerClient<Box<dyn idevice::ReadWrite>>,
    ) -> Result<(), idevice::IdeviceError> {
        use idevice::dvt::message::AuxValue;
        dtx.call_method(
            0,
            Some(SUBSCRIBE),
            Some(vec![AuxValue::archived_value(true)]),
            false,
        )
        .await
    }

    pub(crate) fn primary_front_pid(dump: &Dump) -> i32 {
        for key in &dump.applications {
            if key.pid > 0 && key.pid <= i64::from(i32::MAX) {
                return key.pid as i32;
            }
        }
        for key in &dump.order {
            if key.pid > 0 && key.pid <= i64::from(i32::MAX) {
                return key.pid as i32;
            }
        }
        0
    }

    fn store_dump(dump: Dump) {
        if dump.elements.is_empty() || dump.applications.is_empty() {
            return;
        }
        let arrived_ms = mono_ms();
        let pid = primary_front_pid(&dump);
        match dump.kind {
            DumpKind::Initial => {
                let initial_arc = Arc::new(dump);
                let next_seq = with_state(|s| s.seq.saturating_add(1).max(1));
                let screen = build_screen(&initial_arc, next_seq, arrived_ms);
                let elem_count = screen.elements.len();
                let Ok(json) = serde_json::to_string(&screen) else {
                    return;
                };
                with_state(|s| {
                    s.seq = next_seq;
                    s.arrived_ms = arrived_ms;
                    if pid > 0 {
                        s.front_pid = pid;
                    }
                    s.initial = Some(initial_arc);
                    s.latest_json = json;
                    s.answer_due = false;
                    s.status = format!("live ({elem_count} elems, app={})", screen.front_app);
                });
            }
            DumpKind::Additional => {
                let snapshot = with_state(|s| {
                    s.initial
                        .clone()
                        .map(|init| (s.seq, s.arrived_ms, init))
                });
                let Some((seq, prev_arrived, initial)) = snapshot else {
                    return;
                };
                if !initial.same_elements(&dump) {
                    return;
                }
                let mut merged = (*initial).clone();
                merged.absorb(&dump);
                let screen = build_screen(&merged, seq, prev_arrived);
                let Ok(json) = serde_json::to_string(&screen) else {
                    return;
                };
                with_state(|s| {
                    if s.seq == seq {
                        s.latest_json = json;
                    }
                });
            }
            DumpKind::Other(_) => {}
        }
    }

    /// Background RSD accessibility tree worker. Runs pinned alongside `quick_launch::serve`
    /// and never returns while the session stays connected.
    pub(super) async fn serve(
        mut adapter: super::tcp::handle::AdapterHandle,
        handshake: super::RsdHandshake,
    ) {
        use idevice::dvt::{message::AuxValue, remote_server::RemoteServerClient};
        use tokio::time::timeout;

        let Some(port) = handshake.services.get(SERVICE).map(|s| s.port) else {
            set_status("service_unavailable");
            return std::future::pending().await;
        };
        let Some(_owner) = Owner::register() else {
            return std::future::pending().await;
        };

        loop {
            set_status("connecting");
            let stream = match timeout(Duration::from_millis(3000), adapter.connect(port)).await {
                Ok(Ok(s)) => s,
                Ok(Err(e)) => {
                    set_status(format!("connect_err: {e}"));
                    tokio::select! {
                        _ = tokio::time::sleep(Duration::from_millis(1500)) => {}
                        _ = WAKE.notified() => {}
                    }
                    continue;
                }
                Err(_) => {
                    set_status("connect_timeout");
                    tokio::select! {
                        _ = tokio::time::sleep(Duration::from_millis(1500)) => {}
                        _ = WAKE.notified() => {}
                    }
                    continue;
                }
            };

            let mut dtx = RemoteServerClient::with_label(stream, "phonedive-ax");
            if let Err(e) = timeout(Duration::from_millis(2000), send_subscribe(&mut dtx)).await {
                set_status(format!("subscribe_timeout: {e}"));
                tokio::time::sleep(Duration::from_millis(1000)).await;
                continue;
            }
            with_state(|s| {
                s.connected = true;
                s.asked_at = Some(Instant::now());
                s.answer_due = true;
                s.status = "subscribed".into();
            });

            loop {
                tokio::select! {
                    _ = WAKE.notified() => {
                        let reopen = REOPEN_FLAG.lock().map(|mut r| {
                            let v = *r;
                            *r = false;
                            v
                        }).unwrap_or(false);
                        if reopen {
                            set_status("reopening");
                            break;
                        }
                        let force = FORCE_FLAG.lock().map(|mut f| {
                            let v = *f;
                            *f = false;
                            v
                        }).unwrap_or(false);
                        let should_send = with_state(|s| {
                            let elapsed = s.asked_at.map(|t| t.elapsed()).unwrap_or(Duration::MAX);
                            if force {
                                elapsed >= FORCE_MIN_GAP
                            } else if s.answer_due && elapsed < IN_FLIGHT_DEBOUNCE {
                                false
                            } else {
                                elapsed >= FORCE_MIN_GAP
                            }
                        });
                        if should_send {
                            match timeout(Duration::from_millis(1500), send_subscribe(&mut dtx)).await {
                                Ok(Ok(())) => {
                                    with_state(|s| {
                                        s.asked_at = Some(Instant::now());
                                        s.answer_due = true;
                                    });
                                }
                                _ => {
                                    set_status("subscribe_broken");
                                    break;
                                }
                            }
                        }
                    }
                    msg = dtx.read_message(0) => {
                        let Ok(msg) = msg else {
                            set_status("dtx_eof");
                            break;
                        };
                        let is_push = matches!(&msg.data, Some(Value::String(s)) if s == PUSH);
                        if !is_push {
                            continue;
                        }
                        let Some(AuxValue::Array(bytes)) =
                            msg.aux.and_then(|a| a.values.into_iter().next())
                        else {
                            continue;
                        };
                        let parsed = tokio::task::spawn_blocking(move || Payload::parse(&bytes)).await;
                        match parsed {
                            Ok(Ok(Payload::Dump(dump))) => {
                                store_dump(dump);
                            }
                            Ok(Ok(Payload::Notification)) | Ok(Ok(Payload::Answer)) => {}
                            Ok(Err(e)) => {
                                set_status(format!("parse_err: {e}"));
                            }
                            Err(_) => {}
                        }
                    }
                }
            }

            with_state(|s| {
                s.connected = false;
                s.answer_due = false;
            });
            tokio::select! {
                _ = tokio::time::sleep(Duration::from_millis(1000)) => {}
                _ = WAKE.notified() => {}
            }
        }
    }

    // MARK: - Unit Tests

    #[cfg(test)]
    mod tests {
        use super::*;
        use plist::{Dictionary, Uid};

        fn make_archive(objects: Vec<Value>) -> Vec<u8> {
            let mut top = Dictionary::new();
            top.insert("root".into(), Value::Uid(Uid::new(1)));
            let mut d = Dictionary::new();
            d.insert("$archiver".into(), "NSKeyedArchiver".into());
            d.insert("$version".into(), Value::Integer(100_000.into()));
            d.insert("$top".into(), Value::Dictionary(top));
            d.insert("$objects".into(), Value::Array(objects));
            let mut out = Vec::new();
            Value::Dictionary(d).to_writer_binary(&mut out).unwrap();
            out
        }

        fn make_class(name: &str) -> Value {
            let mut d = Dictionary::new();
            d.insert("$classname".into(), name.into());
            Value::Dictionary(d)
        }

        fn rect_ka(s: &str) -> Ka {
            Ka::Obj {
                class: "NSValue".into(),
                fields: vec![("NS.rectval".into(), Ka::Str(s.into()))],
            }
        }

        fn obj_ka(k: ObjKey) -> Ka {
            Ka::Obj {
                class: "AXPTranslationObject".into(),
                fields: vec![
                    ("pid".into(), Ka::Int(k.pid)),
                    ("objectID".into(), Ka::UInt(k.object_id)),
                ],
            }
        }

        #[test]
        fn decodes_nested_nsdata_keyed_archive_and_filters_cycles() {
            let mut inner_dict = Dictionary::new();
            inner_dict.insert("$class".into(), Value::Uid(Uid::new(4)));
            inner_dict.insert("NS.keys".into(), Value::Array(vec![Value::Uid(Uid::new(2))]));
            inner_dict.insert("NS.objects".into(), Value::Array(vec![Value::Uid(Uid::new(3))]));
            let inner = make_archive(vec![
                "$null".into(),
                Value::Dictionary(inner_dict),
                Value::Integer(3.into()),
                "Wi-Fi".into(),
                make_class("NSDictionary"),
            ]);
            let mut data_obj = Dictionary::new();
            data_obj.insert("$class".into(), Value::Uid(Uid::new(2)));
            data_obj.insert("NS.data".into(), Value::Data(inner));
            let outer = make_archive(vec![
                "$null".into(),
                Value::Dictionary(data_obj),
                make_class("NSData"),
            ]);
            let decoded = unwrap_layers(&outer).unwrap();
            let Ka::Dict(entries) = decoded else {
                panic!("expected Dict, got {decoded:?}");
            };
            assert_eq!(entries.len(), 1);
            assert_eq!(entries[0].0, Ka::Int(3));
            assert_eq!(entries[0].1, Ka::Str("Wi-Fi".into()));
        }

        #[test]
        fn builds_normalized_ui_tree_filtering_status_bar_and_offscreen() {
            let app = ObjKey { pid: 100, object_id: 1 };
            let status_time = ObjKey { pid: 100, object_id: 2 };
            let back_btn = ObjKey { pid: 100, object_id: 3 };
            let search = ObjKey { pid: 100, object_id: 4 };
            let toggle = ObjKey { pid: 100, object_id: 5 };
            let offscreen = ObjKey { pid: 100, object_id: 6 };

            let mut raw_app = RawElement { is_application: true, ..Default::default() };
            raw_app.attrs.insert(attrs::LABEL, Ka::Str("Settings".into()));
            raw_app.attrs.insert(attrs::FRAME, rect_ka("{{0, 0}, {430, 932}}"));
            raw_app.attrs.insert(
                attrs::VISIBLE_CHILDREN,
                Ka::Array(vec![
                    obj_ka(status_time),
                    obj_ka(back_btn),
                    obj_ka(search),
                    obj_ka(toggle),
                    obj_ka(offscreen),
                ]),
            );

            let mut raw_status = RawElement::default();
            raw_status.attrs.insert(attrs::LABEL, Ka::Str("9:41".into()));
            raw_status.attrs.insert(attrs::FRAME, rect_ka("{{20, 12}, {44, 18}}"));
            raw_status.attrs.insert(attrs::TRAITS, Ka::UInt(attrs::traits::STATIC_TEXT));

            let mut raw_back = RawElement::default();
            raw_back.attrs.insert(attrs::LABEL, Ka::Str("Back".into()));
            raw_back.attrs.insert(attrs::FRAME, rect_ka("{{16, 62}, {44, 44}}"));
            raw_back.attrs.insert(
                attrs::TRAITS,
                Ka::UInt(attrs::traits::BUTTON | attrs::traits::BACK_BUTTON),
            );

            let mut raw_search = RawElement::default();
            raw_search.attrs.insert(attrs::LABEL, Ka::Str("Search".into()));
            raw_search.attrs.insert(attrs::VALUE, Ka::Str("Wi-Fi".into()));
            raw_search.attrs.insert(attrs::FRAME, rect_ka("{{20, 120}, {390, 36}}"));
            raw_search.attrs.insert(
                attrs::TRAITS,
                Ka::UInt(attrs::traits::SEARCH_FIELD | attrs::traits::IS_EDITING),
            );

            let mut raw_toggle = RawElement::default();
            raw_toggle.attrs.insert(attrs::LABEL, Ka::Str("Airplane Mode".into()));
            raw_toggle.attrs.insert(attrs::VALUE, Ka::Str("0".into()));
            raw_toggle.attrs.insert(attrs::FRAME, rect_ka("{{20, 480}, {390, 48}}"));
            raw_toggle.attrs.insert(
                attrs::TRAITS,
                Ka::UInt(attrs::traits::BUTTON | attrs::traits::TOGGLE),
            );

            let mut raw_offscreen = RawElement::default();
            raw_offscreen.attrs.insert(attrs::LABEL, Ka::Str("Hidden Below".into()));
            raw_offscreen.attrs.insert(attrs::FRAME, rect_ka("{{20, 1200}, {390, 48}}"));
            raw_offscreen.attrs.insert(attrs::TRAITS, Ka::UInt(attrs::traits::BUTTON));

            let entries = vec![
                (app, raw_app),
                (status_time, raw_status),
                (back_btn, raw_back),
                (search, raw_search),
                (toggle, raw_toggle),
                (offscreen, raw_offscreen),
            ];
            let order = entries.iter().map(|(k, _)| *k).collect();
            let mut dump = Dump {
                kind: DumpKind::Initial,
                applications: vec![app],
                elements: entries.into_iter().collect(),
                order,
            };

            // Merge second-pass identifier data.
            let mut extra_toggle = RawElement::default();
            extra_toggle
                .attrs
                .insert(attrs::IDENTIFIER, Ka::Str("AIRPLANE_MODE_SWITCH".into()));
            let extra = Dump {
                kind: DumpKind::Additional,
                applications: vec![app],
                elements: [(toggle, extra_toggle)].into_iter().collect(),
                order: vec![toggle],
            };
            dump.absorb(&extra);

            let screen = build_screen(&dump, 7, 1234);
            assert_eq!(screen.seq, 7);
            assert_eq!(screen.front_app, "Settings");
            assert_eq!((screen.width, screen.height), (430.0, 932.0));
            assert!(!screen.keyboard);
            // Status bar ("9:41") and offscreen ("Hidden Below") must be dropped.
            assert_eq!(screen.elements.len(), 3);
            assert_eq!(screen.elements[0].role, "button");
            assert_eq!(screen.elements[0].label, "Back");
            assert!(screen.elements[0].flags.contains(&"back".to_string()));
            assert_eq!(screen.elements[1].role, "search_field");
            assert_eq!(screen.elements[1].value, "Wi-Fi");
            assert!(screen.elements[1].editable);
            assert!(screen.elements[1].focused);
            assert_eq!(screen.elements[2].role, "switch");
            assert_eq!(screen.elements[2].label, "Airplane Mode");
            assert_eq!(screen.elements[2].value, "0");
            assert_eq!(screen.elements[2].identifier, "AIRPLANE_MODE_SWITCH");
            assert_eq!(primary_front_pid(&dump), 100);
        }

        #[test]
        fn rejects_corrupt_and_empty_payloads_gracefully() {
            assert!(Payload::parse(b"").is_err());
            assert!(Payload::parse(b"not a plist").is_err());
            assert!(Payload::parse(b"bplist00truncated").is_err());
        }
    }
}
