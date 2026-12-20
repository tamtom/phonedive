# PhoneDive

**Real-time voice, vision, and on-device AI operator for Android & iOS 27 — with zero provider lock-in.**

## Monorepo Layout

```text
phonedive/
├── android/      # Android 13–16 (API 33–36) app (`app.phonedive`)
├── ios/          # iOS 27 standalone Swift 6 app (`PhoneDive` + `PhoneDiveTunnel` + `PhoneDiveActivity`)
├── bridge/       # Shared Claude Code local bridge (`claude-bridge.mjs`)
├── docs/         # Architecture & parity matrix
└── tools/        # Android (`dev.sh`) & iOS (`ios-build.sh`) CLI helpers
```

## Shared Capabilities (Android & iOS)

- **5-Provider AI Brain (Zero Lock-In):**
  - **Gemini Live (`gemini-4-live` / `gemini-live-1`)** — Full-duplex WebSocket (`BidiGenerateContent` + `contextWindowCompression` + `sessionResumption` + configurable keep-alive), native Jordanian Arabic + English code-mixing, hardware AEC/NS, live screen frames, native tool calling, and strict silent-action muting (never narrates after actions).
  - **ChatGPT Subscription (Official OpenAI SIWC PKCE OAuth)** — Policy-compliant `chatgpt.tokens.use.direct` hitting the public Responses API (`POST /v1/responses`, `store: false`, `stream: true`) using your own ChatGPT plan.
  - **DeepSeek (`deepseek-flash` / `deepseek-chat`)** — Streaming line-by-line execution with prompt-cache-first ordering.
  - **Gemini 3.8 Flash** — Free Google AI Studio multimodal vision + SSE streaming.
  - **Claude Code Bridge** — Your own Claude Pro/Max subscription via `bridge/claude-bridge.mjs`.
- **Anti-Hijack 3-Mode Speaking UX:** Smart PTT (default, mic OFF at rest + follow-up window), Hands-Free Live (AEC/NS + side-conversation filter), and Silent Type.
- **Streaming Bilingual Speech-to-Text:** `gemini-transcribe-live-1` with configurable end-of-speech pause (default `1.2s`), early-open while speaking, debug WAV ring buffer (`stt/`), and offline fallback (Android `SpeechRecognizer` / Apple `SFSpeechRecognizer`).
- **Natural Bilingual Voice Output:** Quiet text-card mode (default), `gemini-3.8-flash-tts`, or system neural TTS (including Sherpa-ONNX Jordanian Arabic on Android and `AVSpeechSynthesizer` on iOS).
- **Instant Teleportation & 0ms Offline Tools:** Direct deep-link execution for Maps, Navigation, YouTube, Play Store / App Store, Settings pages, Apple Shortcuts / Android Roles, plus 0ms offline Battery, Storage, Time/Date, World Clock, Unit Conversions, and Calculator.
- **Skill Memory, Per-App Notes & Phone Brain:** 0-LLM macro replay, per-app personal notes injected into prompts, and opt-in Clipboard/OTP/Notification context.
- **Strict Safety Guard:** Explicit Yes/No confirmation (tap or spoken) before send, pay, buy, delete, post, install, call, or password actions.

## Platform-Specific Engines

| Feature | Android (`android/`) | iOS (`ios/`) |
|---|---|---|
| **Screen Vision** | API 34+ `takeScreenshotOfWindow()` + Accessibility tree + Set-of-Marks (`#N`) | On-device iOS 27 `CellUse` capture + Apple Vision AR/EN OCR + Set-of-Marks (`#N`) |
| **Control & Typing** | `AccessibilityService` + `AccessibilityInputConnection` | Embedded `NEPacketTunnelProvider` (`PhoneDiveTunnel`) + Rust `idevice` HID + Arabic `Cmd+V` paste |
| **Direct App Launch** | Android PackageManager & Intents | Upgraded Rust `phonedive_launch_bundle` over iOS `AppService` (50+ AR/EN app aliases) |
| **Live Overlay / Triggers** | Floating Pill, Volume-Down PTT, Default Assistant, Widget, Hey Jarvis wake word | Dynamic Island & Lock Screen Live Activity (`PhoneDiveActivity`), Action Button & Siri `AppIntents` |

## Build & Install

### Android
```sh
cd android
./gradlew assembleDebug
adb install -r app/build/outputs/apk/debug/app-debug.apk
```

### iOS (iOS 27 + Xcode 27)
```sh
cp ios/Config/Local.xcconfig.example ios/Config/Local.xcconfig
# Set PHONEDIVE_BUNDLE_ID and PHONEDIVE_TEAM in ios/Config/Local.xcconfig
bash tools/ios-build.sh
```

See [ios/README.md](ios/README.md) and [docs/skydive-parity.md](docs/skydive-parity.md) for full setup and parity details.
