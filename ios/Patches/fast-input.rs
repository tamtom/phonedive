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
                let hold = Duration::from_millis(8);
                let gap = Duration::from_millis(u64::from((*inter_key_ms).clamp(4, 40)));
                let mut completed = true;
                for &(usage, shift) in keys {
                    if is_cancelled(id) {
                        completed = false;
                        break;
                    }
                    let mut pressed = BTreeSet::new();
                    pressed.insert(
                        super::KeyboardUsage::new(usage)
                            .map_err(|e| super::classify_hid_error(e.into(), "keyboard_input"))?,
                    );
                    if shift {
                        pressed.insert(
                            super::KeyboardUsage::new(0xE1)
                                .map_err(|e| super::classify_hid_error(e.into(), "keyboard_input"))?,
                        );
                    }
                    cleanup.pressed_keys.insert(usage, if shift { 0x02 } else { 0 });
                    universal_hid
                        .set_keyboard_usages(keyboard_service_id, pressed, None)
                        .await
                        .map_err(|e| super::classify_hid_error(e, "keyboard_input"))?;
                    let still_ok = cancellable_sleep(id, hold).await;
                    universal_hid
                        .set_keyboard_usages(keyboard_service_id, BTreeSet::new(), None)
                        .await
                        .map_err(|e| super::classify_hid_error(e, "keyboard_input"))?;
                    cleanup.pressed_keys.remove(&usage);
                    if !still_ok || !cancellable_sleep(id, gap).await {
                        completed = false;
                        break;
                    }
                }
                Ok(completed)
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
                // Native Cmd+Space over HID keyboard (matches RoamRun / Mobile Dive).
                if is_cancelled(id) {
                    Ok(false)
                } else {
                    let mut pressed = BTreeSet::new();
                    pressed.insert(
                        super::KeyboardUsage::new(0xE3)
                            .map_err(|e| super::classify_hid_error(e.into(), "keyboard_input"))?,
                    );
                    pressed.insert(
                        super::KeyboardUsage::new(0x2C)
                            .map_err(|e| super::classify_hid_error(e.into(), "keyboard_input"))?,
                    );
                    cleanup.pressed_keys.insert(0x2C, 0x08);
                    universal_hid
                        .set_keyboard_usages(keyboard_service_id, pressed, None)
                        .await
                        .map_err(|e| super::classify_hid_error(e, "keyboard_input"))?;
                    let still_ok = cancellable_sleep(id, Duration::from_millis(65)).await;
                    universal_hid
                        .set_keyboard_usages(keyboard_service_id, BTreeSet::new(), None)
                        .await
                        .map_err(|e| super::classify_hid_error(e, "keyboard_input"))?;
                    cleanup.pressed_keys.remove(&0x2C);
                    Ok(still_ok)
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
    }
}
