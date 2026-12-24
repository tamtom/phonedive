<div align="center">
  <img src="docs/assets/phonedive-banner.png" alt="PhoneDive — Free Open-Source Skydive for Android & iOS" width="100%" />
  <br /><br />
  <p>
    <a href="https://github.com/tamtom/phonedive/releases/latest"><img src="https://img.shields.io/badge/Download-Latest%20APK-3DDC84?style=for-the-badge&logo=android&logoColor=white" alt="Download Latest APK" /></a>
    <a href="https://github.com/tamtom/phonedive/actions/workflows/build-apk.yml"><img src="https://img.shields.io/github/actions/workflow/status/tamtom/phonedive/build-apk.yml?branch=main&label=Android%20Build&style=for-the-badge" alt="Android Build Status" /></a>
  </p>
  <p>
    <img src="https://img.shields.io/badge/Android-13%E2%80%9316%20(Kotlin)-3DDC84?style=flat-square&logo=android&logoColor=white" alt="Android" />
    <img src="https://img.shields.io/badge/iOS-27%20(Swift%206%20%2B%20Rust)-007AFF?style=flat-square&logo=apple&logoColor=white" alt="iOS" />
    <img src="https://img.shields.io/badge/AI%20Providers-8%20Built--in-3B82F6?style=flat-square" alt="8 Providers" />
    <img src="https://img.shields.io/badge/Voice%20Languages-18%2B%20%26%20Custom-06B6D4?style=flat-square" alt="Languages" />
  </p>
</div>

---

**PhoneDive** controls Android phones and iPhones by voice or text. Start with a local tap test, then connect an assistant. The app is open source. Your AI provider may require paid access.

[Download and install page, English and Arabic](https://omartamimi.com/tools/phonedive/) · [Use it free with Gemini Live](https://omartamimi.com/tools/phonedive/#free) · [Test and measure phone control](docs/phone-control-checks.md)

## Highlights

- **Real-Time Screen & Voice Control:** Full-duplex live audio + visual grounding with event-driven settle detection (waits for animations to finish instead of hardcoded sleeps), numbered Set-of-Marks (`#N`), split-screen awareness, and sub-second direct app launch.
- **8 AI options.** ChatGPT handles individual requests. Skydive uses live screen sharing and requires eligible access. You can select the other providers in Settings. Cross-provider backup is off for new users.
- **Hardware Echo Cancellation (AEC) & 0-LLM Instant Commands:** Android 13+ native hardware AEC lets you talk over YouTube videos or TTS replies without headphones. Instant 0ms voice commands (*"stop"*, *"wait / hold on"*, *"continue"*, *"be quiet"*, *"talk to me"*, *"close this app"*, *"close all apps"*, *"what are you doing?"*, *"split screen with YouTube and Calculator"*) run locally with zero LLM calls.
- **Universal Voice & UI Languages:**
  - **Voice & AI Language:** English (default), Auto-detect (no mid-reply language mixing), 16+ built-in global presets (Arabic, Spanish, French, German, Italian, Portuguese, Turkish, Russian, Hindi, Urdu, Chinese, Japanese, Korean, Indonesian, Dutch, Polish), plus any custom BCP-47 code.
  - **App UI Language:** English (default) & Arabic (`العربية`) with instant runtime switching and full RTL/LTR layout support.
- **Local tools and confirmations.** Run shortcuts, calculations and routines locally. When PhoneDive requests confirmation, silence declines the action. Detection depends on the provider and available screen information. Supervise sensitive tasks and stop before entering private details.

---

## Supported AI Providers

| Provider | Mode | Highlights | Auth |
|---|---|---|---|
| **Skydive** | Live screen, voice or typed requests | Experimental OpenAI integration, separate from the ChatGPT planner | Eligible account with Skydive access |
| **Gemini Live** | Full-duplex voice + vision | Real-time `BidiGenerateContent` WebSocket, live screen frames, silent-action mode, session resumption | Free / paid Gemini API key |
| **OpenAI Realtime** | Full-duplex voice + vision | `gpt-realtime` WebSocket GA protocol, Whisper transcription locked to your language, live tool calls | OpenAI API key |
| **OpenRouter** | Streaming multimodal turns | Searchable live model picker (100+ vision models, pricing tags, latency-sorted routing, backup model failover) | OpenRouter API key |
| **ChatGPT** | Streaming multimodal turns | Official OpenAI SIWC PKCE OAuth (`Responses API`) with live model & reasoning pickers | Your ChatGPT subscription |
| **DeepSeek** | Fast streaming turns | Line-by-line execution with prompt-cache-friendly layout & adaptive thinking | DeepSeek API key |
| **Gemini Flash** | Streaming multimodal turns | Fast vision + OCR planning with adaptive thinking | Gemini API key |
| **Claude Code** | Local streaming bridge | Runs your local `claude` CLI over `127.0.0.1:8765` (Termux or USB `adb reverse`) | Your Claude Pro/Max login |

---

## Android vs iOS Engine

| Capability | Android (`android/`) | iOS (`ios/`) |
|---|---|---|
| **Screen Vision** | Accessibility tree + API 34+ screenshots + Set-of-Marks (`#N`) + split-screen awareness | On-device screen capture + Apple Vision OCR + Set-of-Marks (`#N`) |
| **Touch & Typing** | `AccessibilityService` + `AccessibilityInputConnection` | Embedded loopback `NEPacketTunnelProvider` + Rust `idevice` HID & Unicode paste |
| **Voice & Echo Defense** | Android 13+ hardware AEC pipe + self-echo filter + Silero VAD + offline *"Hey Jarvis"* | Full-duplex Live AEC/NS + Apple `SFSpeechRecognizer` + Gemini STT |
| **App Launching** | PackageManager & Android Intents + split-screen launch + cross-script matching | Direct `AppService` launch + `InstProxyShim` full installed-app discovery |
| **Triggers & Overlay** | Floating orb, Volume-Down PTT, Quick Settings Tile, Widget, Default Assistant | Dynamic Island & Lock Screen Live Activity, Control Center widget, Action Button & Siri `AppIntents` |

---

## Quick Start

### Android (Android 13–16 / API 33–36)

#### Option A: Download Prebuilt APK
1. Open **[Latest Release](https://github.com/tamtom/phonedive/releases/latest)** on your Android phone and install `PhoneDive.apk`.
2. Enable phone control, test one tap, then connect an assistant. Choose Type Only to skip microphone access. Published APKs may still have an older setup flow.

#### Option B: Build from Source
```bash
cd android
./gradlew assembleDebug
adb install -r app/build/outputs/apk/debug/app-debug.apk
```

#### Where to find PhoneDive in Android Accessibility Settings
The menu name depends on your phone brand:

| Phone Brand | Where PhoneDive is listed in **Settings → Accessibility** |
|---|---|
| **Samsung** | **Installed apps** |
| **Xiaomi, Redmi, POCO** | **Downloaded apps** |
| **OnePlus, Oppo, Realme** | **Downloaded apps** or **Installed services** |
| **Pixel, Motorola, Nothing** | **Downloaded apps** |
| **Vivo, iQOO** | **Installed services** |

> **Switch greyed out or "Restricted setting" (Android 13+)?**
> 1. Open **Settings → Apps → PhoneDive**.
> 2. Tap the **⋮** menu (top right) → **Allow restricted settings** and confirm with your PIN/fingerprint.
> 3. Return to **Accessibility** and turn **PhoneDive Controls** ON.

### iPhone (iOS 27+)

Internal testers can install PhoneDive from their team invitation in TestFlight. There is no public invitation yet. Pair on a trusted Wi-Fi network and check the target before connecting an assistant. The local VPN can interrupt another VPN. Review the Developer Mode and download prompts.

#### Build from source with Xcode 27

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
- **Screen sharing.** AI services may receive visible notifications, screen content, requests and shared audio. Review the selected assistant, bridge and optional backups before starting. End the session before opening private content.
- **No Unwanted Cloud Audio:** Smart PTT keeps the microphone off at rest; *"Hey Jarvis"* wake word detection and Silero VAD run locally on-device.
- **Local-Only Bridge:** `bridge/claude-bridge.mjs` binds exclusively to `127.0.0.1`, disables Claude CLI tools/MCP, and strips API billing environment variables.

---

## Repository Structure

```text
phonedive/
├── .github/   # GitHub Actions CI & signed APK Release workflow
├── android/   # Kotlin Android app (AccessibilityService, AEC, Split-Screen, Vision/SoM, 7 providers)
├── ios/       # Swift 6 iOS app, Live Activity widget, loopback tunnel & Rust idevice FFI
├── bridge/    # Optional localhost bridge for your own Claude Code CLI login
├── docs/      # Parity matrix, Termux guide & brand assets
└── tools/     # Android (dev.sh) and iOS (ios-build.sh, iphone.sh) developer CLI scripts
```

See [NOTICE.md](NOTICE.md) for attributions and bundled open-source models.
