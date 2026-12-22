<div align="center">
  <img src="docs/assets/phonedive-icon.png" alt="PhoneDive Icon" width="120" height="120" />
  <h1>PhoneDive</h1>
  <p><strong>Free, open-source Skydive alternative for Android &amp; iOS (iPhone) — real-time voice, vision, and on-device AI control with zero provider lock-in.</strong></p>
  <p>
    <img src="https://img.shields.io/badge/Android-13%E2%80%9316%20(Kotlin)-3DDC84?style=flat-square&logo=android&logoColor=white" alt="Android" />
    <img src="https://img.shields.io/badge/iOS-27%20(Swift%206%20%2B%20Rust)-007AFF?style=flat-square&logo=apple&logoColor=white" alt="iOS" />
    <img src="https://img.shields.io/badge/AI%20Providers-6%20Built--in-3B82F6?style=flat-square" alt="6 Providers" />
    <img src="https://img.shields.io/badge/Voice%20Languages-18%2B%20%26%20Custom-06B6D4?style=flat-square" alt="Languages" />
  </p>
</div>

---

**PhoneDive** is a free, open-source **Skydive alternative for Android and iOS (iPhone)**. It sees your live screen, hears your voice, and drives any app directly from your phone — no cloud relay, no desktop tether after setup, and full choice of AI model (Gemini Live, OpenAI Realtime, ChatGPT, DeepSeek, Gemini Flash, or Claude).

## Highlights

- **Real-Time Screen & Voice Control:** Full-duplex live audio + visual grounding with event-driven settle detection (waits for animations to finish instead of hardcoded sleeps), numbered Set-of-Marks (`#N`), and sub-second direct app launch.
- **6 AI Providers, Zero Lock-In:** Switch live between **Gemini Live**, **OpenAI Realtime**, **ChatGPT (Sign in with ChatGPT)**, **DeepSeek**, **Gemini Flash**, and **Claude Code** right from the cockpit.
- **Universal Voice & UI Languages:**
  - **Voice & AI Language:** English (default), Auto-detect (no mid-reply language mixing), 16+ built-in global presets (Arabic, Spanish, French, German, Italian, Portuguese, Turkish, Russian, Hindi, Urdu, Chinese, Japanese, Korean, Indonesian, Dutch, Polish), plus any custom BCP-47 code.
  - **App UI Language:** English (default) & Arabic (`العربية`) with instant runtime switching and full RTL/LTR layout support.
- **Fast Deterministic Shortcuts:** 0ms offline tools (battery, storage, time, world clock, calculator, conversions), 1-step URL/intent teleportation (`maps`, `navigate`, `yt`, `settings`, `whatsapp`, `shortcut`), teach-by-showing **Routines** (0-LLM replay), and **Phone Brain** (clipboard / OTP context).
- **Built-In Safety Guard:** Explicit spoken or tapped **Yes / No** confirmation before sending messages, calling, deleting, paying, buying, installing, or interacting with password/permission dialogs.

---

## Supported AI Providers

| Provider | Mode | Highlights | Auth |
|---|---|---|---|
| **Gemini Live** | Full-duplex voice + vision | Real-time `BidiGenerateContent` WebSocket, live screen frames, silent-action mode, session resumption | Free / paid Gemini API key |
| **OpenAI Realtime** | Full-duplex voice + vision | `gpt-realtime` WebSocket GA protocol, Whisper transcription locked to your language, live tool calls | OpenAI API key |
| **ChatGPT** | Streaming multimodal turns | Official OpenAI SIWC PKCE OAuth (`Responses API`) with live model & reasoning pickers | Your ChatGPT subscription |
| **DeepSeek** | Fast streaming turns | Line-by-line execution with prompt-cache-friendly layout & adaptive thinking | DeepSeek API key |
| **Gemini Flash** | Streaming multimodal turns | Fast vision + OCR planning with adaptive thinking | Gemini API key |
| **Claude Code** | Local streaming bridge | Runs your local `claude` CLI over `127.0.0.1:8765` (Termux or USB `adb reverse`) | Your Claude Pro/Max login |

---

## Android vs iOS Engine

| Capability | Android (`android/`) | iOS (`ios/`) |
|---|---|---|
| **Screen Vision** | Accessibility tree + API 34+ screenshots + Set-of-Marks (`#N`) | On-device screen capture + Apple Vision OCR + Set-of-Marks (`#N`) |
| **Touch & Typing** | `AccessibilityService` + `AccessibilityInputConnection` | Embedded loopback `NEPacketTunnelProvider` + Rust `idevice` HID & Unicode paste |
| **App Launching** | PackageManager & Android Intents with cross-script fuzzy matching | Direct `AppService` launch + `InstProxyShim` full installed-app discovery |
| **Triggers & Overlay** | Floating orb, Volume-Down PTT, Quick Settings Tile, Widget, Default Assistant, offline *"Hey Jarvis"* wake word | Dynamic Island & Lock Screen Live Activity, Control Center widget, Action Button & Siri `AppIntents` |

---

## Quick Start

### Android (Android 13–16 / API 33–36)

```bash
cd android
./gradlew assembleDebug
adb install -r app/build/outputs/apk/debug/app-debug.apk
```

1. Open **PhoneDive** and complete the guided 3-step setup (**Microphone**, **AI Provider**, **Accessibility Controls**).
2. Tap **Start Diving** (or use the Quick Settings Tile / Volume Down push-to-talk).

### iOS (iOS 27 + Xcode 27)

```bash
# 1. Configure your personal Bundle ID and Apple Developer Team ID (gitignored)
cp ios/Config/Local.xcconfig.example ios/Config/Local.xcconfig

# 2. Bootstrap & build native Rust runtime, generate Xcode project, and install to connected iPhone
bash tools/ios-build.sh
```

1. On your iPhone, enable **Settings → Privacy & Security → Developer Mode**.
2. Open **PhoneDive → Pair** once (starts the local loopback tunnel and pairs on-device). After first-time pairing, unplug your Mac — PhoneDive runs standalone on your iPhone.

See [ios/README.md](ios/README.md) for detailed iOS build options and [docs/termux.md](docs/termux.md) for running the Claude bridge on-device.

---

## Security & Privacy

- **Encrypted Local Secrets:** API keys and OAuth tokens are stored strictly on-device in **Android Keystore (AES-GCM)** and **iOS Keychain**. Local config files (`android/local.properties`, `ios/Config/Local.xcconfig`) are gitignored and never checked in.
- **Direct Connections Only:** PhoneDive talks directly from your phone to your chosen AI provider — there is no PhoneDive backend or third-party proxy.
- **No Unwanted Cloud Audio:** Smart PTT keeps the microphone off at rest; *"Hey Jarvis"* wake word detection and Silero VAD run locally on-device.
- **Local-Only Bridge:** `bridge/claude-bridge.mjs` binds exclusively to `127.0.0.1`, disables Claude CLI tools/MCP, and strips API billing environment variables.

---

## Repository Structure

```text
phonedive/
├── android/   # Kotlin Android app (AccessibilityService, Vision/SoM, Wake Word, 6 providers)
├── ios/       # Swift 6 iOS app, Live Activity widget, loopback tunnel & Rust idevice FFI
├── bridge/    # Optional localhost bridge for your own Claude Code CLI login
├── docs/      # Parity matrix, Termux guide & brand assets
└── tools/     # Android (dev.sh) and iOS (ios-build.sh, iphone.sh) developer CLI scripts
```

See [NOTICE.md](NOTICE.md) for attributions and bundled open-source models.
