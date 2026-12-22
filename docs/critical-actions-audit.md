# PhoneDive critical actions audit

22 December 2026 · Working tree based on b94476e, including uncommitted changes.

The roadmap marked 25 actions Critical across Phases 1–4. All 25 now have code implementations across iOS, Rust (`DeviceHubFFI`), and Android, verified with offline unit tests and full builds on both platforms (Rust: 84/84, iOS `PhoneDiveLogicTests`: 47/47, iOS `Runtime`: 60/60, iOS `xcodebuild` Debug: succeeded, Android `testDebugUnitTest` + `assembleDebug`: succeeded). “Implemented” describes verified code and offline tests in this checkout; end-to-end physical-device latency and accuracy benchmarks still require connected hardware.

## Phase 1 · Understanding and voice
| ID | Status | What the implementation covers |
|---|---|---|
| 1 | Implemented | Gemini Live and OpenAI Realtime prompts ask the model to follow corrections, complete the goal, batch predictable chains, and verify visible results. |
| 2 | Implemented | Removed rigid refusal overrides (including `"Never refuse by saying you cannot control a phone or see the screen"` from OpenAI Realtime on both platforms) while preserving safety confirmations. |
| 3 | Implemented | iOS and Android expose Fast, Low, and Medium Gemini Live thinking levels and persist the selection. |
| 4 | Implemented | Low and Medium declare non-blocking tools and track interaction status until idle. Gestures remain serialized. |
| 5 | Implemented | Mixed Arabic–English dictation and recognition enabled on both platforms (Android `Voice.kt` quick bilingual switching in `auto` and `ar`; iOS `VoiceIO.swift` `.dictation` hint + bilingual `contextualStrings`). Needs live spoken QA on device. |
| 6 | Implemented | Both Gemini Live and OpenAI Realtime on iOS and Android buffer quiet-mode audio and replay it via `LiveQuestionDetector` when the model asks a clarifying question (English or Arabic). |
| 7 | Implemented | Live speech interruption immediately cancels in-flight native input (`cancelInFlightInput` / `phonedive_cancel_fast_op`), invalidates pending commands, and routes mid-task follow-ups through `BusyRequest` / Live steering queues. |

See [iOS Gemini](../ios/PhoneDiveApp/GeminiLiveClient.swift), [Android Gemini](../android/app/src/main/java/app/phonedive/GeminiLive.kt), [iOS Realtime](../ios/PhoneDiveApp/OpenAIRealtimeClient.swift), [Android Realtime](../android/app/src/main/java/app/phonedive/OpenAIRealtime.kt), [iOS Voice](../ios/PhoneDiveApp/VoiceIO.swift), and [Android Voice](../android/app/src/main/java/app/phonedive/Voice.kt).

## Phase 2 · Accuracy
| ID | Status | What the implementation covers |
|---|---|---|
| 10 | Implemented | `TargetResolver` enforces exact normalized label matching across generic taps and specialized shortcuts (`whatsapp`, `scrollUntil`, `waitFor`) on both iOS and Android. |
| 11 | Implemented | Duplicate or ambiguous targets (including WhatsApp contacts) are rejected and reported back as numbered candidates (`#N "Label"`) instead of picking the first partial match. |
| 12 | Implemented | `UITreePrioritizer` / `UiTreePrioritizer` replaced arbitrary 75-row / character clipping with priority budgeting (keeping focused inputs and top/bottom interactive controls) across all Live and turn-based paths. |
| 13 | Implemented | Set of Marks adds numbers to Live read-screen and action-result images. |
| 14 | Implemented | Monotonic `screenRevision` + `visualHash` / `contentSerial` tag observations so screenshot, UI tree, and element IDs share a common revision. |
| 15 | Implemented | Revision, hash/serial, window, node, and bounds checks reject stale targets after screen changes. |
| 16 | Implemented | `ActionOutcomeVerifier` (iOS) and post-tap revision checks (Android) detect unchanged safe taps and perform a 1-shot fresh-coordinate recovery retry before reporting the real outcome. |

See [iOS targets](../ios/PhoneDiveApp/UITree.swift), [iOS actions](../ios/PhoneDiveApp/PhoneController.swift), [Android targets](../android/app/src/main/java/app/phonedive/Screen.kt), and [Android actions](../android/app/src/main/java/app/phonedive/Executor.kt).

## Phase 3 · Speed
| ID | Status | What the implementation covers |
|---|---|---|
| 18 | Implemented | Native Rust `phonedive_type_ascii` executes full ASCII typing in a single FFI call (8 ms key hold + 8 ms gap, mid-string cancellable), alongside the reachable keypad check on iOS. |
| 19 | Implemented | Native Rust `phonedive_perform_touch_path` executes complete swipe, drag, and canvas drawing paths in a single FFI call with tightened `ScrollTrajectory` braking (`4 × 16 ms`) and mid-gesture cancellation. |
| 20 | Implemented | `BatchPolicy` extends multi-step batching beyond Calculator to form entry, drawing, and predictable multi-action chains with fresh checks between steps. |
| 21 | Implemented | iOS runs non-blocking background AX tree sync on frame arrival; Android refreshes a hot `cachedTree` via debounced 90 ms window/content accessibility events. |
| 22 | Implemented | iOS reduced default `uiTreeWaitMs` to 120 ms with zero-wait fallback when the AX worker is unhealthy; Android serves the hot cached tree (`250 ms` unchanged window) without blocking. |
| 23 | Implemented | Per-revision observation and JPEG screenshot caching on both iOS (`PhoneController`) and Android (`Screen.captureClean`) eliminates duplicate OCR and re-encoding for unchanged screens. |
| 24 | Implemented | The four-second iOS Gemini sparse-screen wait was removed. |

See [Rust fast input](../ios/Patches/fast-input.rs), [iOS planner](../ios/PhoneDiveApp/PhoneDiveAgent.swift), [iOS vision](../ios/PhoneDiveApp/VisionEngine.swift), [Android planner](../android/app/src/main/java/app/phonedive/Agent.kt), and [regression results](mobile-dive-investigation.md).

## Phase 4 · Capture and control
| ID | Status | What the implementation covers |
|---|---|---|
| 29 | Implemented | Experimental portrait-only iOS ScreenCaptureKit sharing uses the system picker (`SharedDisplay.swift`). Needs physical-device QA for permission, backgrounding, and touch alignment. |
| 30 | Implemented | Screen sharing pauses the Rust PNG producer (`phonedive_set_png_paused(true/false)`), non-HID commands (`device_info`, `list_apps`, `set_clip`) run outside `withHIDLock`, and mic health is tracked independently of controller transport. |
| 35 | Implemented | iOS requires a current frame and ready input, enforces startup timeout, and clears stale frames on disconnect. |
| 36 | Implemented | `ExecutionHealthGate` pauses physical actions immediately if screen capture, control transport, or (in voice-controlled sessions) microphone health is lost, while keeping typed sessions usable. |

See [screen sharing](../ios/PhoneDiveApp/SharedDisplay.swift), [controller readiness](../ios/PhoneDiveApp/PhoneController.swift), and [Android service health](../android/app/src/main/java/app/phonedive/AgentService.kt).

## Phase 6 · Benchmarks

- **Device benchmarks:** Automated unit tests and builds pass across Rust, iOS, and Android. Real-device speech latency, task completion, missed-tap rate, bilingual voice QA, and same-iPhone comparison against Mobile Dive require physical phones connected.
