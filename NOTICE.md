# Notices

PhoneDive's code was written for this project. Two open-source projects shaped its design:

- [Freefall](https://github.com/walidboulanouar/freefall) (MIT): the line-command grammar that runs each line as it streams, instant commands that need no model, and the 0–1000 coordinate grid for DeepSeek.
- [Joyride](https://github.com/fundotinc/joyride) (MIT): an Android accessibility service that drives the phone for a voice agent.
- [Mobile Dive](https://github.com/PallavAg/mobile-dive) & [skydive-ios](https://github.com/JuanQuenga/skydive-ios) (Apache-2.0): the optional Skydive WebRTC provider integration (ChatGPT OAuth PKCE flow, desktop-to-phone action translation, ScreenCaptureKit custom audio device, and session guards).

Bundled models & SDKs:

- [Silero VAD](https://github.com/snakers4/silero-vad) (MIT): `assets/vad/silero_vad.onnx` finds speech in the microphone audio on the phone.
- [openWakeWord](https://github.com/dscripka/openWakeWord): `assets/wakeword/` holds the "Hey Jarvis" wake word models.
- [WebRTC](https://webrtc.org/) (BSD-3-Clause, via `stasel/WebRTC` on iOS and `io.getstream:stream-webrtc-android` on Android): peer connection transport for the optional Skydive provider.
