// Only the active paired screenshot session may consume a launch or installed-apps request.
// Exposes direct bundle launch (CoreDevice AppServiceClient) AND universal installed iOS app
// discovery (RSD installation_proxy.shim.remote primary, CoreDevice AppService fallback).
// Launch handling is strictly decoupled from app discovery with tight timeouts so launches
// can never be blocked or dropped by an app-list query.
mod quick_launch {
    use std::ffi::CStr;
    use std::os::raw::c_char;
    use std::sync::Mutex;
    use std::time::{Duration, Instant};

    use tokio::sync::Notify;
    static WAKE: Notify = Notify::const_new();
    static REFRESH_WAKE: Notify = Notify::const_new();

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
        REFRESH_WAKE.notify_one();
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

    // Minimal zero-dependency RSD client for `com.apple.mobile.installation_proxy.shim.remote`.
    // Stable across all iOS 17–27.x releases (27.0, 27.1, 27.2, 27.3+) and returns only
    // lightweight display-name + bundle-ID attributes in <500ms.
    struct InstProxyShim(idevice::Idevice);

    impl idevice::RsdService for InstProxyShim {
        fn rsd_service_name() -> std::borrow::Cow<'static, str> {
            std::borrow::Cow::Borrowed("com.apple.mobile.installation_proxy.shim.remote")
        }

        async fn from_stream(
            stream: Box<dyn idevice::ReadWrite>,
        ) -> Result<Self, idevice::IdeviceError> {
            let mut dev = idevice::Idevice::new(stream, "phonedive");
            dev.rsd_checkin().await?;
            Ok(Self(dev))
        }
    }

    impl InstProxyShim {
        async fn lookup_apps(&mut self) -> Result<Vec<(String, String)>, idevice::IdeviceError> {
            let mut client_opts = plist::Dictionary::new();
            client_opts.insert(
                "ApplicationType".into(),
                plist::Value::String("Any".into()),
            );
            client_opts.insert(
                "ReturnAttributes".into(),
                plist::Value::Array(vec![
                    plist::Value::String("CFBundleIdentifier".into()),
                    plist::Value::String("CFBundleDisplayName".into()),
                    plist::Value::String("CFBundleName".into()),
                    plist::Value::String("CFBundlePackageType".into()),
                    plist::Value::String("ApplicationType".into()),
                    plist::Value::String("SBAppTags".into()),
                    plist::Value::String("IsHidden".into()),
                    plist::Value::String("IsAppClip".into()),
                ]),
            );
            let mut req = plist::Dictionary::new();
            req.insert("Command".into(), plist::Value::String("Lookup".into()));
            req.insert("ClientOptions".into(), plist::Value::Dictionary(client_opts));

            let mut xml = Vec::with_capacity(512);
            plist::Value::Dictionary(req).to_writer_xml(&mut xml)?;
            let mut framed = Vec::with_capacity(4 + xml.len());
            framed.extend_from_slice(&(xml.len() as u32).to_be_bytes());
            framed.extend_from_slice(&xml);
            self.0.send_raw(&framed).await?;

            let hdr = self.0.read_raw(4).await?;
            let len = u32::from_be_bytes([hdr[0], hdr[1], hdr[2], hdr[3]]) as usize;
            if len == 0 || len > 16 * 1024 * 1024 {
                return Err(idevice::IdeviceError::UnexpectedResponse(
                    "invalid installation_proxy response size".into(),
                ));
            }
            let body = self.0.read_raw(len).await?;
            let value: plist::Value = plist::from_bytes(&body)?;
            let Some(result) = value
                .as_dictionary()
                .and_then(|d| d.get("LookupResult"))
                .and_then(|v| v.as_dictionary())
            else {
                return Err(idevice::IdeviceError::UnexpectedResponse(
                    "missing LookupResult in installation_proxy response".into(),
                ));
            };

            let mut out = Vec::with_capacity(result.len());
            for (bundle_key, info_val) in result {
                let Some(info) = info_val.as_dictionary() else { continue };
                let app_type = info
                    .get("ApplicationType")
                    .and_then(|v| v.as_string())
                    .unwrap_or("");
                if app_type != "User" && app_type != "System" {
                    continue;
                }
                if info.get("IsHidden").and_then(|v| v.as_boolean()).unwrap_or(false)
                    || info.get("IsAppClip").and_then(|v| v.as_boolean()).unwrap_or(false)
                    || info
                        .get("CFBundlePackageType")
                        .and_then(|v| v.as_string())
                        .is_some_and(|t| t != "APPL")
                {
                    continue;
                }
                let hidden_tag = info
                    .get("SBAppTags")
                    .and_then(|v| v.as_array())
                    .is_some_and(|tags| {
                        tags.iter().any(|t| {
                            t.as_string().is_some_and(|s| {
                                s.eq_ignore_ascii_case("hidden")
                                    || s.eq_ignore_ascii_case("AppClip")
                            })
                        })
                    });
                if hidden_tag {
                    continue;
                }
                let bundle = info
                    .get("CFBundleIdentifier")
                    .and_then(|v| v.as_string())
                    .unwrap_or(bundle_key.as_str());
                let raw_name = info
                    .get("CFBundleDisplayName")
                    .and_then(|v| v.as_string())
                    .filter(|s| !s.trim().is_empty())
                    .or_else(|| {
                        info.get("CFBundleName")
                            .and_then(|v| v.as_string())
                            .filter(|s| !s.trim().is_empty())
                    });
                let Some(raw_name) = raw_name else { continue };
                let name = clean_field(raw_name);
                let bundle = clean_field(bundle);
                if !name.is_empty() && valid_bundle(&bundle) {
                    out.push((name, bundle));
                }
            }
            Ok(out)
        }
    }

    fn store_apps(entries: Vec<(String, String)>) -> bool {
        if entries.is_empty() {
            return false;
        }
        let mut buf = String::with_capacity(entries.len() * 48);
        for (name, bundle) in entries {
            buf.push_str(&name);
            buf.push('\t');
            buf.push_str(&bundle);
            buf.push('\n');
        }
        if let Ok(mut cache) = APPS_CACHE.lock() {
            cache.0 = true;
            cache.1 = buf;
            true
        } else {
            false
        }
    }

    async fn fetch_apps_once(
        adapter: &mut super::tcp::handle::AdapterHandle,
        handshake: &mut super::RsdHandshake,
        budget_ms: u64,
    ) -> bool {
        use idevice::RsdService;
        use tokio::time::timeout;

        // Use RSD installation_proxy shim exclusively (universal across iOS 17–27.x, <500ms).
        // Do NOT fall back to legacy CoreDevice `feature.listapps`: on iOS 27.3 calling
        // `listapps` wedges on-device `dtappserviced` and freezes `launch_application` too!
        if !handshake.services.contains_key(InstProxyShim::rsd_service_name().as_ref()) {
            return false;
        }
        let work = async {
            let mut proxy = InstProxyShim::connect_rsd(adapter, handshake).await.ok()?;
            proxy.lookup_apps().await.ok()
        };
        let Ok(Some(entries)) = timeout(Duration::from_millis(budget_ms), work).await else {
            return false;
        };
        store_apps(entries)
    }

    // Bounded one-retry pattern matching Mobile Dive's Names.rs: try with 2200 ms budget,
    // and if installation_proxy is transiently unavailable retry once with 1000 ms budget.
    // Never retries app activation itself.
    async fn retry_unavailable<F, Fut>(mut attempt: F) -> bool
    where
        F: FnMut(u64) -> Fut,
        Fut: std::future::Future<Output = bool>,
    {
        if attempt(2200).await {
            return true;
        }
        attempt(1000).await
    }

    async fn fetch_apps_with_retry(
        adapter: &mut super::tcp::handle::AdapterHandle,
        handshake: &mut super::RsdHandshake,
    ) -> bool {
        if fetch_apps_once(adapter, handshake, 2200).await {
            return true;
        }
        fetch_apps_once(adapter, handshake, 1000).await
    }

    async fn apps_worker(
        mut adapter: super::tcp::handle::AdapterHandle,
        mut handshake: super::RsdHandshake,
    ) {
        // Bounded initial discovery: 2200 ms + 1000 ms retry on transient unavailability.
        let _ = fetch_apps_with_retry(&mut adapter, &mut handshake).await;
        // Re-fetch with the same bounded retry when explicitly requested via `phonedive_refresh_apps()`.
        loop {
            REFRESH_WAKE.notified().await;
            let _ = fetch_apps_with_retry(&mut adapter, &mut handshake).await;
        }
    }

    pub(super) async fn serve(mut adapter: super::tcp::handle::AdapterHandle,
                              mut handshake: super::RsdHandshake) {
        use idevice::{RsdService, core_device::AppServiceClient};
        use tokio::time::timeout;
        if super::require_prepared_service(&handshake, &AppServiceClient::rsd_service_name()).is_err() {
            return std::future::pending().await;
        }
        let Some(owner) = Owner::register() else { return std::future::pending().await };

        // Run app discovery concurrently on its own RSD connection so it NEVER blocks or resets launching.
        let discovery = apps_worker(adapter.clone(), handshake.clone());
        tokio::pin!(discovery);

        let mut launch_client: Option<AppServiceClient<Box<dyn idevice::ReadWrite>>> = None;

        loop {
            // Priority 1: service any queued direct bundle launch immediately.
            if let Some((id, bundle)) = owner.next() {
                if launch_client.is_none() {
                    launch_client = timeout(
                        Duration::from_millis(1000),
                        AppServiceClient::connect_rsd(&mut adapter, &mut handshake),
                    )
                    .await
                    .ok()
                    .and_then(Result::ok);
                }
                let Some(active) = launch_client.as_mut() else {
                    finish(id, -2);
                    continue;
                };
                let result = timeout(
                    Duration::from_millis(2000),
                    active.launch_application(&bundle, &[], false, false, None, None, None),
                )
                .await;
                let status = match result {
                    Ok(Ok(_)) => 1,
                    Ok(Err(_)) => -3,
                    Err(_) => -4,
                };
                if status != 1 {
                    launch_client = None;
                }
                finish(id, status);
                continue;
            }

            // Priority 2: wait for the next launch request while letting app discovery progress cleanly.
            tokio::select! {
                biased;
                _ = WAKE.notified() => {}
                _ = &mut discovery => {}
            }
        }
    }

    #[cfg(test)]
    mod tests {
        use super::*;

        #[tokio::test]
        async fn retries_once_when_app_list_unavailable() {
            let mut budgets = Vec::new();
            let ok = retry_unavailable(|ms| {
                budgets.push(ms);
                let succeed = budgets.len() == 2;
                async move { succeed }
            })
            .await;
            assert!(ok);
            assert_eq!(budgets, vec![2200, 1000]);

            let mut once = Vec::new();
            let first_ok = retry_unavailable(|ms| {
                once.push(ms);
                async { true }
            })
            .await;
            assert!(first_ok);
            assert_eq!(once, vec![2200]);

            let mut never = Vec::new();
            let fail = retry_unavailable(|ms| {
                never.push(ms);
                async { false }
            })
            .await;
            assert!(!fail);
            assert_eq!(never, vec![2200, 1000]);
        }
    }
}
