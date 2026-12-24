# PhoneDive for iOS 27

**Standalone on-device iPhone voice & screen operator** — full capability parity with PhoneDive Android, powered by an embedded loopback packet tunnel + Rust `idevice` runtime, Apple Vision OCR + Set-of-Marks (`#N`), Dynamic Island / Live Activity, Control Center & Action Button `AppIntents`, and eight AI options with optional backup failover.

## Internal beta

On iOS 27 or later, use your team invitation in TestFlight. Join trusted Wi-Fi and follow Pair this iPhone, then run the local tap test before signing in. Choose Type Only to skip microphone permission. Try Calculator, verify 56 and then 60, and tap Stop.

For maintainers, run `BUILD_NUMBER=3 tools/ios-beta.sh` from the repository root after configuring signing. Use a new build number each time. The script exports an internal-only IPA under `ios/DerivedData/Internal/export`, with developer keys removed. Upload is a separate step. See the [device checks](../docs/phone-control-checks.md).

## Capabilities

- **Eight AI options:** Skydive (eligible accounts only), Gemini Live (`gemini-live-1` / `gemini-4-live`), OpenAI Realtime (`gpt-realtime`), OpenRouter (100+ vision models with searchable live picker & model backup), ChatGPT Subscription (official SIWC PKCE OAuth → Responses API), DeepSeek (`deepseek-flash` / `deepseek-chat`), Gemini Flash (`gemini-3.8-flash`), and Claude Code Bridge (`bridge/claude-bridge.mjs`), plus automatic cross-provider failover.
- **0-LLM Instant Voice Commands:** Say *"stop"*, *"wait / hold on"*, *"continue"*, *"be quiet"*, *"talk to me"*, *"close this app"*, or *"what are you doing?"* for instant 0ms local execution without calling an AI model.
- **Universal Voice & Localized UI:** English default UI with instant in-app Arabic (`العربية`) + RTL switching; universal audio input & AI reply language picker (English, Auto-detect, 16+ global presets, and custom BCP-47 codes).
- **On-Device Vision & HID Control:** Embedded `NEPacketTunnelProvider` loopback tunnel (`PhoneDiveTunnel`) + on-device screen capture with visual settle detection + full HID gestures (`tap`, `double`, `long`, `drag`, `swipe`, `scroll`, `type` with ASCII HID + Unicode paste, `key`, `home`, `back` edge-swipe, `recents`, `spotlight`, `notifications`, `quicksettings`).
- **Universal Direct App Launching:** Rust `phonedive_launch_bundle` + `InstProxyShim` discovers all installed user & system apps directly on-device and launches them in milliseconds without Spotlight fallback, plus compound `open "App" -> "Tab"` via on-device Apple Vision OCR.
- **Dynamic Island, Control Center & Action Button:** Live Activity shows pulsing orb, live transcript, answer cards, and interactive confirmation prompts; bind `Start PhoneDive` to the iPhone Action Button, Control Center, or Siri.
- **0ms Local Tools, Teleportation, Skill Macros & Phone Brain:** Offline battery/storage/time/world clock/unit converter/calculator, URL-scheme teleportation (Maps, Navigation, YouTube, App Store, Safari, Settings, Apple Shortcuts), 0-LLM macro replay, per-app personal notes, and Clipboard/OTP Phone Brain.

## Build & Install (iOS 27 + Xcode 27)

```sh
cd ios
cp Config/Local.xcconfig.example Config/Local.xcconfig
# Set PHONEDIVE_BUNDLE_ID and PHONEDIVE_TEAM in Config/Local.xcconfig

python3 Scripts/bootstrap.py
export RUSTUP_TOOLCHAIN=1.95.0
rustup toolchain install "$RUSTUP_TOOLCHAIN" --profile minimal
rustup target add --toolchain "$RUSTUP_TOOLCHAIN" aarch64-apple-ios aarch64-apple-ios-sim
bash Scripts/build-native.sh
bash Scripts/prepare-webrtc.sh
xcodegen generate --spec project.yml
open PhoneDive.xcodeproj
```

Or run `bash tools/ios-build.sh` from the repository root to build and install directly onto a connected iPhone.

## First-Time Pairing on iPhone (Once, Then Unplug Mac)

1. Ensure **Settings → Privacy & Security → Developer Mode** is ON.
2. Open **PhoneDive** → tap **Pair** → **Start Tunnel** → **Start Pairing**.
3. Wait for the 6-digit pairing code, open **Settings → Privacy & Security → Developer Mode → PhoneDive**, and enter the code.
4. Return to PhoneDive, tap **Connect**, and you're live across all apps!
