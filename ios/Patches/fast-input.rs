// Native single-call batch ASCII typing, single-call touch path gestures, and
// ScreenCaptureKit PNG-polling pause control for PhoneDive iOS.
//
// Runs inside the active paired HID loop so typing 40 characters or executing a
// 40-point swipe/stroke crosses Swift<->Rust FFI ONCE instead of 40 times, with
// immediate cancellation and guaranteed key/touch release cleanup.
mod fast_input {
    use std::collections::{BTreeSet, VecDeque};
    use std::ffi::CStr;
    use std::os::raw::c_char;
    use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
    use std::sync::Mutex;
    use std::time::Duration;

    use tokio::sync::Notify;

    pub type FastCallback = extern "C" fn(u64, bool);

    #[derive(Clone, Debug, PartialEq)]
    pub(super) struct TouchStep {
        pub(super) x: u16,
        pub(super) y: u16,
        pub(super) delay_ms: u32,
    }

    #[derive(Clone, Copy, Debug, PartialEq, Eq)]
    pub(super) enum FastShortcut {
        Spotlight,
        AppSwitcher,
    }

    pub(super) enum FastOpKind {
        TypeAscii {
            keys: Vec<(u16, bool)>,
            inter_key_ms: u32,
        },
        TypeLayout {
            strokes: Vec<(u16, bool, bool)>,
            inter_key_ms: u32,
        },
        TouchPath {
            steps: Vec<TouchStep>,
            hold_start_ms: u32,
        },
        Shortcut(FastShortcut),
    }

    pub(super) struct FastOp {
        pub(super) id: u64,
        pub(super) kind: FastOpKind,
        callback: Option<FastCallback>,
    }

    impl FastOp {
        pub(super) fn finish(mut self, ok: bool) {
            if let Some(cb) = self.callback.take() {
                cb(self.id, ok);
            }
        }
    }

    impl Drop for FastOp {
        fn drop(&mut self) {
            if let Some(cb) = self.callback.take() {
                cb(self.id, false);
            }
        }
    }

    struct QueueState {
        available: bool,
        next_id: u64,
        cancelled_id: u64,
        queue: VecDeque<FastOp>,
    }

    impl Default for QueueState {
        fn default() -> Self {
            Self {
                available: false,
                next_id: 1,
                cancelled_id: 0,
                queue: VecDeque::new(),
            }
        }
    }

    static STATE: Mutex<Option<QueueState>> = Mutex::new(None);
    static OP_WAKE: Notify = Notify::const_new();
    static CANCEL_WAKE: Notify = Notify::const_new();
    static PNG_PAUSED: AtomicBool = AtomicBool::new(false);
    static PNG_WAKE: Notify = Notify::const_new();
    static ACTIVE_ID: AtomicU64 = AtomicU64::new(0);

    fn with_state<R>(f: impl FnOnce(&mut QueueState) -> R) -> R {
        let mut guard = STATE.lock().unwrap_or_else(|e| e.into_inner());
        let st = guard.get_or_insert_with(QueueState::default);
        f(st)
    }

    pub(super) struct Owner;
    impl Owner {
        pub(super) fn register() -> Option<Self> {
            with_state(|s| {
                if s.available {
                    return None;
                }
                s.available = true;
                s.cancelled_id = 0;
                s.queue.clear();
                ACTIVE_ID.store(0, Ordering::Release);
                Some(Self)
            })
        }
    }

    impl Drop for Owner {
        fn drop(&mut self) {
            let drained: Vec<FastOp> = with_state(|s| {
                s.available = false;
                s.queue.drain(..).collect()
            });
            ACTIVE_ID.store(0, Ordering::Release);
            PNG_PAUSED.store(false, Ordering::Release);
            PNG_WAKE.notify_waiters();
            CANCEL_WAKE.notify_waiters();
            drop(drained);
        }
    }

    #[cfg(test)]
    pub(super) fn png_paused() -> bool {
        PNG_PAUSED.load(Ordering::Acquire)
    }

    pub(super) async fn wait_png_resume() {
        while PNG_PAUSED.load(Ordering::Acquire) {
            PNG_WAKE.notified().await;
        }
    }

    pub(super) fn is_cancelled(id: u64) -> bool {
        with_state(|s| !s.available || s.cancelled_id == id)
    }

    pub(super) async fn next_op() -> FastOp {
        loop {
            if let Some(op) = with_state(|s| s.queue.pop_front()) {
                return op;
            }
            OP_WAKE.notified().await;
        }
    }

    async fn cancellable_sleep(id: u64, dur: Duration) -> bool {
        if dur.is_zero() {
            return !is_cancelled(id);
        }
        let sleep = tokio::time::sleep(dur);
        tokio::pin!(sleep);
        loop {
            if is_cancelled(id) {
                return false;
            }
            tokio::select! {
                biased;
                _ = CANCEL_WAKE.notified() => {
                    if is_cancelled(id) { return false; }
                }
                _ = &mut sleep => return !is_cancelled(id),
            }
        }
    }

    /// Maps printable US-ASCII characters (+ newline/tab) to (HID usage ID, needs Shift).
    pub(super) fn ascii_to_hid(b: u8) -> Option<(u16, bool)> {
        match b {
            b'a'..=b'z' => Some((0x04 + u16::from(b - b'a'), false)),
            b'A'..=b'Z' => Some((0x04 + u16::from(b - b'A'), true)),
            b'1'..=b'9' => Some((0x1E + u16::from(b - b'1'), false)),
            b'0' => Some((0x27, false)),
            b'\n' => Some((0x28, false)),
            b'\t' => Some((0x2B, false)),
            b' ' => Some((0x2C, false)),
            b'-' => Some((0x2D, false)),
            b'_' => Some((0x2D, true)),
            b'=' => Some((0x2E, false)),
            b'+' => Some((0x2E, true)),
            b'[' => Some((0x2F, false)),
            b'{' => Some((0x2F, true)),
            b']' => Some((0x30, false)),
            b'}' => Some((0x30, true)),
            b'\\' => Some((0x31, false)),
            b'|' => Some((0x31, true)),
            b';' => Some((0x33, false)),
            b':' => Some((0x33, true)),
            b'\'' => Some((0x34, false)),
            b'"' => Some((0x34, true)),
            b'`' => Some((0x35, false)),
            b'~' => Some((0x35, true)),
            b',' => Some((0x36, false)),
            b'<' => Some((0x36, true)),
            b'.' => Some((0x37, false)),
            b'>' => Some((0x37, true)),
            b'/' => Some((0x38, false)),
            b'?' => Some((0x38, true)),
            b'!' => Some((0x1E, true)),
            b'@' => Some((0x1F, true)),
            b'#' => Some((0x20, true)),
            b'$' => Some((0x21, true)),
            b'%' => Some((0x22, true)),
            b'^' => Some((0x23, true)),
            b'&' => Some((0x24, true)),
            b'*' => Some((0x25, true)),
            b'(' => Some((0x26, true)),
            b')' => Some((0x27, true)),
            _ => None,
        }
    }

    /// Decodes a 16-bit layout keystroke word (`usage | (shift << 8) | (option << 9)`)
    /// from an iOS-verified CLDR keyboard layout into `(usage, shift, option)`.
    pub(super) fn decode_layout_word(word: u16) -> Option<(u16, bool, bool)> {
        if (word & !0x03FF) != 0 {
            return None;
        }
        let usage = word & 0xFF;
        let valid_usage = matches!(
            usage,
            0x04..=0x27 | 0x28 | 0x2B | 0x2C..=0x38 | 0x64 | 0x87 | 0x89
        );
        if !valid_usage {
            return None;
        }
        let shift = (word & 0x0100) != 0;
        let option = (word & 0x0200) != 0;
        Some((usage, shift, option))
    }

    fn modifier_usages(mods: (bool, bool)) -> Vec<u16> {
        let mut out = Vec::with_capacity(2);
        if mods.0 {
            out.push(0xE1); // Left Shift
        }
        if mods.1 {
            out.push(0xE2); // Left Option
        }
        out
    }

    /// Plans ordered `(pressed_usages, sleep_ms)` HID keyboard reports for any
    /// `(usage, shift, option)` stroke sequence.
    ///
    /// iOS `dtuhidd` scans the 240-bit UniversalHID keyboard bitmap in ascending usage order
    /// (`0x00..0xEF`), so printable keys (`0x04..0x89`, bytes 0..17) are dispatched BEFORE
    /// modifiers (`0xE0..0xE7`, byte 28) if both transition 0->1 in the same report (which
    /// caused `:` (`0x33` + `0xE1`) to type `;`). Always send modifiers (`0xE1` Shift and/or
    /// `0xE2` Option) in their own report first, keep identical modifiers held across
    /// consecutive strokes, release the key while modifiers remain held, and then release
    /// modifiers before changing modifier state.
    pub(super) fn plan_layout_reports(
        strokes: &[(u16, bool, bool)],
        inter_key_ms: u32,
    ) -> Vec<(Vec<u16>, u64)> {
        let hold_ms: u64 = 10;
        let modified_hold_ms: u64 = 12;
        let modifier_settle_ms: u64 = 14;
        let key_release_before_mod_ms: u64 = 8;
        let gap_ms = u64::from(inter_key_ms.clamp(4, 40));

        let mut reports: Vec<(Vec<u16>, u64)> = Vec::with_capacity(strokes.len() * 4);
        let mut held_mods = (false, false);

        for (idx, &(usage, shift, option)) in strokes.iter().enumerate() {
            let want_mods = (shift, option);
            if want_mods != held_mods {
                if want_mods == (false, false) {
                    reports.push((Vec::new(), gap_ms));
                } else {
                    reports.push((modifier_usages(want_mods), modifier_settle_ms));
                }
                held_mods = want_mods;
            }

            if held_mods != (false, false) {
                let mut down = Vec::with_capacity(3);
                down.push(usage);
                down.extend(modifier_usages(held_mods));
                reports.push((down, modified_hold_ms));

                let next_mods = strokes.get(idx + 1).map(|&(_, s, o)| (s, o));
                if next_mods == Some(held_mods) {
                    reports.push((modifier_usages(held_mods), gap_ms));
                } else {
                    reports.push((modifier_usages(held_mods), key_release_before_mod_ms));
                    reports.push((Vec::new(), gap_ms));
                    held_mods = (false, false);
                }
            } else {
                reports.push((vec![usage], hold_ms));
                reports.push((Vec::new(), gap_ms));
            }
        }
        if held_mods != (false, false) {
            reports.push((Vec::new(), 0));
        }
        reports
    }

    /// Plans ordered `(pressed_usages, sleep_ms)` HID keyboard reports for an ASCII string.
    pub(super) fn plan_ascii_reports(keys: &[(u16, bool)], inter_key_ms: u32) -> Vec<(Vec<u16>, u64)> {
        let strokes: Vec<(u16, bool, bool)> = keys.iter().map(|&(u, s)| (u, s, false)).collect();
        plan_layout_reports(&strokes, inter_key_ms)
    }

    /// Plans ordered `(pressed_usages, sleep_ms)` HID keyboard reports for Cmd+Space Spotlight.
    pub(super) fn plan_spotlight_reports() -> Vec<(Vec<u16>, u64)> {
        vec![
            (vec![0xE3], 16),
            (vec![0x2C, 0xE3], 55),
            (vec![0xE3], 10),
            (Vec::new(), 0),
        ]
    }

    async fn run_planned_keyboard_reports(
        id: u64,
        reports: &[(Vec<u16>, u64)],
        universal_hid: &mut super::UniversalHidServiceClient<Box<dyn idevice::ReadWrite>>,
        keyboard_service_id: u64,
        cleanup: &mut super::InputCleanupState,
    ) -> Result<bool, super::PublicFailure> {
        let mut completed = true;
        let mut any_down = false;
        for (usages, sleep_ms) in reports {
            if is_cancelled(id) {
                completed = false;
                break;
            }
            let mut pressed = BTreeSet::new();
            for &u in usages {
                pressed.insert(
                    super::KeyboardUsage::new(u)
                        .map_err(|e| super::classify_hid_error(e.into(), "keyboard_input"))?,
                );
            }
            cleanup.pressed_keys.clear();
            if !usages.is_empty() {
                let mut mods: u8 = 0;
                let mut main_key: Option<u16> = None;
                for &u in usages {
                    if (0xE0..=0xE7).contains(&u) {
                        mods |= 1 << (u - 0xE0);
                    } else {
                        main_key = Some(u);
                    }
                }
                cleanup.pressed_keys.insert(main_key.unwrap_or(usages[0]), mods);
            }
            universal_hid
                .set_keyboard_usages(keyboard_service_id, pressed, None)
                .await
                .map_err(|e| super::classify_hid_error(e, "keyboard_input"))?;
            any_down = !usages.is_empty();
            if *sleep_ms > 0 && !cancellable_sleep(id, Duration::from_millis(*sleep_ms)).await {
                completed = false;
                break;
            }
        }
        if any_down {
            let _ = universal_hid
                .set_keyboard_usages(keyboard_service_id, BTreeSet::new(), None)
                .await;
            cleanup.pressed_keys.clear();
        }
        Ok(completed)
    }

    pub(super) async fn execute(
        op: FastOp,
        universal_hid: &mut super::UniversalHidServiceClient<Box<dyn idevice::ReadWrite>>,
        keyboard_service_id: u64,
        indigo_hid: &mut super::IndigoHidClient<Box<dyn idevice::ReadWrite>>,
        cleanup: &mut super::InputCleanupState,
    ) -> Result<(), super::PublicFailure> {
        let id = op.id;
        ACTIVE_ID.store(id, Ordering::Release);
        let outcome: Result<bool, super::PublicFailure> = match &op.kind {
            FastOpKind::TypeAscii { keys, inter_key_ms } => {
                let reports = plan_ascii_reports(keys, *inter_key_ms);
                run_planned_keyboard_reports(id, &reports, universal_hid, keyboard_service_id, cleanup).await
            }
            FastOpKind::TypeLayout { strokes, inter_key_ms } => {
                let reports = plan_layout_reports(strokes, *inter_key_ms);
                run_planned_keyboard_reports(id, &reports, universal_hid, keyboard_service_id, cleanup).await
            }
            FastOpKind::TouchPath { steps, hold_start_ms } => {
                if steps.len() < 2 {
                    Ok(false)
                } else {
                    let first = &steps[0];
                    cleanup.touch_active = true;
                    universal_hid
                        .send_touch(
                            super::TouchEvent::Down(super::TouchPoint::new(first.x, first.y)),
                            None,
                        )
                        .await
                        .map_err(|e| super::classify_hid_error(e, "touch_input"))?;

                    let mut aborted = false;
                    if *hold_start_ms > 0
                        && !cancellable_sleep(id, Duration::from_millis(u64::from((*hold_start_ms).min(2000)))).await
                    {
                        aborted = true;
                    }
                    if !aborted {
                        for step in &steps[1..] {
                            if is_cancelled(id) {
                                aborted = true;
                                break;
                            }
                            universal_hid
                                .send_touch(
                                    super::TouchEvent::Move(super::TouchPoint::new(step.x, step.y)),
                                    None,
                                )
                                .await
                                .map_err(|e| super::classify_hid_error(e, "touch_input"))?;
                            if step.delay_ms > 0
                                && !cancellable_sleep(
                                    id,
                                    Duration::from_millis(u64::from(step.delay_ms.min(2000))),
                                )
                                .await
                            {
                                aborted = true;
                                break;
                            }
                        }
                    }

                    if aborted {
                        let _ = universal_hid.send_touch(super::TouchEvent::Cancel, None).await;
                        cleanup.touch_active = false;
                        Ok(false)
                    } else {
                        let last = steps.last().unwrap();
                        universal_hid
                            .send_touch(
                                super::TouchEvent::Up(super::TouchPoint::new(last.x, last.y)),
                                None,
                            )
                            .await
                            .map_err(|e| super::classify_hid_error(e, "touch_input"))?;
                        cleanup.touch_active = false;
                        Ok(true)
                    }
                }
            }
            FastOpKind::Shortcut(FastShortcut::Spotlight) => {
                // Native Cmd+Space over HID keyboard with Left Command pressed BEFORE Space
                // so iOS UniversalHID applies 0xE3 (byte 28) before 0x2C (byte 5).
                if is_cancelled(id) {
                    Ok(false)
                } else {
                    let reports = plan_spotlight_reports();
                    run_planned_keyboard_reports(id, &reports, universal_hid, keyboard_service_id, cleanup).await
                }
            }
            FastOpKind::Shortcut(FastShortcut::AppSwitcher) => {
                // Native double-Home press over Indigo HID (matches RoamRun / Mobile Dive).
                if is_cancelled(id) {
                    Ok(false)
                } else {
                    let mut ok = true;
                    for press_idx in 0..2 {
                        if is_cancelled(id) {
                            ok = false;
                            break;
                        }
                        indigo_hid
                            .send_hardware_button(super::HardwareButton::Home, super::ButtonState::Down)
                            .await
                            .map_err(|e| super::classify_hid_error(e, "hardware_button"))?;
                        let held = cancellable_sleep(id, Duration::from_millis(55)).await;
                        indigo_hid
                            .send_hardware_button(super::HardwareButton::Home, super::ButtonState::Up)
                            .await
                            .map_err(|e| super::classify_hid_error(e, "hardware_button"))?;
                        if !held {
                            ok = false;
                            break;
                        }
                        if press_idx == 0 && !cancellable_sleep(id, Duration::from_millis(75)).await {
                            ok = false;
                            break;
                        }
                    }
                    Ok(ok)
                }
            }
        };
        ACTIVE_ID.store(0, Ordering::Release);
        match outcome {
            Ok(ok) => {
                op.finish(ok);
                Ok(())
            }
            Err(err) => {
                op.finish(false);
                Err(err)
            }
        }
    }

    #[unsafe(no_mangle)]
    pub extern "C" fn phonedive_fast_input_available() -> bool {
        with_state(|s| s.available)
    }

    #[unsafe(no_mangle)]
    pub extern "C" fn phonedive_set_png_paused(paused: bool) {
        let prev = PNG_PAUSED.swap(paused, Ordering::AcqRel);
        if prev && !paused {
            PNG_WAKE.notify_waiters();
        }
    }

    #[unsafe(no_mangle)]
    pub extern "C" fn phonedive_type_ascii(
        text_ptr: *const c_char,
        inter_key_ms: u32,
        callback: FastCallback,
    ) -> u64 {
        if text_ptr.is_null() {
            return 0;
        }
        let Ok(raw) = unsafe { CStr::from_ptr(text_ptr) }.to_str() else {
            return 0;
        };
        if raw.is_empty() || raw.len() > 2048 {
            return 0;
        }
        let mut keys = Vec::with_capacity(raw.len());
        for b in raw.bytes() {
            let Some(mapped) = ascii_to_hid(b) else {
                return 0;
            };
            keys.push(mapped);
        }
        let id = with_state(|s| {
            if !s.available {
                return 0;
            }
            let id = s.next_id;
            s.next_id = s.next_id.wrapping_add(1).max(1);
            s.queue.push_back(FastOp {
                id,
                kind: FastOpKind::TypeAscii { keys, inter_key_ms },
                callback: Some(callback),
            });
            id
        });
        if id != 0 {
            OP_WAKE.notify_one();
        }
        id
    }

    /// Types an array of 16-bit CLDR layout HID words (`usage | (shift << 8) | (option << 9)`)
    /// in a single native FFI batch, supporting Arabic and all 115 iOS hardware keyboard layouts.
    #[unsafe(no_mangle)]
    pub extern "C" fn phonedive_type_layout(
        words: *const u16,
        count: usize,
        inter_key_ms: u32,
        callback: FastCallback,
    ) -> u64 {
        if words.is_null() || count == 0 || count > 2048 {
            return 0;
        }
        let raw = unsafe { std::slice::from_raw_parts(words, count) };
        let mut strokes = Vec::with_capacity(count);
        for &w in raw {
            let Some(decoded) = decode_layout_word(w) else {
                return 0;
            };
            strokes.push(decoded);
        }
        let id = with_state(|s| {
            if !s.available {
                return 0;
            }
            let id = s.next_id;
            s.next_id = s.next_id.wrapping_add(1).max(1);
            s.queue.push_back(FastOp {
                id,
                kind: FastOpKind::TypeLayout { strokes, inter_key_ms },
                callback: Some(callback),
            });
            id
        });
        if id != 0 {
            OP_WAKE.notify_one();
        }
        id
    }

    #[unsafe(no_mangle)]
    pub extern "C" fn phonedive_perform_touch_path(
        xs: *const f64,
        ys: *const f64,
        delays_ms: *const u32,
        count: usize,
        hold_start_ms: u32,
        callback: FastCallback,
    ) -> u64 {
        if xs.is_null() || ys.is_null() || delays_ms.is_null() || count < 2 || count > 128 {
            return 0;
        }
        let xs_slice = unsafe { std::slice::from_raw_parts(xs, count) };
        let ys_slice = unsafe { std::slice::from_raw_parts(ys, count) };
        let ds_slice = unsafe { std::slice::from_raw_parts(delays_ms, count) };
        let mut steps = Vec::with_capacity(count);
        for i in 0..count {
            let x = xs_slice[i];
            let y = ys_slice[i];
            if !x.is_finite() || !y.is_finite() {
                return 0;
            }
            steps.push(TouchStep {
                x: x.round().clamp(0.0, f64::from(u16::MAX)) as u16,
                y: y.round().clamp(0.0, f64::from(u16::MAX)) as u16,
                delay_ms: ds_slice[i],
            });
        }
        let id = with_state(|s| {
            if !s.available {
                return 0;
            }
            let id = s.next_id;
            s.next_id = s.next_id.wrapping_add(1).max(1);
            s.queue.push_back(FastOp {
                id,
                kind: FastOpKind::TouchPath { steps, hold_start_ms },
                callback: Some(callback),
            });
            id
        });
        if id != 0 {
            OP_WAKE.notify_one();
        }
        id
    }

    /// Triggers a native HID system shortcut (`1 = spotlight`, `2 = appswitcher`).
    #[unsafe(no_mangle)]
    pub extern "C" fn phonedive_perform_shortcut(kind: u8, callback: FastCallback) -> u64 {
        let shortcut = match kind {
            1 => FastShortcut::Spotlight,
            2 => FastShortcut::AppSwitcher,
            _ => return 0,
        };
        let id = with_state(|s| {
            if !s.available {
                return 0;
            }
            let id = s.next_id;
            s.next_id = s.next_id.wrapping_add(1).max(1);
            s.queue.push_back(FastOp {
                id,
                kind: FastOpKind::Shortcut(shortcut),
                callback: Some(callback),
            });
            id
        });
        if id != 0 {
            OP_WAKE.notify_one();
        }
        id
    }

    #[unsafe(no_mangle)]
    pub extern "C" fn phonedive_cancel_fast_op(id: u64) {
        let dropped: Vec<FastOp> = with_state(|s| {
            if id == 0 {
                let active = ACTIVE_ID.load(Ordering::Acquire);
                if active != 0 {
                    s.cancelled_id = active;
                }
                s.queue.drain(..).collect()
            } else {
                s.cancelled_id = id;
                let mut removed = Vec::new();
                let mut kept = VecDeque::new();
                while let Some(op) = s.queue.pop_front() {
                    if op.id == id {
                        removed.push(op);
                    } else {
                        kept.push_back(op);
                    }
                }
                s.queue = kept;
                removed
            }
        });
        CANCEL_WAKE.notify_waiters();
        drop(dropped);
    }

    #[cfg(test)]
    mod tests {
        use super::*;

        static OWNER_TEST_LOCK: Mutex<()> = Mutex::new(());

        #[test]
        fn maps_all_printable_ascii_to_hid_usages() {
            assert_eq!(ascii_to_hid(b'a'), Some((0x04, false)));
            assert_eq!(ascii_to_hid(b'Z'), Some((0x1D, true)));
            assert_eq!(ascii_to_hid(b'0'), Some((0x27, false)));
            assert_eq!(ascii_to_hid(b' '), Some((0x2C, false)));
            assert_eq!(ascii_to_hid(b'@'), Some((0x1F, true)));
            assert_eq!(ascii_to_hid(b'?'), Some((0x38, true)));
            assert_eq!(ascii_to_hid(b'\n'), Some((0x28, false)));
            for b in 0x20u8..=0x7Eu8 {
                assert!(ascii_to_hid(b).is_some(), "missing HID mapping for byte {b:#x}");
            }
            assert_eq!(ascii_to_hid(0xFF), None);
        }

        #[test]
        fn png_pause_toggles_cleanly() {
            phonedive_set_png_paused(false);
            assert!(!png_paused());
            phonedive_set_png_paused(true);
            assert!(png_paused());
            phonedive_set_png_paused(false);
            assert!(!png_paused());
        }

        #[test]
        fn queue_and_cancel_fire_callback_once() {
            let _lock = OWNER_TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
            static LAST: AtomicU64 = AtomicU64::new(0);
            extern "C" fn cb(id: u64, ok: bool) {
                LAST.store(id * 10 + u64::from(ok), Ordering::SeqCst);
            }
            let _owner = Owner::register().unwrap();
            let text = std::ffi::CString::new("Hello!").unwrap();
            let id = phonedive_type_ascii(text.as_ptr(), 8, cb);
            assert!(id > 0);
            phonedive_cancel_fast_op(id);
            assert_eq!(LAST.load(Ordering::SeqCst), id * 10);

            assert_eq!(phonedive_perform_shortcut(99, cb), 0);
            let sid = phonedive_perform_shortcut(1, cb);
            assert!(sid > 0);
            phonedive_cancel_fast_op(sid);
            assert_eq!(LAST.load(Ordering::SeqCst), sid * 10);
        }

        #[test]
        fn shifted_keys_and_spotlight_press_modifier_before_key() {
            // "is:u" -> colon (0x33 + 0xE1) must emit Shift alone BEFORE (0x33, 0xE1),
            // release 0x33 while keeping 0xE1, then release 0xE1.
            let keys: Vec<(u16, bool)> = "is:u"
                .bytes()
                .map(|b| ascii_to_hid(b).unwrap())
                .collect();
            let seq: Vec<Vec<u16>> = plan_ascii_reports(&keys, 8)
                .into_iter()
                .map(|(u, _)| u)
                .collect();
            assert_eq!(
                seq,
                vec![
                    vec![0x0C],       // i down
                    vec![],           // i up
                    vec![0x16],       // s down
                    vec![],           // s up
                    vec![0xE1],       // Shift down FIRST
                    vec![0x33, 0xE1], // ; down while Shift held -> ':'
                    vec![0xE1],       // ; up while Shift still held
                    vec![],           // Shift up
                    vec![0x18],       // u down
                    vec![],           // u up
                ]
            );

            // Consecutive shifted chars ("AB") keep Shift held across both keys.
            let ab: Vec<(u16, bool)> = "AB".bytes().map(|b| ascii_to_hid(b).unwrap()).collect();
            let ab_seq: Vec<Vec<u16>> = plan_ascii_reports(&ab, 8)
                .into_iter()
                .map(|(u, _)| u)
                .collect();
            assert_eq!(
                ab_seq,
                vec![
                    vec![0xE1],
                    vec![0x04, 0xE1],
                    vec![0xE1],
                    vec![0x05, 0xE1],
                    vec![0xE1],
                    vec![],
                ]
            );

            // Spotlight (Cmd+Space) presses 0xE3 before 0x2C.
            let spot: Vec<Vec<u16>> = plan_spotlight_reports()
                .into_iter()
                .map(|(u, _)| u)
                .collect();
            assert_eq!(
                spot,
                vec![vec![0xE3], vec![0x2C, 0xE3], vec![0xE3], vec![]]
            );
        }

        #[test]
        fn layout_words_decode_validate_and_sequence_shift_option() {
            assert_eq!(decode_layout_word(0x0004), Some((0x04, false, false)));
            assert_eq!(decode_layout_word(0x0133), Some((0x33, true, false)));
            assert_eq!(decode_layout_word(0x0264), Some((0x64, false, true)));
            assert_eq!(decode_layout_word(0x0387), Some((0x87, true, true)));
            assert_eq!(decode_layout_word(0x0404), None); // unknown high modifier bit
            assert_eq!(decode_layout_word(0x00E1), None); // modifier usage as key rejected
            assert_eq!(decode_layout_word(0x0000), None); // reserved usage 0 rejected

            let strokes = vec![
                decode_layout_word(0x0308).unwrap(), // Shift+Option+E
                decode_layout_word(0x0309).unwrap(), // Shift+Option+F (same mods kept held)
                decode_layout_word(0x020A).unwrap(), // Option+G (clean release -> Option first)
                decode_layout_word(0x0004).unwrap(), // plain A
            ];
            let seq: Vec<Vec<u16>> = plan_layout_reports(&strokes, 8)
                .into_iter()
                .map(|(u, _)| u)
                .collect();
            assert_eq!(
                seq,
                vec![
                    vec![0xE1, 0xE2],
                    vec![0x08, 0xE1, 0xE2],
                    vec![0xE1, 0xE2],
                    vec![0x09, 0xE1, 0xE2],
                    vec![0xE1, 0xE2],
                    vec![],
                    vec![0xE2],
                    vec![0x0A, 0xE2],
                    vec![0xE2],
                    vec![],
                    vec![0x04],
                    vec![],
                ]
            );

            static LAYOUT_CB: AtomicU64 = AtomicU64::new(0);
            extern "C" fn cb(id: u64, ok: bool) {
                LAYOUT_CB.store(id * 10 + u64::from(ok), Ordering::SeqCst);
            }
            let _lock = OWNER_TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
            let _owner = Owner::register().unwrap();
            let bad = [0x0404u16];
            assert_eq!(phonedive_type_layout(bad.as_ptr(), bad.len(), 8, cb), 0);
            let good = [0x0133u16, 0x0204u16, 0x0305u16];
            let id = phonedive_type_layout(good.as_ptr(), good.len(), 8, cb);
            assert!(id > 0);
            phonedive_cancel_fast_op(id);
            assert_eq!(LAYOUT_CB.load(Ordering::SeqCst), id * 10);
        }
    }
}
