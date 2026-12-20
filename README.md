# PhoneDive 10x

**The 10x Skydive for Android** — a real-time voice, vision, and Android-native AI operator running directly on Android 13–16 (API 33–36) with zero provider lock-in.

## What Makes PhoneDive 10x

- **5-Provider AI Brain (Zero Lock-In, OkHttp 5.5.1 Pooled Sockets):**
  - **Gemini Live (`gemini-live-1`)** — Full-duplex WebSocket (`BidiGenerateContent` + `contextWindowCompression` + `sessionResumption`), native Jordanian Arabic + English code-mixing, native neural voice with barge-in, event-driven clean window frames, and native tool calling (Free AI Studio tier: 20 sessions/day, up to 60 min each).
  - **ChatGPT Subscription (Official OpenAI SIWC OAuth)** — Policy-compliant PKCE OAuth (`chatgpt.tokens.use.direct`) hitting the Responses API (`POST /v1/responses`, `store: false`, `stream: true`) using your existing ChatGPT plan with zero Mac bridge.
  - **DeepSeek Flash (`deepseek-flash` / DeepSeek-V4.1-Flash)** — Streaming multi-action execution with prompt-cache-first ordering (`$0.003/1M` off-peak cached input).
  - **Gemini 3.8 Flash** — Free Google AI Studio streaming vision + text.
  - **Claude Code Bridge** — Your own Claude Pro/Max plan via local bridge (`bridge/claude-bridge.mjs`, personal use only).
- **Anti-Hijack 3-Mode Speaking UX:**
  - **Smart Tap / Walkie-Talkie PTT (Default):** Mic is physically **OFF** at rest. Tap the pill, hold **Volume Down**, or use the **Default Assistant gesture** to speak, with an 8s post-task follow-up window before auto-sleeping.
  - **Skydive Hands-Free Live:** Hardware near-field audio (`VOICE_COMMUNICATION` + AEC/NS) + RMS proximity gate + AI `ignore` command for side conversations.
  - **Silent Type Only:** Swipe the pill left anytime to open the inline Command & Mic-Mode bar over any app.
- **Speech-to-text for Arabic + English in one sentence:** With a Gemini key, the app records the audio, finds speech on the phone with Silero VAD, and streams each sentence to **`gemini-transcribe-live-1`**. The app decides the end of speech: a pause of 1.2 s by default (Settings → Voice → Pause). A task starts on the final text only; "open X and …" opens X while you still speak. With no key or no network, the Android `SpeechRecognizer` does the work. The last 10 sentences stay on the phone as WAV files in `files/stt/` for debugging.
- **Natural Arabic & English Voice Output:** Quiet text-only cards (default), free **`gemini-3.8-flash-tts`**, or **100% offline Jordanian Arabic (`ar_JO-kareem-medium` via Sherpa-ONNX TTS Engine)**.
- **Android Intent Teleportation (10x–30x faster than tapping UI):** Direct OS intents for Maps, Navigation, YouTube search, Play Store, Alarms/Timers, 19 Android Settings pages, 11 Default App Roles, plus 0ms offline tools (math, unit conversions, world clock, battery/storage).
- **Skill Memory & Teach-by-Showing:** Record any workflow once with your finger → replay semantically by `viewId`/label in ~1s with 0 LLM calls, plus per-app personal notes.
- **Phone Brain (Opt-In):** Read recent notifications, extract OTPs, and read clipboard context across apps.
- **Skydive-Grade Visuals & Reliability:** Android 13+ `AccessibilityInputConnection` (works in WebViews/Flutter/Compose), crisp 960px Q78 screenshots + Set-of-Marks (`#N`) auto-tagging, Region-aware safe swipes, expressive edge-flipping cursor, boxes/arrows/contrast-rimmed vector ink, and smart anchored movable answer cards with Follow-up/Copy/Speak.

## Build & Install

### Android (`android/`)

```sh
cd android
./gradlew assembleDebug
adb install -r app/build/outputs/apk/debug/app-debug.apk
```

### iOS (`ios/`)

See [ios/README.md](ios/README.md) for the standalone iOS 27 build (embedded `CellUse` loopback tunnel + Dynamic Island + multi-provider voice & vision).

See [docs/skydive-parity.md](docs/skydive-parity.md) for the complete Skydive → Android API 36 → PhoneDive 10x matrix.
