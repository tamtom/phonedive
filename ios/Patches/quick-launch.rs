// Only the active paired screenshot session may consume a launch or installed-apps request.
// Exposes both direct bundle launch AND real installed iOS app discovery over CoreDevice AppServiceClient.
mod quick_launch {
    use std::ffi::CStr;
    use std::os::raw::c_char;
    use std::sync::atomic::{AtomicBool, Ordering};
    use std::sync::Mutex;
    use std::time::{Duration, Instant};

    use tokio::sync::Notify;
    static WAKE: Notify = Notify::const_new();
    static REFRESH_APPS: AtomicBool = AtomicBool::new(false);

    struct Request {
        picked: Option<Instant>,
        finished: Option<Instant>,
        id: u64,
        bundle: String,
        created: Instant,
        status: i32,
    }
    static SLOT: Mutex<(bool, u64, Option<Request>)> = Mutex::new((false, 0, None));
    static APPS_CACHE: Mutex<(bool, String)> = Mutex::new((false, String::new()));

    pub(super) struct Owner;
    impl Owner {
        pub(super) fn register() -> Option<Self> {
            let mut slot = SLOT.lock().ok()?;
            if slot.0 { return None; }
            slot.0 = true;
            Some(Self)
        }

        pub(super) fn next(&self) -> Option<(u64, String)> {
            let mut slot = SLOT.lock().ok()?;
            let r = slot.2.as_mut()?;
            if r.status != 0 { return None; }
            if r.created.elapsed() > Duration::from_millis(1500) {
                r.status = -1;
                return None;
            }
            r.picked = Some(Instant::now());
            r.status = 2;
            Some((r.id, r.bundle.clone()))
        }
    }
    impl Drop for Owner {
        fn drop(&mut self) {
            if let Ok(mut slot) = SLOT.lock() {
                slot.0 = false;
                slot.2 = None;
            }
            if let Ok(mut apps) = APPS_CACHE.lock() {
                apps.0 = false;
                apps.1.clear();
            }
        }
    }

    fn valid_bundle(s: &str) -> bool {
        s.len() >= 3
            && s.len() <= 160
            && s.contains('.')
            && s.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'.' || b == b'-' || b == b'_')
    }

    fn clean_field(s: &str) -> String {
        s.chars()
            .filter(|c| !matches!(*c, '\t' | '\n' | '\r' | '\u{200e}' | '\u{200f}'))
            .collect::<String>()
            .trim()
            .to_string()
    }

    /// Launch any iOS app by its bundle ID, returning zero when unavailable or invalid.
    #[unsafe(no_mangle)]
    pub extern "C" fn phonedive_launch_bundle(bundle_ptr: *const c_char) -> u64 {
        if bundle_ptr.is_null() { return 0; }
        let Ok(raw) = unsafe { CStr::from_ptr(bundle_ptr) }.to_str() else { return 0 };
        let bundle = raw.trim();
        if !valid_bundle(bundle) { return 0; }
        let Ok(mut slot) = SLOT.lock() else { return 0 };
        if !slot.0 || slot.2.is_some() { return 0; }
        slot.1 = slot.1.wrapping_add(1).max(1);
        slot.2 = Some(Request {
            id: slot.1,
            bundle: bundle.to_string(),
            created: Instant::now(),
            status: 0,
            picked: None,
            finished: None,
        });
        WAKE.notify_one();
        slot.1
    }

    /// Zero pending, one accepted, negative unavailable/connection/rejection/timeout.
    #[unsafe(no_mangle)]
    pub extern "C" fn phonedive_launch_poll(id: u64, clear: bool) -> i32 {
        let Ok(mut slot) = SLOT.lock() else { return -1 };
        let Some(r) = slot.2.as_ref().filter(|r| r.id == id) else { return -1 };
        let status = r.status;
        if clear { slot.2 = None; }
        if status == 2 { 0 } else { status }
    }

    pub(super) fn finish(id: u64, status: i32) {
        if let Ok(mut slot) = SLOT.lock() {
            if let Some(r) = slot.2.as_mut().filter(|r| r.id == id) {
                r.finished = Some(Instant::now());
                r.status = status;
            }
        }
    }

    /// Only advertise the app service when this phone exposes it.
    #[unsafe(no_mangle)]
    pub extern "C" fn phonedive_launch_available() -> bool {
        SLOT.lock().is_ok_and(|slot| slot.0)
    }

    /// Monotonic queue or service time.
    #[unsafe(no_mangle)]
    pub extern "C" fn phonedive_launch_ms(id: u64, service: bool) -> i32 {
        let Ok(slot) = SLOT.lock() else { return -1 };
        let Some(r) = slot.2.as_ref().filter(|r| r.id == id) else { return -1 };
        let Some(picked) = r.picked else { return -1 };
        let elapsed = if service {
            r.finished.unwrap_or_else(Instant::now).duration_since(picked)
        } else { picked.duration_since(r.created) };
        elapsed.as_millis().min(i32::MAX as u128) as i32
    }

    /// Trigger an asynchronous refresh of the installed iOS apps list.
    #[unsafe(no_mangle)]
    pub extern "C" fn phonedive_refresh_apps() -> bool {
        let Ok(slot) = SLOT.lock() else { return false };
        if !slot.0 { return false; }
        REFRESH_APPS.store(true, Ordering::SeqCst);
        WAKE.notify_one();
        true
    }

    /// Copy the cached installed iOS apps list (`DisplayName\tBundleID\n` lines, UTF-8).
    /// Returns `-1` if not loaded yet; if `out` is null, returns total byte length; otherwise copies up to `cap` bytes.
    #[unsafe(no_mangle)]
    pub unsafe extern "C" fn phonedive_installed_apps_copy(out: *mut u8, cap: usize) -> i32 {
        let Ok(cache) = APPS_CACHE.lock() else { return -1 };
        if !cache.0 { return -1; }
        let bytes = cache.1.as_bytes();
        let total = bytes.len().min(i32::MAX as usize);
        if out.is_null() {
            return total as i32;
        }
        let n = total.min(cap);
        if n > 0 {
            unsafe { std::ptr::copy_nonoverlapping(bytes.as_ptr(), out, n); }
        }
        n as i32
    }

    async fn fetch_apps_into_cache(
        client: &mut idevice::core_device::AppServiceClient<Box<dyn idevice::ReadWrite>>,
    ) -> bool {
        use tokio::time::timeout;
        let Ok(Ok(entries)) = timeout(
            Duration::from_millis(3000),
            client.list_apps(false, true, false, false, true),
        )
        .await
        else {
            return false;
        };
        let mut buf = String::with_capacity(entries.len() * 48);
        for app in entries {
            if app.is_hidden || app.is_internal || app.is_app_clip {
                continue;
            }
            let name = clean_field(&app.name);
            let bundle = clean_field(&app.bundle_identifier);
            if !name.is_empty() && !bundle.is_empty() {
                buf.push_str(&name);
                buf.push('\t');
                buf.push_str(&bundle);
                buf.push('\n');
            }
        }
        if let Ok(mut cache) = APPS_CACHE.lock() {
            cache.0 = true;
            cache.1 = buf;
        }
        true
    }

    pub(super) async fn serve(mut adapter: super::tcp::handle::AdapterHandle,
                              mut handshake: super::RsdHandshake) {
        use idevice::{RsdService, core_device::AppServiceClient};
        use tokio::time::timeout;
        if super::require_prepared_service(&handshake, &AppServiceClient::rsd_service_name()).is_err() {
            return std::future::pending().await;
        }
        let Some(owner) = Owner::register() else { return std::future::pending().await };
        let mut client = None;
        let mut apps_loaded = false;
        loop {
            if client.is_none() {
                client = timeout(Duration::from_millis(1200),
                    AppServiceClient::connect_rsd(&mut adapter, &mut handshake)).await.ok().and_then(Result::ok);
            }
            if !apps_loaded || REFRESH_APPS.swap(false, Ordering::SeqCst) {
                if let Some(active) = client.as_mut() {
                    if fetch_apps_into_cache(active).await {
                        apps_loaded = true;
                    } else {
                        client = None;
                    }
                }
            }
            if let Some((id, bundle)) = owner.next() {
                let Some(active) = client.as_mut() else {
                    finish(id, -2);
                    continue;
                };
                let result = timeout(Duration::from_millis(2500),
                    active.launch_application(&bundle, &[], false, false, None, None, None)).await;
                let status = match result {
                    Ok(Ok(_)) => 1,
                    Ok(Err(_)) => -3,
                    Err(_) => -4,
                };
                if status != 1 { client = None; }
                finish(id, status);
                continue;
            }
            WAKE.notified().await;
        }
    }
}
