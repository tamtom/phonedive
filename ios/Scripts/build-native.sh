#!/bin/bash
# Work on a private build copy. Keep DeviceHub's pinned checkout and verification intact.
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$project_root/.build/devicehub"
python3 BuildSupport/bootstrap_idevice.py
out="$PWD/../phonedive-native"
rm -rf "$out"
mkdir -p "$out"/{Rust,Vendor}
cp -R Scripts BuildSupport "$out/"
rsync -a --exclude=.git Vendor/idevice/ "$out/Vendor/idevice/"
cp -R Rust/{Cargo.toml,Cargo.lock,DeviceHubFFI} "$out/Rust/"
cd "$out"
python3 - "$project_root" <<'PY'
import hashlib
import json
import re
import ssl
from pathlib import Path
import subprocess
import sys

project = Path(sys.argv[1])

# Embed only the pinned public Apple Root CA from macOS for gs.apple.com Cryptex1 DDI signing.
roots = subprocess.check_output([
    '/usr/bin/security', 'find-certificate', '-a', '-c', 'Apple Root CA', '-p',
    '/System/Library/Keychains/SystemRootCertificates.keychain',
], text=True)
for pem in re.findall(r'-----BEGIN CERTIFICATE-----.*?-----END CERTIFICATE-----', roots, re.S):
    der = ssl.PEM_cert_to_DER_cert(pem)
    if hashlib.sha256(der).hexdigest() == 'b0b1730ecbc7ff4505142c49f1295e6eda6bcaed7e2c68c5be91b5a11001f024':
        Path('Vendor/idevice/idevice/src/apple-root.der').write_bytes(der)
        break
else:
    raise SystemExit('Pinned Apple Root CA missing from macOS system roots.')

lock = Path('Rust/Cargo.lock')
lock_spec = json.loads((project / 'dependencies.json').read_text())['deviceHub']['rustLockPatch']
lock_patch = project / lock_spec['path']
if hashlib.sha256(lock.read_bytes()).hexdigest() != lock_spec['before']:
    raise SystemExit('Pinned Device Hub Cargo.lock checksum differs.')
if hashlib.sha256(lock_patch.read_bytes()).hexdigest() != lock_spec['sha256']:
    raise SystemExit('Device Hub Cargo.lock patch checksum differs.')
subprocess.run(['patch', '--batch', '--forward', '-F', '0', str(lock), str(lock_patch)], check=True)
if hashlib.sha256(lock.read_bytes()).hexdigest() != lock_spec['after']:
    raise SystemExit('Patched Device Hub Cargo.lock checksum differs.')

def patch(path, changes):
    p = Path(path)
    s = p.read_text()
    for before, after in changes:
        assert s.count(before) == 1, f"{path}: expected 1 match for {before!r}, found {s.count(before)}"
        s = s.replace(before, after)
    p.write_text(s)

patch('Vendor/idevice/idevice/Cargo.toml', [
    ('rsa = { version = "0.9", optional = true, features = ["sha2"] }',
     'rsa = { version = "0.9", optional = true, features = ["sha2"] }\nrand_core = { version = "0.6", optional = true, features = ["getrandom"] }'),
    ('  "dep:sha2",\n  "dep:rsa",\n]\nrestore = [',
     '  "dep:sha2",\n  "dep:rand_core",\n]\nrestore = ['),
])

# Remote pairing uses Ed25519 + preserve M4 authentication rejection classification.
patch('Vendor/idevice/idevice/src/remote_pairing/mod.rs', [
    ('''    if tlv::contains_component(&entries, tlv::PairingDataComponentType::ErrorResponse) {
        return Err(RemotePairingError::PairVerifyCompletionFailed.into());
    }''',
     '''    if tlv::contains_component(&entries, tlv::PairingDataComponentType::ErrorResponse) {
        if entries.len() == 2
            && entries.iter().any(|e| e.tlv_type == tlv::PairingDataComponentType::State && e.data.as_slice() == [4])
            && entries.iter().any(|e| e.tlv_type == tlv::PairingDataComponentType::ErrorResponse && e.data.as_slice() == [2])
        {
            return Err(RemotePairingError::PairVerifyFailed.into());
        }
        return Err(RemotePairingError::PairVerifyCompletionFailed.into());
    }'''),
    ('''IdeviceError::RemotePairing(RemotePairingError::PairVerifyCompletionFailed)
        ));
    }

    #[test]
    fn pair_verify_rejects_every_other_m4_state''',
     '''IdeviceError::RemotePairing(RemotePairingError::PairVerifyFailed)
        ));
    }

    #[test]
    fn pair_verify_rejects_every_other_m4_state'''),
    ('use ed25519_dalek::{Signature, VerifyingKey};', 'use ed25519_dalek::{Signature, Signer, VerifyingKey};'),
    ('use rsa::{rand_core::OsRng, signature::SignerMut};', 'use rand_core::OsRng;'),
])
patch('Vendor/idevice/idevice/src/remote_pairing/rp_pairing_file.rs', [
    ('use rsa::rand_core::OsRng;', 'use rand_core::OsRng;'),
])
patch('Vendor/idevice/idevice/src/remote_pairing/responder.rs', [
    ('use rsa::signature::SignerMut as _;', 'use ed25519_dalek::Signer as _;'),
    ('    inner: R,\n    host_info: PairableHostInfo,',
     '    inner: R,\n    pending_code: Option<Zeroizing<String>>,\n    pub setup_stage: &\'static str,\n    host_info: PairableHostInfo,'),
    ('            sequence_number: 0,',
     '            pending_code: None,\n            setup_stage: "pair_setup",\n            sequence_number: 0,'),
    ('    pub fn new(inner: R, host_info: PairableHostInfo) -> Self {',
     '''    pub fn new_code() -> Zeroizing<String> {
        Zeroizing::new(format!("{:06}", rand::rng().random_range(0..1_000_000)))
    }

    pub fn with_code(mut self, code: Zeroizing<String>) -> Self {
        self.pending_code = Some(code);
        self
    }

    pub fn new(inner: R, host_info: PairableHostInfo) -> Self {'''),
    ('let pin = format!("{:06}", rand::rng().random_range(0..1_000_000));',
     'let pin = self.pending_code.take().unwrap_or_else(Self::new_code);'),
    ('deliver_pin_before_m2(pin, pin_callback,',
     'deliver_pin_before_m2(pin.to_string(), pin_callback,'),
    ('''    if let Some(err) = entries.iter().find(|e| e.tlv_type == Tt::ErrorResponse) {
        return Err(IdeviceError::UnexpectedResponse(format!(
            "device returned pairing error: {:?}",
            err.data
        )));''',
     '''    if entries.iter().any(|e| e.tlv_type == Tt::ErrorResponse) {
        return Err(RemotePairingError::PairingRejected(String::new()).into());'''),
    ('        let m3 = self.recv_pairing_tlv().await?;',
     '        self.setup_stage = "pair_setup_sent";\n        let m3 = self.recv_pairing_tlv().await?;\n        self.setup_stage = "pair_setup_received";'),
    ('        let m5 = self.recv_pairing_tlv().await?;',
     '        self.setup_stage = "pair_setup_identity";\n        let m5 = self.recv_pairing_tlv().await?;'),
    ('        persist_pairing_around_m6(&verified_peer,',
     '        self.setup_stage = "pair_setup_saving";\n        persist_pairing_around_m6(&verified_peer,'),
])

# Preserve shorter HID holds for snappy touch response (matches Mobile Dive 20 ms tap hold).
patch('Vendor/idevice/idevice/src/services/core_device/hid.rs', [
    ('crate::time::sleep(std::time::Duration::from_millis(50)).await;',
     'crate::time::sleep(std::time::Duration::from_millis(20)).await;'),
])

# Wire pre-generated pairing code, pair-setup milestone errors, and on-device Cryptex1 DDI preparation.
patch('Rust/DeviceHubFFI/src/protocol.rs', [
    ('use std::{\n    collections::',
     '#[path = "pair-setup.rs"]\nmod setup;\n\nuse std::{\n    collections::'),
    ('''        KeyboardIntent::Tap { usage, modifiers } => {
            if next.insert(usage, modifiers).is_some() {
                return Err(invalid_keyboard_transition());
            }
            sink.replace(keyboard_usages(&next)?)
                .await
                .map_err(|error| classify_hid_error(error, "keyboard_input"))?;
            cleanup.pressed_keys = next;
            tokio::time::sleep(INPUT_TAP_HOLD).await;
            sink.replace(keyboard_usages(&previous)?)
                .await
                .map_err(|error| classify_hid_error(error, "keyboard_input"))?;
            cleanup.pressed_keys = previous;
        }''',
     '''        KeyboardIntent::Tap { usage, modifiers } => {
            if next.insert(usage, modifiers).is_some() {
                return Err(invalid_keyboard_transition());
            }
            let prev_usages = keyboard_usages(&previous)?;
            let next_usages = keyboard_usages(&next)?;
            let mod_only = if modifiers != 0 {
                let mut m = prev_usages.clone();
                for bit in 0..8 {
                    if modifiers & (1 << bit) != 0 {
                        m.insert(
                            KeyboardUsage::new(0xE0 + bit)
                                .map_err(|error| classify_hid_error(error.into(), "keyboard_input"))?,
                        );
                    }
                }
                (m != prev_usages).then_some(m)
            } else {
                None
            };
            if let Some(ref mod_usages) = mod_only {
                sink.replace(mod_usages.clone())
                    .await
                    .map_err(|error| classify_hid_error(error, "keyboard_input"))?;
                tokio::time::sleep(Duration::from_millis(14)).await;
            }
            if let Err(error) = sink.replace(next_usages).await {
                if mod_only.is_some() {
                    let _ = sink.replace(prev_usages).await;
                }
                return Err(classify_hid_error(error, "keyboard_input"));
            }
            cleanup.pressed_keys = next;
            tokio::time::sleep(Duration::from_millis(18)).await;
            if let Some(mod_usages) = mod_only {
                sink.replace(mod_usages)
                    .await
                    .map_err(|error| classify_hid_error(error, "keyboard_input"))?;
                tokio::time::sleep(Duration::from_millis(8)).await;
            }
            sink.replace(prev_usages)
                .await
                .map_err(|error| classify_hid_error(error, "keyboard_input"))?;
            cleanup.pressed_keys = previous;
        }'''),
    ('''        assert_eq!(
            keyboard.attempts,
            vec![vec![0x04, 0x05, 0xE0, 0xE1], vec![0x05, 0xE1]]
        );''',
     '''        assert_eq!(
            keyboard.attempts,
            vec![
                vec![0x05, 0xE0, 0xE1],
                vec![0x04, 0x05, 0xE0, 0xE1],
                vec![0x05, 0xE0, 0xE1],
                vec![0x05, 0xE1],
            ]
        );'''),
    ('''        let mut failed_keyboard = MockKeyboardStateSink {
            fail_at: Some(2),
            ..Default::default()
        };''',
     '''        let mut failed_keyboard = MockKeyboardStateSink {
            fail_at: Some(4),
            ..Default::default()
        };'''),
    ('''        assert_eq!(
            failed_keyboard.attempts,
            vec![vec![0x04, 0xE0, 0xE7], Vec::new()]
        );''',
     '''        assert_eq!(
            failed_keyboard.attempts,
            vec![
                vec![0xE0, 0xE7],
                vec![0x04, 0xE0, 0xE7],
                vec![0xE0, 0xE7],
                Vec::new(),
            ]
        );'''),
    ('    emitter.listener_ready(port)?;',
     '''    emitter.listener_ready(port)?;
    let code = PairableHost::<RpPairingSocket<TcpStream>>::new_code();
    emitter.pairing_code(code.to_string())?;'''),
    ('let mut host = PairableHost::new(socket, host_info);',
     'let mut host = PairableHost::new(socket, host_info).with_code(code);'),
    ('    let persist_gate = persistence.clone();',
     '''    let persist_gate = persistence.clone();
    let save_error = std::sync::Arc::new(std::sync::OnceLock::new());
    let save_detail = save_error.clone();'''),
    ('                let persist_gate = persist_gate.clone();',
     '                let persist_gate = persist_gate.clone();\n                let detail = save_detail.clone();'),
    ('PeerRecord::from_verified(&peer).map_err(validation_as_idevice)?;',
     '''PeerRecord::from_verified(&peer).map_err(|error| {
                            let _ = detail.set("pair_setup_record");
                            validation_as_idevice(error)
                        })?;'''),
    ('''                        .map_err(|_| {
                            idevice::IdeviceError::RemotePairing(
                            idevice::remote_pairing::errors::RemotePairingError::
                                PairRecordPersistenceFailed,
                        )
                        })?''',
     '''                        .map_err(|_| {
                            let _ = detail.set("pair_setup_saveDeadline");
                            idevice::IdeviceError::RemotePairing(
                                RemotePairingError::PairRecordPersistenceFailed,
                            )
                        })?
                        .inspect_err(|_| {
                            let _ = detail.set(match kind {
                                DhEventKind::PairRecordProvisional => "pair_setup_provisionalBridge",
                                _ => "pair_setup_commitBridge",
                            });
                        })'''),
    ('''    stage(
        PAIR_SETUP_TIMEOUT,
        PublicFailure::new(
            "pair_setup_failed",
            "pair_setup",
            false,
            "The authenticated Pair Setup exchange failed.",
        ),''',
     '''    let result = tokio::time::timeout(
        PAIR_SETUP_TIMEOUT,'''),
    ('''    .await?;

    emitter.phase(DhConnectionPhase::Ready, DhSessionState::Completed)''',
     '''    .await;
    match result {
        Ok(Ok(_)) => {}
        Ok(Err(error)) => {
            let mut failure = setup::failure(Some(error), host.setup_stage);
            if failure.code == "pair_setup_storage" {
                if let Some(&cause) = save_error.get() {
                    failure.code = cause;
                }
            }
            return Err(failure);
        }
        Err(_) => return Err(setup::failure(None, host.setup_stage)),
    }

    emitter.phase(DhConnectionPhase::Ready, DhSessionState::Completed)'''),
    ('    adapter.set_mss(maximum_segment_size);\n    let mut adapter = adapter.to_async_handle();',
     '''    adapter.set_mss(maximum_segment_size);
    // Keep the local packet tunnel responsive to ACKs during on-device DDI transfer.
    if phone_ddi::pending(&operation.target.device_id) {
        adapter.set_send_window(32 * 1024);
    }
    let mut adapter = adapter.to_async_handle();'''),
    ('    let readiness = verify_developer_readiness(&mut adapter, &mut handshake).await?;',
     '''    let token = phone_ddi::take(&operation.target.device_id);
    let readiness = {
        let budget = if token.is_some() { phone_ddi::PREPARATION_TIMEOUT } else { Duration::from_secs(120) };
        let check = verify_developer_readiness(&mut adapter, &mut handshake, token);
        let mut stop = cancellation.clone();
        tokio::select! {
            biased;
            _ = async {
                if let Some(rx) = stop.as_mut() {
                    if !*rx.borrow() { let _ = rx.changed().await; }
                } else { std::future::pending::<()>().await; }
            } => return Ok(()),
            result = tokio::time::timeout(budget, check) =>
                result.map_err(|_| developer_image_unavailable())??,
        }
    };
    if let Some(token) = token {
        phone_ddi::report(token, phone_ddi::Stage::Controls);
        handshake = tokio::time::timeout(RSD_TIMEOUT, async {
            loop {
                tokio::time::sleep(Duration::from_millis(350)).await;
                if let Ok(stream) = adapter.connect(rsd_port).await {
                    if let Ok(next) = RsdHandshake::new(stream).await {
                        rsd_snapshot(&next, &operation.target)?;
                        if [SCREENSHOT_SERVICE, UNIVERSAL_HID_SERVICE, INDIGO_HID_SERVICE, ORIENTATION_SERVICE]
                            .iter().all(|name| next.services.contains_key(*name)) {
                            return Ok::<_, PublicFailure>(next);
                        }
                    }
                }
            }
        }).await.map_err(|_| developer_image_incompatible())??;
    }'''),
    ('''async fn verify_developer_readiness(
    provider: &mut impl RsdProvider,
    handshake: &mut RsdHandshake,
) -> Result<DeveloperReady, PublicFailure> {
    let service_name = ImageMounter::rsd_service_name();
    if !handshake.services.contains_key(service_name.as_ref()) {
        return Err(developer_image_unavailable());
    }''',
     '''async fn verify_developer_readiness(
    provider: &mut impl RsdProvider,
    handshake: &mut RsdHandshake,
    token: Option<u64>,
) -> Result<DeveloperReady, PublicFailure> {
    let service_name = ImageMounter::rsd_service_name();
    if !handshake.services.contains_key(service_name.as_ref()) {
        return Err(developer_image_incompatible());
    }'''),
    ('''        Ok(Ok(true)) => Ok(DeveloperReady),
        Ok(Ok(false)) | Ok(Err(IdeviceError::NotFound)) => Err(developer_image_unavailable()),''',
     '''        // iOS 27 can still report a Personalized image after DDI removal.
        Ok(Ok(true)) if handshake.services.contains_key(SCREENSHOT_SERVICE) => Ok(DeveloperReady),
        Ok(Ok(_)) | Ok(Err(IdeviceError::NotFound)) => {
            drop(image_mounter);
            phone_ddi::prepare(provider, handshake, token).await
        }'''),
    # The picture decides the orientation. An iPhone on its side reports landscape while the screen stays
    # upright, and a flat iPhone can report no orientation. Before, every picture was dropped in these cases.
    ('''    if !probe_orientation_matches(dimensions, before, after) {
        return Ok(());
    }''',
     '''    let Some(orientation) = displayed_orientation(dimensions, before, after) else {
        return Ok(());
    };'''),
    ('''    update_geometry_orientation(&mut geometry, after)?;
    emitter.display_geometry(geometry)?;
    emitter.screenshot(screenshot, dimensions)?;''',
     '''    geometry.orientation = orientation as u32;
    geometry.non_flat_orientation = orientation as u32;
    geometry.orientation_locked = u8::from(after.locked);
    emitter.display_geometry(geometry)?;
    emitter.screenshot(screenshot, dimensions)?;'''),
    ('''fn probe_orientation_matches(
    dimensions''',
     '''/// Returns the orientation of the picture, or `None` when a wide picture has no certain side.
fn displayed_orientation(
    dimensions: crate::png::PngDimensions,
    before: &OrientationState,
    after: &OrientationState,
) -> Option<DhOrientation> {
    if probe_orientation_matches(dimensions, before, after) {
        return effective_orientation(&after.orientation, &after.non_flat_orientation).ok();
    }
    (dimensions.width < dimensions.height).then_some(DhOrientation::Portrait)
}

fn probe_orientation_matches(
    dimensions'''),
    ('''        assert!(!probe_orientation_matches(tall, &right, &right));''',
     '''        assert!(!probe_orientation_matches(tall, &right, &right));
        assert_eq!(displayed_orientation(tall, &right, &right), Some(DhOrientation::Portrait));
        assert_eq!(displayed_orientation(tall, &left, &right), Some(DhOrientation::Portrait));
        assert_eq!(displayed_orientation(wide, &right, &right), Some(DhOrientation::LandscapeRight));
        assert_eq!(displayed_orientation(wide, &portrait, &portrait), None);'''),
])

# The dependency in this build directory is the verified snapshot with the changes above.
for script in ('Scripts/build-protocol-xcframework.sh', 'Scripts/verify-protocol-xcframework.sh'):
    p = Path(script)
    if p.exists():
        s = p.read_text().replace('python3 "$REPOSITORY_ROOT/BuildSupport/bootstrap_idevice.py"', '').replace('rg -q', 'grep -Eq').replace('rg ', 'grep -E ')
        p.write_text(s)
PY
python3 ../../Scripts/enable-quick-launch.py
# Backport iOS 27 Cryptex1 DDI support + pair-setup diagnostics in the disposable build tree.
mkdir -p Vendor/idevice/idevice/src/services/cryptexd
patch --batch --forward -F 0 -p1 < "$project_root/Patches/idevice-cryptex.patch"
# Enable DVT RemoteServerClient in idevice (uses already-locked ns-keyed-archive & tokio-macros)
# for native on-device iOS Accessibility UI Tree (`com.apple.accessibility.axAuditDaemon.remoteAXService`).
python3 - <<'PY'
from pathlib import Path
p = Path('Rust/DeviceHubFFI/Cargo.toml')
s = p.read_text()
before = 'features = ["ring", "remote_pairing", "tunnel_tcp_stack", "display_stream", "mobile_image_mounter", "tss"]'
after = 'features = ["ring", "remote_pairing", "tunnel_tcp_stack", "display_stream", "dvt", "mobile_image_mounter", "tss"]'
assert s.count(before) == 1, 'Expected idevice features line in DeviceHubFFI/Cargo.toml'
p.write_text(s.replace(before, after, 1))
PY
cp "$project_root/Patches/pair-setup.rs" "$project_root/Patches/phone-ddi.rs" Rust/DeviceHubFFI/src/
printf '\ninclude!("phone-ddi.rs");\n' >> Rust/DeviceHubFFI/src/protocol.rs
bash Scripts/build-protocol-xcframework.sh
rsync -a Rust/Artifacts/DeviceHubFFI.xcframework/ ../devicehub/Rust/Artifacts/DeviceHubFFI.xcframework/
