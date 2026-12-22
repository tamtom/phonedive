# Why Mobile Dive feels faster on iPhone

22 December 2026 · PhoneDive `b94476e` with the local drawing changes, compared with [Mobile Dive 1.0 build 24](https://github.com/PallavAg/mobile-dive/tree/34a4eaceba599d1ce650d0dcd99af8a0a968f096). The earlier PhoneDive revision `3d5ecb1` was checked separately. The actual installed versions, provider, connection and task for the reported comparison are unknown.

**The largest avoidable delay is between actions.** Mobile Dive lets Skydive see new frames as they arrive and perform several known actions before asking for more context. PhoneDive often stops to decide again after a single tap. It can even wait for a completely new screen description when the only thing that changed was the number above a keypad.

This is a source investigation and an offline replay. No live head-to-head timing, claim about relative model intelligence, or speed multiplier follows from these results.

## Implementation and offline checks

The investigation below describes the original checkout. The current implementation changes the following behavior. All comparisons used local fixtures. No phone, account sign-in, provider inference, or paid test was used.

| Check | Original | Current |
|---|---|---|
| Request “Play” with two Play buttons | Picked the first | Requires an explicit target |
| Request “Play” with Playlists and Play Next | Selected Playlists | Declines both |
| Same numbered button moves 40 grid units | Accepted | Rejected |
| Tap outside the 0–1000 grid | Parsed, then clamped | Rejected during parsing |
| 60-row sample table in the iOS Live result | 40 complete rows and part of row 41 | 60 complete rows |
| Four known Calculator taps on a stable native keypad | No tap pairs eligible for the fast path | Three pairs eligible, each requires a fresh check |
| iOS image turn | Up to two analyses of different frames | One observation and an optional JPEG from the same frame |
| iOS wait after a sparse settled result | Up to four extra seconds | No separate sparse-content wait |
| Live pause setting on a new install | 1,200 ms | 800 ms, existing preferences preserved |

The keypad check exercises the eligibility policy. It excludes time for acquiring the next frame, accessibility, gesture delivery, network and inference. No live speedup or accuracy percentage has been established. A failed check ends the batch and returns the new screen for replanning. Navigation still requires a fresh decision. The two platforms now record successful actions in Live memory and check interruption and session state between commands. An in-progress gesture can still finish.

**iPhone capture.** Under Advanced, enable System screen sharing before starting the session. It requires the iOS picker and portrait orientation. The app uses the shared display for observations and keeps the paired device session for control and geometry. Its native capture producer can still run, so battery and CPU savings are unverified. Closing sharing ends the session. Leave the setting off for the existing PNG path. This needs a physical iPhone to verify permission handling, orientation, background capture, touch alignment and recovery.

**Provider choices.** Fast keeps the existing minimal Gemini reasoning behavior. Low and Medium use non-blocking tools and wait for interaction idle so a spoken update does not end a task. Try Low first for ambiguous requests. The user retains their model and billing configuration. No automatic promotion to another provider was added. See [Gemini thinking](https://aistudio.google.com/docs/live-api/thinking), [Gemini Live 1](https://aistudio.google.com/docs/models/gemini-live-1) and [Gemini 4 Live](https://aistudio.google.com/docs/models/gemini-4-live).

[Gemini Live Duplex 1](https://aistudio.google.com/docs/models/gemini-live-duplex-1) requires a Live Interactions adapter. [GPT-Live](https://developers.openai.com/api/docs/guides/live) supports delegated work and video with separate billing for the voice session and backend. Neither is interchangeable with the current model ID. A hybrid could route difficult screens to a separate planner, which adds another round trip and a second disclosure of screen contents. No such routing is enabled.

[Sign in with ChatGPT](https://developers.openai.com/siwc/token-sharing-open-source) remains available for eligible Responses API calls.

Run the regression cases from the project root with `(cd ios && swift test --filter LiveControlTests)` and `(cd android && ./gradlew testDebugUnitTest --tests app.phonedive.LiveControlTest)`. On physical hardware, compare Fast and Low on the same account, device, capture source and network. Use a repeated digit, a corrected instruction during execution, mixed-language dictation, a moved target and a cancelled action. Measure speech end to first action, successful completion, wrong taps, missed corrections and total usage separately.

## Cross-check against Neon's report

Both reviews examined [Mobile Dive build 24](https://github.com/PallavAg/mobile-dive/tree/34a4eaceba599d1ce650d0dcd99af8a0a968f096). This comparison also checks PhoneDive's uncommitted changes against the [critical-action audit](critical-actions-audit.md). The additions below are recommendations. No new phone or provider benchmarks were run.

### What the original roadmap missed

| Addition | Evidence and practical test |
|---|---|
| Start on a known screen | Mobile Dive [presses Home and waits for a later frame and a different foreground process](https://github.com/PallavAg/mobile-dive/blob/34a4eaceba599d1ce650d0dcd99af8a0a968f096/iOS/App/FlightLive.swift#L605-L624) before enabling actions. [PhoneDive starts the provider](../ios/PhoneDiveApp/PhoneDiveAgent.swift#L167-L207) while its own controls may still be visible. Offer an optional Start on Home mode. Verify the destination before any tap. Preserve the current app when the user wants help with what is already open. |
| Simplify the first screen and tester setup | [Mobile Dive](https://github.com/PallavAg/mobile-dive/blob/34a4eaceba599d1ce650d0dcd99af8a0a968f096/iOS/App/LiveView.swift#L380-L405) emphasizes a single start action and has a [TestFlight path](https://github.com/PallavAg/mobile-dive/blob/34a4eaceba599d1ce650d0dcd99af8a0a968f096/README.md). [PhoneDive](../ios/PhoneDiveApp/ContentView.swift#L58-L90) also displays model selection, quick commands, tips and suggestions. Compare time to the first successful task for a clean install and for a returning user. Distribution affects onboarding only. |
| Resume interrupted developer support downloads | After confirming the developer image is missing, Mobile Dive [downloads before reconnecting its local VPN](https://github.com/PallavAg/mobile-dive/blob/34a4eaceba599d1ce650d0dcd99af8a0a968f096/iOS/App/FlightLive.swift#L220-L271), [resumes partial transfers](https://github.com/PallavAg/mobile-dive/blob/34a4eaceba599d1ce650d0dcd99af8a0a968f096/iOS/App/FlightAssets.swift#L329-L361) and bounds retries. PhoneDive already [checks the device and tries two mirrors](../ios/Patches/phone-ddi.rs#L214-L249) and [continues setup after returning from Settings](../ios/PhoneDiveApp/PairingSheet.swift#L83-L112). Test losing Wi-Fi halfway through and a network that needs the owner's VPN to reach the download. |
| Test false confirmations separately from missed taps | Mobile Dive [reproduced a Return key and a swipe being blocked by a nearby Buy label](https://github.com/PallavAg/mobile-dive/blob/34a4eaceba599d1ce650d0dcd99af8a0a968f096/Docs/Investigations.md#L339-L345). [PhoneDive's iOS guard](../ios/PhoneDiveApp/Prompt.swift#L173-L197) checks a tap target or nearest label. The reported page-wide failure does not directly apply. Test a harmless button beside Buy, a swipe past it, and an actual purchase tap. Keep the approval for the purchase. |

### Where Neon added detail to existing actions

1. **Move whole gestures and short strings into the native driver, action 26.** We compared key delays and grouped model calls. A separate cost remains inside a single command. [Mobile Dive](https://github.com/PallavAg/mobile-dive/blob/34a4eaceba599d1ce650d0dcd99af8a0a968f096/iOS/App/FlightDriver.swift#L199-L210) submits a string or a swipe in one native call. PhoneDive submits [individual ASCII keys](../ios/PhoneDiveApp/PhoneController.swift#L1878-L1891) and [each swipe point](../ios/PhoneDiveApp/PhoneController.swift#L2048-L2060). The [current vertical scroll tail](../ios/PhoneDiveApp/PhoneController.swift#L73-L98) schedules 6 × 32 ms versus [4 × 16 ms](https://github.com/PallavAg/mobile-dive/blob/34a4eaceba599d1ce650d0dcd99af8a0a968f096/iOS/Vendor/RoamRun/RoamRunDevice/src/lib.rs#L1434-L1449). That is 128 ms less programmed delay when the tail runs, before any other costs. Test exact text, final scroll position, cancellation and touch release. Retain Unicode input. Android already has [whole-field and gesture APIs](../android/app/src/main/java/app/phonedive/Executor.kt#L205-L258).
2. **Prepare input during the sharing picker and isolate slow lookups, actions 29–34.** Mobile Dive [warms input and app names concurrently](https://github.com/PallavAg/mobile-dive/blob/34a4eaceba599d1ce650d0dcd99af8a0a968f096/iOS/App/FlightDriver.swift#L10-L53) [while the picker is open](https://github.com/PallavAg/mobile-dive/blob/34a4eaceba599d1ce650d0dcd99af8a0a968f096/iOS/App/FlightLive.swift#L247-L254). It schedules input, foreground checks and name lookups separately. PhoneDive already [preconnects](../ios/PhoneDiveApp/PhoneDiveAgent.swift#L146-L160) and [separates app discovery from launch](../ios/Patches/quick-launch.rs#L1-L5). Time the first tap during a slow tree refresh. Verify whether disabling the PNG producer while sharing reduces delay. [Current sharing ignores the PNG output](../ios/PhoneDiveApp/PhoneController.swift#L871-L875) while the [native session still requests it](../ios/PhoneDiveApp/PhoneController.swift#L343-L346). Shared resources alone do not prove saturation.
3. **Monitor the actual microphone stream, actions 30 and 36.** Mobile Dive [takes audio and screen from one system stream](https://github.com/PallavAg/mobile-dive/blob/34a4eaceba599d1ce650d0dcd99af8a0a968f096/iOS/App/Capture.swift#L328-L360). Its [watchdog](https://github.com/PallavAg/mobile-dive/blob/34a4eaceba599d1ce650d0dcd99af8a0a968f096/iOS/App/ControlRecovery.swift#L26-L38) checks for missing audio buffers, retries acquisition at 1.5-second intervals and gives up after 20 seconds. PhoneDive [already mixes audio and restarts its keep-alive](../ios/PhoneDiveApp/BackgroundKeepAlive.swift#L14-L49). Its [new sharing path](../ios/PhoneDiveApp/SharedDisplay.swift#L72-L110) captures only the screen. Test a video starting, a route change and Siri. Distinguish missing buffers from a person pausing and from intentionally muted or typed sessions.
4. **Recover input and the conversation independently, actions 33–37.** Mobile Dive [tries a new foreground connection before replacing the driver](https://github.com/PallavAg/mobile-dive/blob/34a4eaceba599d1ce650d0dcd99af8a0a968f096/iOS/App/ControlRecovery.swift#L1-L23). [Eligible call drops allow up to three rejoins](https://github.com/PallavAg/mobile-dive/blob/34a4eaceba599d1ce650d0dcd99af8a0a968f096/iOS/App/FlightLive.swift#L572-L604) with healthy media, a fresh view revision and the last answer. Full conversation restoration is unproven. PhoneDive already returns to the prior app after some confirmations. Verify that recovery never resends an uncertain tap or a stale approval.
5. **Test Gemini speech sensitivity and pause together, action 27.** Neon's high sensitivity and 550 ms are proposed settings. [PhoneDive currently uses low end sensitivity](../ios/PhoneDiveApp/GeminiLiveClient.swift#L493-L500) and an 800 ms default on new installs. Compare early cutoffs and time to first correct action on English, Arabic and mixed requests before changing the default.

### What to keep from the original comparison

We already covered the different backend and WebRTC transport, repeated frames after changes, intermediate receipts, app-change checks, UI-tree waits, duplicated OCR, sparse-screen delays, prompt restrictions, and inline notifications. The current build implements only part of that roadmap.

- [Build 19's timing table](https://github.com/PallavAg/mobile-dive/blob/34a4eaceba599d1ce650d0dcd99af8a0a968f096/Docs/Checks.md#L48-L66) compares two Mobile Dive builds. The 32–86 ms result ends at a local peer on the same phone. [The 268 ms PNG median and 2,218 callbacks](https://github.com/PallavAg/mobile-dive/blob/34a4eaceba599d1ce650d0dcd99af8a0a968f096/Docs/Investigations.md#L127-L137) came from a separate lab experiment. None measures PhoneDive's cloud latency or delivered frame rate.
- [PhoneDive's build script](../ios/Scripts/build-native.sh#L132-L144) sets a 34 ms touch hold and a 15 ms keyboard hold. The Swift ASCII loop now requests 16 ms between keys. The old 80 ms consecutive-tap branch was unreachable. Adding those numbers together cannot establish observed typing or tap times.
- [The 128-action guard](https://github.com/PallavAg/mobile-dive/blob/34a4eaceba599d1ce650d0dcd99af8a0a968f096/iOS/App/PhoneSession.swift#L421-L433) sets a maximum. It does not tell us how many commands the model normally emits. Neither review establishes what share of the experience comes from the model or how much of the gap engineering changes will close.

## Original investigation

## Follow one request

Say “Open Calculator and tap 7, plus, 5, equals.” Consider the four button presses with the keypad already visible. Local math answers, keyboard input, direct launches and learned routines take different paths.

| Path | Work between button presses |
|---|---|
| Mobile Dive | Skydive can issue all four clicks together. The client checks the screen revision, freshness and command ID, dispatches touches in order, and schedules an updated picture without waiting for OCR. A switch, failed action or scroll invalidates dependent taps. The actual number of commands chosen by Skydive is unknown. |
| PhoneDive ChatGPT, DeepSeek and other turn-based planners | Each ordinary tap ends the current plan. Four individual taps require four model turns, plus any separate navigation and verification. A stream without a newline buffers its last command until completion. Even if an earlier line ends a turn, the caller normally waits for the stream to finish. |
| PhoneDive Gemini Live and OpenAI Realtime | One tool call can hold several taps. After a successful intermediate tap, the client waits for stability and re-analyzes the screen. If pixels changed and the next target is a numbered element, it stops the batch. The result display can change even when the keys are identical. The function then performs its final stability check and observation. |

**The fast branch is unreachable.** [Commands.swift](../ios/PhoneDiveApp/Commands.swift#L48) marks every tap as screen-changing. Both [Gemini Live](../ios/PhoneDiveApp/GeminiLiveClient.swift#L970) and [OpenAI Realtime](../ios/PhoneDiveApp/OpenAIRealtimeClient.swift#L890) put the 80 ms tap-pair path in the opposite branch. The [turn-based executor](../ios/PhoneDiveApp/PhoneDiveAgent.swift#L982) returns that same flag as the reason to stop. This also occurs before the UI tree was added.

Mobile Dive's [instructions](https://github.com/PallavAg/mobile-dive/blob/34a4eaceba599d1ce650d0dcd99af8a0a968f096/iOS/App/PhoneSession.swift#L15-L24) encourage grouping actions that need no new information. Its [execution loop](https://github.com/PallavAg/mobile-dive/blob/34a4eaceba599d1ce650d0dcd99af8a0a968f096/iOS/App/PhoneSession.swift#L424-L519) can return results while a batch is still running. It remembers receipts by command ID. A repeated delivery can get the old receipt without another tap. A genuinely repeated digit gets its own ID.

## What the timings establish

**PhoneDive replay.** I compiled the actual Swift command parser and [screen stability tracker](../ios/Runtime/Sources/PhoneProbeCore/ScreenStabilityEngine.swift#L134) on the Mac. Each simulated tap changed a small patch on the first subsequent frame, then the frame remained stable. I used the controller's 40 ms timeout tick, starting each run just after a capture. These are deterministic simulated wait times. They exclude voice, model, network, gesture delivery, UI tree, OCR and JPEG work.

| Interval between synthetic captures | One stability check | Four such checks | One check after a hypothetical verified batch |
|---|---:|---:|---:|
| 67 ms | 335 ms | 1.34 s | 335 ms |
| 100 ms | 400 ms | 1.60 s | 400 ms |
| 200 ms | 600 ms | 2.40 s | 600 ms |
| 400 ms | 800 ms | 3.20 s | 800 ms |

With the change already visible at entry, four checks took 1.072–1.60 s. Without a detected change they took 3.20 s across these cadences. Each row multiplies the isolated check by four. It does not model retries, overlapping work or an entire task. Both `3d5ecb1` and the current checkout produced the same results.

**Mobile Dive's own experiments.** In their [screen-source experiment](https://github.com/PallavAg/mobile-dive/blob/34a4eaceba599d1ce650d0dcd99af8a0a968f096/Docs/Investigations.md#L127-L137), 12 repeated PNG reads had a 268 ms median fetch and decode. ScreenCaptureKit produced 2,218 callbacks in about 58 seconds. Callbacks are distinct from delivered frames. These are their test results, not PhoneDive measurements.

Their [build 18 to 19 tests](https://github.com/PallavAg/mobile-dive/blob/34a4eaceba599d1ce650d0dcd99af8a0a968f096/Docs/Checks.md#L47-L68) on an iPhone 18 Pro report a local tap going from 58–59 to 23 ms, 47 characters from 3.05–3.11 to 0.45–0.49 s, and a changed screen reaching a local WebRTC peer in 32–86 ms in build 19. The peer ran on the same phone. None measures a complete cloud task. Comparing their 23 ms tap with a PhoneDive voice task measured in seconds would be misleading.

## Where the experience diverges

### 1. The backend and the connection

Mobile Dive [requests a Skydive session](https://github.com/PallavAg/mobile-dive/blob/34a4eaceba599d1ce650d0dcd99af8a0a968f096/iOS/App/GlideAccount.swift#L158-L168) with low reasoning effort and a desktop computer action vocabulary. It translates these actions into phone gestures. WebRTC carries screen video and the microphone, with an ordered channel for commands. OpenAI [describes Skydive](https://help.openai.com/en/articles/20001745-using-skydive-on-mac-and-windows) as capable of starting work during speech. The public client source cannot explain how its backend predicts actions or how often it does so.

Our [ChatGPT planner](../ios/PhoneDiveApp/Planners.swift#L72) makes a streaming Responses request per turn with instructions, text and sometimes a JPEG. Our OpenAI Realtime and Gemini Live modes already maintain live audio sessions, but they invoke our own command parser and wait for tool results. Switching our HTTP or WebSocket transport to WebRTC alone would leave those waits intact.

For a separate experiment, [GPT-Live](https://developers.openai.com/api/docs/guides/live) documents audio and video over WebRTC with [client delegation](https://developers.openai.com/api/docs/guides/live-delegation). It requires API access and separate billing. It would still need a phone executor and validation. There is no evidence it matches Skydive's performance.

### 2. The model sees the display sooner

Mobile Dive uses [ScreenCaptureKit with explicit user sharing](https://github.com/PallavAg/mobile-dive/blob/34a4eaceba599d1ce650d0dcd99af8a0a968f096/iOS/App/Capture.swift#L320-L360), up to 1,536 pixels tall on a regular portrait phone. [Its sender](https://github.com/PallavAg/mobile-dive/blob/34a4eaceba599d1ce650d0dcd99af8a0a968f096/iOS/App/PhoneSession.swift#L236-L325) prioritizes resolution, starts WebRTC at 3 Mbps, wakes on changes, repeats the new image at short intervals, then refreshes roughly once per second. If a tap gets no new picture, a 90 ms timer requests a refresh in parallel. A drag gets a distinct wait before the result goes back.

PhoneDive's [native patch](../ios/Patches/devicehub-media-diagnostics.patch#L395) reads PNGs over a reusable connection, checks orientation and schedules the next capture 65 ms after publishing. That gap alone does not imply 15 fps. The active patched build differs from the old probe template. Our [Gemini](../ios/PhoneDiveApp/GeminiLiveClient.swift#L208) and [Realtime](../ios/PhoneDiveApp/OpenAIRealtimeClient.swift#L213) clients limit ordinary pushes to at most once per 1.0 and 1.5 seconds respectively and suppress them during tools. Forced and tool-result frames have separate paths. Live JPEGs use a maximum dimension of 768. A model may miss a new control until the current tool finishes processing.

### 3. Our accessibility tree helps targeting but can delay every observation

Mobile Dive checks the [foreground process on a separate loop](https://github.com/PallavAg/mobile-dive/blob/34a4eaceba599d1ce650d0dcd99af8a0a968f096/iOS/App/FlightLive.swift#L638-L682), with 250 ms between checks. It does not send a full accessibility tree. That trades some certainty for speed. It can miss a switch until the next read, and an in-app modal can keep the same process ID.

Keep PhoneDive's UI tree. The expensive part is how we wait for it. [PhoneController](../ios/PhoneDiveApp/PhoneController.swift#L899-L981) requests a refresh after an action and overlaps it with settling. An already fresh cached tree can return immediately. A miss can then wait up to another 1,400 ms before [Vision](../ios/PhoneDiveApp/VisionEngine.swift#L28) runs OCR even with a complete tree. Fewer than eight fast text detections trigger a second, accurate pass. An image turn can [run the observation again](../ios/PhoneDiveApp/PhoneDiveAgent.swift#L694-L716), allowing up to four OCR passes. The two observations can also come from different frames.

The [Rust worker](../ios/Patches/ax-tree.rs#L1115) registers as available before it receives the first tree. It can remain available while reconnecting. That can turn a temporary outage into repeated waits. The earlier physical demo predates this feature, so this is a risk for the current source, not an explanation for all prior slowness.

### 4. A low element count can look like a loading page

[Gemini Live](../ios/PhoneDiveApp/GeminiLiveClient.swift#L998-L1038) retries when a changed screen has fewer than three elements in the middle 75% of its height. It checks every 250 ms plus analysis time against a four-second deadline. A canvas, photo, video or empty search result can legitimately stay sparse. The final check can overrun the deadline. A successful retry updates the frame and observation but leaves the old hash attached to them. Its diagnostic counter also excludes analysis time. This branch is specific to Gemini Live on iOS.

### 5. Voice, feedback and recovery

- [PhoneDive's defaults](../ios/PhoneDiveApp/PhoneDivePrefs.swift#L378) give someone 1.2 seconds to pause. Gemini Live uses that by default. The Gemini transcription path can wait longer for late text. Apple speech can finalize earlier. OpenAI Realtime requests 550 ms of silence. A subset of [app launches](../ios/PhoneDiveApp/PhoneDiveAgent.swift#L91) already starts on partial text. Shortening the pause helps first action only and can split Arabic or mixed-language requests.
- When text-to-speech is enabled, [turn-based replies](../ios/PhoneDiveApp/PhoneDiveAgent.swift#L1103) pause transcription. [OpenAI Realtime](../ios/PhoneDiveApp/OpenAIRealtimeClient.swift#L535) stops playback on speech, but its current multi-command loop does not check a per-request cancellation ID before every step. Gemini does check cancellations between commands. Faster batches need an interrupt that works while input is in flight.
- Mobile Dive [keeps voice available during control recovery](https://github.com/PallavAg/mobile-dive/blob/34a4eaceba599d1ce650d0dcd99af8a0a968f096/Docs/Architecture.md#voice-and-input), pauses taps on microphone loss and supports [inline notification replies](https://github.com/PallavAg/mobile-dive/blob/34a4eaceba599d1ce650d0dcd99af8a0a968f096/iOS/App/SessionNotices.swift#L122-L181). PhoneDive has a Live Activity, a reply inbox, voice replies and reconnection logic. Its [session attachment](../ios/PhoneDiveApp/PhoneController.swift#L803-L840) can report success after four seconds even without a first frame. Disconnect does not clear the previous frame, and [Start](../ios/PhoneDiveApp/PhoneDiveAgent.swift#L167) uses session presence for its ready message. That can make a control failure feel like the assistant is ignoring you.
- Both apps use direct launch and cached app lists. PhoneDive already has [background discovery](../ios/Patches/quick-launch.rs#L353), semantic targets, Unicode paste and local shortcuts. The tap hold difference is only 34 versus 20 ms. PhoneDive adds [22 ms per printable ASCII character](../ios/PhoneDiveApp/PhoneController.swift#L1830) at the Swift layer. Mobile Dive uses [8 ms pacing](https://github.com/PallavAg/mobile-dive/blob/34a4eaceba599d1ce650d0dcd99af8a0a968f096/iOS/Vendor/RoamRun/RoamRunDevice/src/lib.rs#L1267). Input acknowledgement and visible completion need separate timing.

## Recommended order

1. **Make readiness and timing trustworthy.** Require a frame from this session, input readiness and a valid view before accepting touches. Clear old frames on disconnect. Record monotonic times for speech end, final transcript, first model output, input queued, touch delivered, visible change, stability, tree wait, OCR, image send and verified result. Capture no screen or transcript content. Today `hid_ms` can include mid-batch analysis and `ocr_ms` can include tree and content waits.
2. **Allow verified action groups.** Begin with known keypad layouts and focus → type → search. Resolve targets once from a trusted, current layout. Recheck the relevant region and app identity between actions. Stop on changed layout, overlay, failed input, user interruption or uncertainty. Never batch through a confirmation or reuse numbered targets after navigation. Verify the final state once. Update prompts and executors together. Do not simply remove tap from the screen-change list.
3. **Make one observation per frame.** Give each picture a session ID, revision and timestamp. Publish the latest allowed image promptly, merge a matching UI tree as soon as available, and use OCR for gaps. Avoid blocking on a disconnected tree worker. Use a targeted wait only when an unresolved target or safety check requires it. Replace Gemini's element-count timer with evidence of pending content, and always publish matching frame, hash and tree.
4. **Separate screen sharing from input.** Pilot optional ScreenCaptureKit sharing with clear system consent and the existing paired touch driver. Keep the PNG fallback. Honor each provider's media limits. Continue voice during recovery, reject stale input and never repeat an uncertain action. Keep local safety checks and explicit approval for consequential actions.
5. **Compare providers after reducing our own waits.** Reuse existing credentials and test the same PhoneDive provider before and after each change. Evaluate a documented live-video API separately if funded. Mobile Dive is iOS-only. Android already uses [window-aware batches](../android/app/src/main/java/app/phonedive/Agent.kt#L944) and [native accessibility reads](../android/app/src/main/java/app/phonedive/GeminiLive.kt#L746). Port the measurement and safe grouping principles, not the iOS capture workaround.

## What would verify the improvement

Use the same iPhone, Wi-Fi, language, initial state and spoken wording. Alternate runs and separate cold startup from a warm call. Compare Calculator with a repeated digit and a follow-up, searching in a long list, typing English and Arabic into an unsent draft, drawing on a blank canvas, and interrupting a running sequence. Include a modal appearing mid-batch, a failed tap, a missing microphone and a forced app switch. Record the first correct visible action, the time to the correct final state, model turns, retries, wrong taps, and any action after Stop. Report errors alongside latency, including failed trials. Check actual digits and text, not just command acknowledgements.

## Follow-up • Gemini Live missed intent and wrong taps

The reported difference involved Gemini Live on iPhone. Treat these as separate failure modes. No recording or event trace of that comparison was available. The current checkout contains UI-tree and drawing work that may postdate the installed phone build.

### What steers Gemini

- **Reasoning.** [The live session setup](../ios/PhoneDiveApp/GeminiLiveClient.swift#L395-L487) omits a thinking level and declares all five functions blocking. Both selectable Gemini models therefore use Google's fast default. The app's adaptive reasoning picker applies only to turn-based planners. [Google's Live thinking guide](https://aistudio.google.com/docs/live-api/thinking) recommends deeper reasoning for multi-step work and requires non-blocking function declarations and interaction-status tracking for it. Retain a single, cancellable input queue even with asynchronous model calls.
- **Instructions.** [Mobile Dive](https://github.com/PallavAg/mobile-dive/blob/34a4eaceba599d1ce650d0dcd99af8a0a968f096/iOS/App/PhoneSession.swift#L15-L24) tells Skydive how to fill in missing details, choose another route, and check an uncertain result before repeating a step. [Our Gemini instructions](../ios/PhoneDiveApp/ModelPrompts.swift#L223-L260) also request persistence, but emphasize speed, silence, shortcut choice and a text command grammar. They discourage re-reading after an action even when the returned table is incomplete. The language rule restricts responses and drafts. It does not lock the microphone to an input language.
- **Corrections.** [Steer and Queue](../ios/PhoneDiveApp/PhoneDiveAgent.swift#L353-L379) explicitly exclude live models. ChatGPT gets the original instruction and an ordered list of corrections [on every planning turn](../ios/PhoneDiveApp/Prompt.swift#L44-L84). Gemini hears audio directly. [A generic interruption](../ios/PhoneDiveApp/GeminiLiveClient.swift#L570-L646) stops playback, while explicit tool cancellation IDs control which pending steps are dropped. An interruption alone does not locally invalidate the remaining commands. The default quiet setting [suppresses audio after an action](../ios/PhoneDiveApp/GeminiLiveClient.swift#L649-L689), even when the model asks a necessary question. A final transcript ending in a question mark can still surface as text.
- **Screen context.** [Live frames](../ios/PhoneDiveApp/VisionEngine.swift#L75-L81) are unnumbered JPEGs. Idle pushes carry no element table. The explicit read tool can return up to 75 elements. The [ordinary action result](../ios/PhoneDiveApp/GeminiLiveClient.swift#L1075) clips the formatted table at 2,200 characters. Google documents a [one-frame-per-second limit](https://aistudio.google.com/docs/live-api/capabilities#send-video) for this video input route. Faster local capture helps choose a fresher picture, but cannot by itself deliver every change to this model. Our forced sends bypass the local timer. A successful WebSocket write does not prove the model consumed that picture.
- **Memory.** After a tool attempt, [the recorder receives the requested command string](../ios/PhoneDiveApp/GeminiLiveClient.swift#L809-L819) even if execution failed, stopped partway through or timed out. The [reconnection summary](../ios/PhoneDiveApp/ConversationMemory.swift#L43-L109) can therefore describe steps the phone never completed. Within an uninterrupted call Gemini also receives actual tool results.

### Offline findings

Compiled the current parser, screen formatter, and the extracted production label and stale-reference functions against synthetic controls. No actions were sent to a phone.

1. With “Playlists” first and “Play Next” second, [label resolution](../ios/PhoneDiveApp/PhoneController.swift#L1528-L1558) resolved “Play” to “Playlists”. With two exact “Play” buttons it picked the first. This resolver is shared with ChatGPT.
2. The [live stale-reference check](../ios/PhoneDiveApp/GeminiLiveClient.swift#L857-L873) accepted a same-label button that moved 40 grid units. A raw coordinate has no numbered reference to check. This does not prove a wrong hit, but it leaves ambiguity when a list changes.
3. A synthetic 60-button table with labels “Sample item number N” and an enabled flag yielded 3,279 characters. The normal live tool result retained 40 complete rows and part of row 41. The exact count depends on label length. The ChatGPT prompt would include all 60 rows.

### Recommended test order

1. Replay identical spoken and typed requests with the same provider, including a correction mid-action. Record the requested goal, proposed tool and resolved target separately using synthetic examples. Test repeated labels, a changing list, a sparse canvas and a switch of apps. Judge the visible outcome.
2. Validate exact targets, stop on ambiguity, reject outdated coordinates and pair frames with complete relevant rows. Save actual results in memory. Let short clarifying questions through, and stop queued work as soon as the owner corrects it.
3. Compare the current prompt with a short goal-oriented prompt, holding model and media constant. Then compare default reasoning with LOW using the required asynchronous tool lifecycle. Preserve confirmation checks. Measure correct completions, incorrect taps and actions after a correction alongside latency.

## Replay the local timing check

Run this on a Mac with Swift from the PhoneDive repository root. It compiles the production parser and tracker with a synthetic frame source. No phone, account or model is involved.

```bash
work=$(mktemp -d)
cat > "$work/main.swift" <<'SWIFT'
import Foundation
let sample = ViewportSample(pixels:Array(repeating:UInt8(20), count:2048))
var digit = sample.pixels
for i in (0..<6) {for j in 0..<4 {digit[(i+8)*32 + j + 24] = 240}}
let result = ViewportSample(pixels:digit)
let lines = ["tap #7","tap #12","tap #5","tap #16"]
let taps = lines.compactMap(Grammar.parse)
precondition(taps.count == 4)
print("parsed taps", taps.count, "screenChanging", taps.filter(\.screenChanging).count)
print("tap pairs eligible for 80ms else-if",zip(taps, taps.dropFirst()).filter{ !$0.screenChanging && $0.verb == "tap" && $1.verb == "tap"}.count)
for interval in [67,100,200,400] {
  for pattern in ["at return", "next frame", "unchanged"] {
    var tracker = ScreenSettleTracker(before:sample,action:.tapOrGesture,startedAt:0)
    if pattern == "at return" {tracker.ingest(result,at:0)}
    for t in 1...2000 {
      if t % interval == 0 {tracker.ingest(pattern == "unchanged" ? sample:result,at:Double(t)/1000)}
      if t % 40 == 0 {tracker.tick(at:Double(t)/1000)}
      if tracker.isSettled {
        print(interval,pattern,"single_ms", t, "four_ms",t*taps.count,tracker.state)
        break
      }
    }
  }
}
SWIFT
swiftc ios/PhoneDiveApp/Commands.swift ios/PhoneDiveApp/Words.swift \
  ios/Runtime/Sources/PhoneProbeCore/ScreenStabilityEngine.swift \
  "$work/main.swift" -o "$work/replay" && "$work/replay"
```
