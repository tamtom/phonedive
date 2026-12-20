# PhoneDive for iOS 27

**Standalone on-device iPhone voice & screen operator** — full capability parity with PhoneDive Android, powered by `CellUse` (embedded loopback packet tunnel + Rust `idevice` runtime), Apple Vision bilingual OCR + Set-of-Marks (`#N`), Dynamic Island / Live Activity, Action Button AppIntents, and all 5 AI providers with zero lock-in.

## Capabilities

- **5-Provider AI Brain:** Gemini Live (`gemini-4-live` / `gemini-live-1`, with 50s silence keep-alive for 10-minute sessions), ChatGPT Subscription (official SIWC PKCE OAuth → Responses API), DeepSeek (`deepseek-flash` / `deepseek-chat`), Gemini Flash (`gemini-3.8-flash`), and Claude Code Bridge (`bridge/claude-bridge.mjs`).
- **On-Device Vision & HID Control:** Embedded `NEPacketTunnelProvider` loopback VPN (`PhoneDiveTunnel`) + on-device iOS 27 screen capture + full HID gestures (`tap`, `double`, `long`, `drag`, `swipe`, `scroll`, `type` with ASCII HID + Arabic/Unicode `Cmd+V` paste, `key`, `home`, `back` edge-swipe, `recents`, `spotlight`, `notifications`, `quicksettings`).
- **Direct App Launching (50+ Apps, AR + EN):** Upgraded Rust `phonedive_launch_bundle` FFI launches any iOS app directly via iOS `AppService`, plus compound `open "App" -> "Tab"` via on-device Apple Vision OCR!
- **Streaming Bilingual STT & TTS:** `gemini-transcribe-live-1` with configurable end-of-speech pause (default 1.2s) + early-open + Apple `SFSpeechRecognizer` fallback + `gemini-3.8-flash-tts` / `AVSpeechSynthesizer`.
- **Dynamic Island & Action Button:** Live Activity shows pulsing orb, live transcript, answer cards, and interactive confirmation prompts; bind `Start PhoneDive` to the iPhone Action Button or Siri.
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
xcodegen generate --spec project.yml
open PhoneDive.xcodeproj
```

## First-Time Pairing on iPhone (Once, Then Unplug Mac)

1. Ensure **Settings → Privacy & Security → Developer Mode** is ON.
2. Open **PhoneDive** → tap **Pair** → **Start Tunnel** → **Start Pairing**.
3. Wait for the 6-digit pairing code, open **Settings → Privacy & Security → Developer Mode → PhoneDive**, and enter the code.
4. Return to PhoneDive, tap **Connect**, and you're live across all apps!
