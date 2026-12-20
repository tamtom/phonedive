# PhoneDive 10x vs OpenAI Skydive (Android API 36)

Validated against OpenAI Skydive docs, Joyride (`v0.1.27`), Freedive (`v0.6.2`), and live vivo I2408 (Android 16 / API 36) testing on 20 December 2026.

## Feature & Architecture Parity (+ 10x Android Extensions)

| Capability | OpenAI Skydive | PhoneDive 10x (Android API 36) |
|---|---|---|
| **Live Voice & Barge-In** | Continuous audio over WebRTC | **Gemini Live (`gemini-live-1`)** WebSocket (`BidiGenerateContent` + `contextWindowCompression` + `sessionResumption`), native Jordanian Arabic + English code-mixing, hardware AEC/NS + proximity RMS gate. |
| **Background-Noise Defense** | Conversational intent + mute button | **3-Mode Mic UX**: **Smart PTT (default — mic OFF at rest + 8s follow-up window)**, **Hands-Free Live** (near-field gate + AI `ignore`), **Silent Type**. Swipe pill left to switch in 1 tap. |
| **Real-Time Screen Vision** | Live desktop video (MediaProjection on Joyride) | **Zero-consent API 34+ `takeScreenshotOfWindow()`**: event-driven 720px Live frames + crisp **960px Q78** screenshots + automatic **Set-of-Marks (`#N`)** tags on unlabeled screens (games, canvases, vivo Calculator). |
| **Natural Spoken Replies** | Streaming cloud voice | Native 24kHz PCM in Live mode + **`gemini-3.8-flash-tts`** (free Arabic+EN) + **Sherpa-ONNX offline Jordanian Arabic (`ar_JO-kareem-medium`)** engine support + **Anchored Movable Answer Cards** with Follow-up/Copy/Speak. |
| **Text Entry & Chords** | OS accessibility + IME (`SkydiveEditor`) | Android 13+ **`AccessibilityService.onCreateInputMethod()`** (`AccessibilityInputConnection`: `commitText`, `IME_ACTION_SEARCH/GO/NEXT`, `Ctrl+A/C/V/Z`, arrows, `BackSpace`) + `ACTION_SET_TEXT` fallback. |
| **Pointer, Gestures & Drag** | Cursor + continuous strokes | Expressive edge-flipping Skydive pointer, dual-ring tap ripple, continuous `StrokeDescription` drag, Freedive-style `Region`-aware safe swipe routing, live screen-change guard, `(fingerprint, cmd)` loop killer. |
| **Visual Annotations & Ink** | Pen strokes + captions | `point`, `box`, `arrow`, and multi-color contrast-rimmed vector `draw` strokes. |
| **Global Activation** | `Control + Space` | **Default Android Assistant (`RoleManager.ROLE_ASSISTANT`)**, **Hold Volume-Down Walkie-Talkie PTT** (double-press to hard stop), Quick Settings Tile, Home Widget, and **"Ask PhoneDive" Text Selection Menu**. |
| **10x: Intent Teleportation** | *(Not in Skydive)* | **0.1–0.4s deep-link execution** for Maps (`geo:`), Navigation, YouTube search, Play Store (`market://`), Alarms/Timers, **19 Android Settings pages**, **11 Default App Roles**, and **0ms offline tools** (math, unit conversions, world clock, battery/storage). |
| **10x: Skill Memory & Teach-by-Showing** | *(Not in Skydive)* | Record any multi-step workflow once with your finger → replay semantically by `viewId`/label in ~1s with **0 LLM calls** + per-app personal notes. |
| **10x: Phone Brain** | *(Not in Skydive)* | Opt-in `NotificationListenerService` + `ClipboardManager` tools (`read_notifs`, `read_clip`, automatic OTP extraction). |
| **10x: Multi-Provider Freedom** | ChatGPT Pro only | **Gemini Live (Free 20 sessions/day)**, **ChatGPT Subscription (Official SIWC PKCE OAuth → Responses API)**, **DeepSeek Flash (`$0.003/1M` cached)**, **Gemini 3.8 Flash (Free)**, and **Claude Code Bridge** — all over **OkHttp 5.5.1** pooled sockets. |
