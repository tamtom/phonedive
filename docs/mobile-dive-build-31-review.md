# Mobile Dive build 31 vs PhoneDive

24 December 2026 · [Mobile Dive 761c0b7](https://github.com/PallavAg/mobile-dive/tree/761c0b750521b134b60283cdeb2059842e9780c5) · [PhoneDive 288b730](https://github.com/tamtom/phonedive/tree/288b7302cfbb725350dccd578cb3d928a25ec03d)

**Give new users a way to install the app, prove one tap works before login, and complete a visible task. For speed, fix what the phone does with each instruction before changing models.** Both PhoneDive clients turned a stationary hold into a tap in the offline replay. A faster model would still open the item when the person asked for its menu.

This updates the [build 24 review](mobile-dive-investigation.md). Mobile Dive is an iPhone app. The direct comparison is iOS Skydive against iOS Skydive. Android findings come from PhoneDive's own code and a Kotlin replay. The nine cases below exercise real decoders, with no device or network. Mobile Dive's device measurements are identified separately. No live head-to-head timing, user study, paid calls, release submission or changes to the apps were made.

## What I would ship first

| Order | Change | Why it matters | How to tell it worked |
|---|---|---|---|
| 1 · Before recruiting testers | Fix Cancel and Type Only behavior, clarify provider disclosure and remove misleading readiness states. Start a signed iPhone beta in parallel. | A first session should respect what the user chose. A source build excludes most of the intended audience. | Cancel leaves zero active capture or provider sessions. An unsupported mode is explained before sign-in. A tester installs without editing a file. |
| 2 · First session | Check control before login, verify a real tap, offer one guided Calculator task and teach Stop. | Separates phone setup problems from account problems. | Record how many people independently install, verify control, complete both turns and stop. |
| 3 · Both Skydive clients | Fix holds, scroll location and distance. Add the replay fixtures to both suites. | The same interaction mistakes occur on iOS and Android. | Correct menu opens, only the intended list moves and a slow drag stays precise. |
| 4 · iPhone performance | Measure scroll settling, startup and first useful frame. Test a shorter wait for consecutive scrolls. | There is an identifiable delay in the session code. The end-to-end gain is unknown. | Lower median and p95 task time at equal or better completion, with no increase in wrong taps. |
| 5 · Returning users | Start on the screen already open and recover there after interruptions. | “Explain this screen” should work without navigating back to it. | From a shortcut, the first actionable picture is the intended app. A cancelled picker changes nothing. |

### What has already caught up

The older review compared substantially different architectures. PhoneDive now has [WebRTC with a frame-driven sender, repeats and view changes](../ios/PhoneDiveApp/SkydiveClient.swift#L476-L580), [preloaded app names and paused PNG capture](../ios/PhoneDiveApp/SkydiveClient.swift#L176-L183), [bounded rejoins](../ios/PhoneDiveApp/SkydiveClient.swift#L311-L352), [a control monitor and inactivity handling](../ios/PhoneDiveApp/SkydiveClient.swift#L619-L703), [keyboard layouts](../ios/PhoneDiveApp/TypingLayout.swift#L3-L29), [spoken replies](../ios/PhoneDiveApp/SkydiveSpokenReply.swift), [a local tap test](../ios/PhoneDiveApp/PairingSheet.swift#L359-L441) and [an OpenRouter target probe](../ios/PhoneDiveApp/OpenRouterProbe.swift#L15-L110). Keep these. Prioritize the gaps below over another transport rewrite.

## Getting a nontechnical person to the first result

### 1. Installation is the largest barrier on iPhone

Mobile Dive links to an [Apple-hosted TestFlight invitation](https://testflight.apple.com/join/v1aUvTQM) and a [phone-oriented guide with pictures and three session states](https://github.com/PallavAg/mobile-dive/blob/761c0b750521b134b60283cdeb2059842e9780c5/Website/public/index.html#L24-L58). The invitation was reachable. It does not establish an open slot, the current binary, or that a never-paired iPhone will succeed. The project's [first-use caveats](https://github.com/PallavAg/mobile-dive/blob/761c0b750521b134b60283cdeb2059842e9780c5/README.md#L39-L47) acknowledge that Developer Mode can still require Xcode.

PhoneDive has a [downloadable Android release](https://github.com/tamtom/phonedive/releases/latest). Its [iPhone instructions](../README.md#L89-L102) ask for signing configuration and a Mac build. The [unsigned packaging script](../ios/Scripts/package-unsigned.py#L1-L19) takes an existing compiled app. It cannot serve as the one-tap consumer install.

Publish separate iPhone and Android entry points. Lead with a signed beta invitation when available, a compatibility check, what account works, possible costs, the expected permissions and how to stop. Keep the source build under a developer link. Reconcile the [older iOS instructions](../ios/README.md#L31-L39) with [the sheet's automatic progression](../ios/PhoneDiveApp/PairingSheet.swift#L88-L112). Validate the distribution-signed tunnel, widget, microphone and touch path on a clean phone with no prior Xcode pairing. Record any Mac dependency explicitly. A successful development build is insufficient evidence for this step.

### 2. Verify the phone before asking for an account

PhoneDive already shows [one step at a time](../ios/PhoneDiveApp/ContentView.swift#L124-L202). The default order is microphone, account, pairing. A stored device can satisfy the last step even when disconnected, and the [header can show Ready](../ios/PhoneDiveApp/ContentView.swift#L591-L607). [Start does recheck control](../ios/PhoneDiveApp/PhoneDiveAgent.swift#L221-L236) and blocks on failure, but the user then sees [“Ready (no phone control)”](../ios/PhoneDiveApp/Resources/en.lproj/Localizable.strings#L315). Mobile Dive resumes [an unfinished check after Settings, re-pairing or restart](https://github.com/PallavAg/mobile-dive/blob/761c0b750521b134b60283cdeb2059842e9780c5/iOS/App/LiveView.swift#L150-L178) and [distinguishes paired from verified](https://github.com/PallavAg/mobile-dive/blob/761c0b750521b134b60283cdeb2059842e9780c5/iOS/App/FlightGuide.swift#L18-L36).

Proposed iPhone flow, using one main button at a time

| What the person sees | Main action | What the app should do |
|---|---|---|
| “Let’s check your iPhone. Keep it unlocked and join trusted Wi-Fi.” | **Check my iPhone** | Check prerequisites locally. Explain the VPN and possible disruption to an existing VPN before requesting it. Avoid asking for an AI account or mic yet. |
| “Allow PhoneDive to tap and type. You can disconnect it later.” | **Pair this iPhone** | Keep code copying and missing Developer Mode help. Resume after Settings or restart. Explain the download and device approval if required. |
| “Paired. Let’s check that taps work.” | **Test one tap** | Connect, show a stationary target and send one local tap. Distinguish a missing connection, a missed tap and an unconfirmed hit. Make the test skippable after connection succeeds. |
| “How would you like to use PhoneDive?” | **Talk live** or **Type a request** | Offer one compatible sign-in path with eligibility, cost and data recipients. Keep other providers and keys behind **More options**. Ask for the mic only for a voice path. |
| “Try it in Calculator. You can stop at any time.” | **Try a practice task** | Ask permission before sharing. Show where Stop lives. Guide the person through two steps, then stop together. Offer shortcuts after success. |

**Separate saved state from live state.** Persist a successful check against the current pairing identity. Invalidate on replacement or a failed health check. Use “Paired”, “Checking controls”, “Ready” and “Couldn't connect · Fix connection”. Reserve “Ready” for a working connection. Recheck at Start without forcing the tap tutorial on repeat users.

**Strengthen the existing tap test.** [PhoneDive treats a hit while armed as success and discards the delivery result](../ios/PhoneDiveApp/PairingSheet.swift#L379-L440), although [the controller returns it](../ios/PhoneDiveApp/PhoneController.swift#L2350-L2364). A manual tap could appear to verify a failed command. Mobile Dive [checks acceptance and elapsed time](https://github.com/PallavAg/mobile-dive/blob/761c0b750521b134b60283cdeb2059842e9780c5/iOS/App/TapReceipt.swift#L24-L33) and [rechecks the target position](https://github.com/PallavAg/mobile-dive/blob/761c0b750521b134b60283cdeb2059842e9780c5/iOS/App/FlightModel.swift#L205-L230). Require all three and tie the response to the current attempt. Do not resend on an uncertain result. Improve on Mobile Dive by putting the test directly on the pre-login screen. Its [guide gates the test on completion](https://github.com/PallavAg/mobile-dive/blob/761c0b750521b134b60283cdeb2059842e9780c5/iOS/App/FlightGuide.swift#L137-L148) while [Settings provides another path](https://github.com/PallavAg/mobile-dive/blob/761c0b750521b134b60283cdeb2059842e9780c5/iOS/App/SettingsPage.swift#L77-L86).

### 3. Make the choice of assistant understandable

Both [iOS](../ios/PhoneDiveApp/ContentView.swift#L230-L285) and [Android](../android/app/src/main/java/app/phonedive/MainActivity.kt#L740-L772) put regular ChatGPT sign-in first and expose Skydive separately. Only one of those choices uses the Skydive live video path. The [iOS provider list](../ios/PhoneDiveApp/PhoneDivePrefs.swift#L5-L19) has eight entries while the [README](../README.md#L22-L42) describes seven. A tester following the most prominent button can unknowingly compare a turn-based planner with Mobile Dive's live call.

Use **ChatGPT for individual requests** and **Live screen and voice with Skydive**. Show the latter only with a clear access requirement, a sign-in explanation and a working alternative if declined. Remove “WebRTC” from the first-run choice. Avoid promises of zero latency or free use based on a free client. [Mobile Dive issue 7](https://github.com/PallavAg/mobile-dive/issues/7) shows a tester couldn't tell which account a 403 referred to. Name the service and offer **Use another option** without resetting pairing.

For OpenRouter, borrow [three tested presets and a last-call summary](https://github.com/PallavAg/mobile-dive/blob/761c0b750521b134b60283cdeb2059842e9780c5/iOS/App/YourAIPage.swift#L98-L143). Keep PhoneDive's [model probe and spend display](../ios/PhoneDiveApp/ContentView.swift#L1708-L1758). Add success rate, time to first action and estimated cost per completed task from PhoneDive's own tests. Show model names and advanced settings on demand. Keep the user's selected account and billing route unless they choose a change.

### 4. Give the first session a visible finish

PhoneDive's [iOS suggestions](../ios/PhoneDiveApp/ContentView.swift#L358-L389) and [Android suggestions](../android/app/src/main/java/app/phonedive/MainActivity.kt#L849-L886) include battery, Settings, WhatsApp and YouTube. Battery can succeed without controlling anything. Third-party apps may be missing or personal. Mobile Dive's [Calculator exercise](https://github.com/PallavAg/mobile-dive/blob/761c0b750521b134b60283cdeb2059842e9780c5/README.md#L14-L25) demonstrates a result and a follow-up.

Use **“Open Calculator and press 8 × 7 =”** → check the visible display reads **56** → **“Now add 4”** → check **60** → **Stop**. Ask for visible key presses so a local arithmetic shortcut alone cannot pass. Provide the same exercise in Arabic, **“افتح الآلة الحاسبة واضغط ٨ × ٧ ثم يساوي”** and **“الآن أضف ٤”**. Include a typed button for the same task. If Calculator is unavailable, use an in-app practice keypad. A spoken answer alone does not prove control.

Keep the [existing main controls](../ios/PhoneDiveApp/ContentView.swift#L64-L96). For the first visit, delay the model strip and shortcut tip until the exercise is done or skipped. Keep confirmation, answer and Stop immediately visible. Test large text, VoiceOver, RTL and small screen sizes. Mobile Dive [found clipped recovery controls this way](https://github.com/PallavAg/mobile-dive/blob/761c0b750521b134b60283cdeb2059842e9780c5/Docs/Checks.md#L88-L92).

## Where performance differs

### Identical gesture inputs, three real decoders

I compiled [Mobile Dive's Swift decoder](https://github.com/PallavAg/mobile-dive/blob/761c0b750521b134b60283cdeb2059842e9780c5/iOS/App/PilotAction.swift#L93-L186) and [stroke geometry](https://github.com/PallavAg/mobile-dive/blob/761c0b750521b134b60283cdeb2059842e9780c5/iOS/App/Channel.swift#L70-L114), [PhoneDive Swift](../ios/PhoneDiveApp/SkydiveProtocol.swift#L182-L257) and [PhoneDive Kotlin](../android/app/src/main/java/app/phonedive/SkydiveProtocol.kt#L212-L326). Each received the same nine cases on a virtual 720 × 1280 picture. Both PhoneDive implementations agreed on all nine. Six differed from Mobile Dive. The fixtures deliberately target build 31 changes. A representative failure rate would require real task sampling.

| Input | PhoneDive iOS and Android | Mobile Dive build 31 | Why it matters |
|---|---|---|---|
| Large downward scroll, no pointer | y 85% → 15% | Same | No reason to change ordinary page scrolling. |
| Same scroll after pointing at y 40% | y 85% → 15% | y 53% → 12% | The first touch can land on an open keyboard instead of the conversation. |
| Horizontal carousel at y 20% | y 50% | y 20% | A centered stroke can move a different row. |
| Vertical delta +120 at center | 896 px travel | 120 px travel | PhoneDive treats every magnitude above 12 as a large scroll. Mobile Dive treats values over 40 as pixels with limits. |
| Stationary left drag, release after 1.6 s | Tap | Hold 1.6 s | Can activate an item instead of showing its menu. |
| Direct hold with x/y, release after 1 s | Rejected for ordering | Hold 1 s | PhoneDive expects an earlier pointer or a different argument shape. |
| Fast swipe from 71.5% to 22.9% | 48.6% height | 72% height | A paginated feed may spring back. |
| Slow drag along the same path | 48.6% height | Same | Keep precise controls precise. |
| Click at x = 720 | Rejected | Rejected | Keep bounds checks. |

These are commanded finger paths **before** native adjustments, OS scrolling and animation. The 896 px value is 70% of 1280. It cannot predict list displacement. Mobile Dive's [own iPhone test pages](https://github.com/PallavAg/mobile-dive/blob/761c0b750521b134b60283cdeb2059842e9780c5/Docs/Checks.md#L170-L188) reported zero movement becoming 277–320 points with a keyboard open and seven successful feed swipes in seven tries. That comparison was between their implementations. No PhoneDive device was in it.

**Implementation order**

1. Map a stationary hold to a bounded long press throughout the decoder, validation, dispatch and prompt. Discard incomplete gestures on cancellation or view change, release the finger on interruption and never convert an uncertain hold to a tap. PhoneDive already has [a long-press path in the regular controller](../ios/PhoneDiveApp/PhoneController.swift#L1645-L1662). The missing case is specific to the Skydive translation layer.
2. Prefer a recent explicit pointer on the same screen for scrolling. Reset it on app, orientation or viewport changes. Otherwise fall back to the center. Keep the finger clear of the keyboard and system edges. Distinguish wheel steps from pixel distances. Verify direction and small and large deltas on both operating systems.
3. Test feed-specific swipe extension separately. Mobile Dive [extends fast, mostly vertical strokes](https://github.com/PallavAg/mobile-dive/blob/761c0b750521b134b60283cdeb2059842e9780c5/iOS/App/PilotAction.swift#L93-L102) using a heuristic. A map, slider or selection could be harmed by a longer drag. Gate on explicit page intent or a confirmed paginated surface. Use platform-specific distances. Add tests for short, diagonal, slow and bottom-edge drags.
4. Change the [iOS prompt](../ios/PhoneDiveApp/SkydiveProtocol.swift#L898-L907) and [Android prompt](../android/app/src/main/java/app/phonedive/SkydiveProtocol.kt#L711-L720) together with execution. Tell the model to point at the intended panel first. Verify the entire message sequence, including a hold split between incoming batches, a stale release and cancellation.

### Scroll delay is the clearest timing experiment

| Skydive path after a successful drag | What the code waits for |
|---|---|
| [Mobile Dive iPhone](https://github.com/PallavAg/mobile-dive/blob/761c0b750521b134b60283cdeb2059842e9780c5/iOS/App/PhoneSession.swift#L353-L372) | Sleep 20 ms, request a frame, poll for a send for up to 80 ms. The [active render call](https://github.com/PallavAg/mobile-dive/blob/761c0b750521b134b60283cdeb2059842e9780c5/iOS/App/PhoneSession.swift#L313-L326) leaves the optional motion check unused. |
| [PhoneDive iPhone](../ios/PhoneDiveApp/SkydiveClient.swift#L733-L762) | Sleep 20 ms, then wait at least 140 ms in the normal active path and up to about 1.4 s for a send and a stable result. The [renderer](../ios/PhoneDiveApp/SkydiveCapture.swift#L132-L176) samples image differences. The [gesture itself](../ios/PhoneDiveApp/PhoneController.swift#L2398-L2408) also requests a 64 ms end hold. |
| [PhoneDive Android](../android/app/src/main/java/app/phonedive/SkydiveClient.kt#L651-L658) | Wait 60 ms, then up to about 450 ms for a send. The [screenshot fallback](../android/app/src/main/java/app/phonedive/SkydiveClient.kt#L571-L605) has a 340 ms minimum capture gap. [Hardware capture](../android/app/src/main/java/app/phonedive/SkydiveClient.kt#L532-L557) uses a different producer with a [30 fps request](../android/app/src/main/java/app/phonedive/JoyrideCore.kt#L339). Actual delivery requires measurement. |

These are scheduling rules, approximate and subject to cancellation and scheduling overhead. They do not measure remote receipt, inference, or wall-clock task speed. In particular, **a newer send timestamp can describe an older picture**. [PhoneDive's pump](../ios/PhoneDiveApp/SkydiveClient.swift#L535-L579) permits an old capture after 250 ms and passes render time to the motion detector. Two renders of one still image cannot independently establish that motion ended. Mobile Dive's shorter wait can also finish with no newly captured picture.

**Experiment** — let another scroll in the same direction proceed once a post-lift frame has been sent on the same view, with conservative fallback on timeout. Keep the stronger barrier before any tap, typing or changed app. Compare capture IDs and monotonic capture times, track the final target patch and reject stale input. When a completely static page generates no new sample, allow a verified no-change outcome or ask for another observation. Never treat a timeout alone as permission to tap. Test keyboard, animated list, fixed footer, carousel, end of list, inertial feed and a user interrupting mid-scroll. Measure wrong targets and total time together.

### Starting and resuming on the right screen

PhoneDive has a [Control Center button](../ios/PhoneDiveActivity/PhoneDiveActivityWidget.swift#L252-L269), but [its intent opens PhoneDive](../ios/PhoneDiveShared/PhoneDiveActivityIntents.swift#L25-L38) and [Siri/Shortcuts request foreground execution](../ios/PhoneDiveApp/AppIntents.swift#L34-L55). Its [capture picker rejects background presentation](../ios/PhoneDiveApp/SkydiveCapture.swift#L372-L390). A shortcut flag alone cannot solve this.

Mobile Dive [uses a distinct control-start path](https://github.com/PallavAg/mobile-dive/blob/761c0b750521b134b60283cdeb2059842e9780c5/iOS/App/FlightLive.swift#L555-L582) that prepares a muted local offer during the picker, starts the route after approval and [begins gathering network candidates after route readiness](https://github.com/PallavAg/mobile-dive/blob/761c0b750521b134b60283cdeb2059842e9780c5/iOS/App/FlightLive.swift#L1148-L1173). It [waits on a channel event](https://github.com/PallavAg/mobile-dive/blob/761c0b750521b134b60283cdeb2059842e9780c5/iOS/App/PhoneSession.swift#L53-L70) and [requires a continuous 280 ms of the same valid foreground app](https://github.com/PallavAg/mobile-dive/blob/761c0b750521b134b60283cdeb2059842e9780c5/iOS/App/StartGate.swift#L3-L29). Its [in-app start still goes Home](https://github.com/PallavAg/mobile-dive/blob/761c0b750521b134b60283cdeb2059842e9780c5/iOS/App/FlightLive.swift#L627-L639). Build 31 did not remove Home everywhere. The [author's device notes](https://github.com/PallavAg/mobile-dive/blob/761c0b750521b134b60283cdeb2059842e9780c5/Docs/Checks.md#L160-L172) distinguish the tested entry points.

Apply this in three changes, measuring each independently.

- **First, prevent wrong-screen starts.** PhoneDive's [active-app wait](../ios/PhoneDiveApp/SkydiveClient.swift#L355-L363) and [Home transition](../ios/PhoneDiveApp/SkydiveClient.swift#L594-L614) can return without verified success. The latter discards the Home command result, accepts an unknown process ID and expires silently. The [caller continues](../ios/PhoneDiveApp/SkydiveClient.swift#L488-L514). Mobile Dive [fails the transition explicitly](https://github.com/PallavAg/mobile-dive/blob/761c0b750521b134b60283cdeb2059842e9780c5/iOS/App/FlightLive.swift#L723-L751). Require a valid destination and a corresponding frame before arming input. If verification fails, show **Return to PhoneDive to retry**. Retain a usable fallback for devices without a reliable foreground signal.
- **Then preserve context.** PhoneDive [skips the physical Home command on rejoin](../ios/PhoneDiveApp/SkydiveClient.swift#L488-L496), but the [instructions still say to start at Home](../ios/PhoneDiveApp/SkydiveProtocol.swift#L881-L907). Android [already leaves other foreground apps alone](../android/app/src/main/java/app/phonedive/SkydiveClient.kt#L452-L459) yet gives the same instruction. Make the prompt reflect the current app, recheck it after any reply or rejoin, invalidate old commands and never replay an uncertain gesture. Follow [Mobile Dive's current instruction](https://github.com/PallavAg/mobile-dive/blob/761c0b750521b134b60283cdeb2059842e9780c5/iOS/App/PhoneSession.swift#L19-L28).
- **Finally add in-place iPhone starts.** Prototype the consent-first control path independently of in-app setup. Prepare only local resources while waiting. Start media, route changes and remote exchange only after approval. Cancel must tear down pending work. Keep the current VPN unless the user has agreed to replace it. [Mobile Dive defaults to replacement](https://github.com/PallavAg/mobile-dive/blob/761c0b750521b134b60283cdeb2059842e9780c5/Docs/ControlCenter.md#L12-L24), a choice worth making explicit. Preserve foreground setup for repairs. Benchmark the existing [serial connection and 25 ms channel poll](../ios/PhoneDiveApp/SkydiveClient.swift#L448-L474) against overlapped preparation. Poll removal alone cannot explain a multi-second wait.

### Model speed, cost and resource use

Mobile Dive's [OpenRouter experiment](https://github.com/PallavAg/mobile-dive/blob/761c0b750521b134b60283cdeb2059842e9780c5/Docs/Checks.md#L134-L148) is useful for its method. On seven simulator tasks repeated twice, one model took 0.5 s per choice, 15 steps per request and succeeded 10/14 times. Another took 1.3 s per choice, 8.8 steps and succeeded 14/14 times. The small sample, settings and deadline limit generalization. Choose on completion time, accuracy and cost per success. Do not rank models by first token alone.

- Both already [race a second request after 2.2 s](https://github.com/PallavAg/mobile-dive/blob/761c0b750521b134b60283cdeb2059842e9780c5/iOS/App/RouterCall.swift#L580-L598) on relevant paths. [PhoneDive's helper](../ios/PhoneDiveApp/Planners.swift#L38-L70) returns the first headers or thrown error, before checking for usable output. Count duplicate attempts, first valid action, failures and provider-reported costs. Cancellation may still leave work unaccounted for. Test whether the extra traffic pays for itself before widening it.
- Mobile Dive [warms the OpenRouter connection and breaks out request timings](https://github.com/PallavAg/mobile-dive/blob/761c0b750521b134b60283cdeb2059842e9780c5/iOS/App/RouterCall.swift#L613-L631). PhoneDive [warms its model probe](../ios/PhoneDiveApp/OpenRouterProbe.swift#L25-L36) and already [opens apps from partial speech](../ios/PhoneDiveApp/PhoneDiveAgent.swift#L138-L152). Test warming the actual planner session after the user selects a provider. Track false opens on corrections such as “Open Maps… actually, Notes”. Keep speculative work local and reversible.
- PhoneDive [already pauses duplicate PNG capture](../ios/PhoneDiveApp/SkydiveClient.swift#L176-L183). Its [capture conversion](../ios/PhoneDiveApp/SkydiveCapture.swift#L316-L335) and [pixel buffer drawing](../ios/PhoneDiveApp/SkydiveCapture.swift#L89-L130) resemble [Mobile Dive's capture](https://github.com/PallavAg/mobile-dive/blob/761c0b750521b134b60283cdeb2059842e9780c5/iOS/App/Capture.swift#L258-L279) and [renderer](https://github.com/PallavAg/mobile-dive/blob/761c0b750521b134b60283cdeb2059842e9780c5/iOS/App/SkydiveRenderer.swift#L28-L63). Profile CPU, frame age, thermal state, dropped frames and energy over a matched ten-minute workload before tuning resolution or replacing the pipeline. Preserve text readability and coordinate mapping.

## Trust and recovery

**Android cancellation deserves the first fix.** In the activity's [projection result handler](../android/app/src/main/java/app/phonedive/MainActivity.kt#L493-L518), cancelling produces a null grant and still calls [startSession](../android/app/src/main/java/app/phonedive/AgentService.kt#L274-L325). In a signed-in Skydive session without a hardware capturer, the [client falls back to its frame pump](../android/app/src/main/java/app/phonedive/SkydiveClient.kt#L467-L479), which can use [accessibility screenshots](../android/app/src/main/java/app/phonedive/Screen.kt#L388-L422). This is a source-level path. Actual sharing depends on permissions, connection and capture success. Treat cancellation as stopping this start. Offer **Use occasional screenshots instead** only as a separate, informed choice. Test cancellation, missing grant, service startup failure and revocation during a call. Assert no outbound frames or microphone start after cancellation. Keep the [existing Android one-step guide, typing alternative and restricted-settings help](../android/app/src/main/java/app/phonedive/MainActivity.kt#L659-L786). Request optional notifications separately from audio. After Accessibility returns, offer a local target to prove control before requiring credentials.

**Type Only on iPhone needs a consistent promise.** [Setup skips the mic](../ios/PhoneDiveApp/ContentView.swift#L141-L147), but Skydive [requests recording permission](../ios/PhoneDiveApp/SkydiveCapture.swift#L372-L394) and [requires an audio sample to start](../ios/PhoneDiveApp/SkydiveCapture.swift#L489-L498). [The client mutes outbound voice in Type Only](../ios/PhoneDiveApp/SkydiveClient.swift#L503-L513). That is different from operating without microphone access. Support a genuinely screen-only path if possible, including the watchdog and reconnection logic. Until verified, explain the requirement before selection and offer a compatible typed provider. Test a fresh install with recording denied.

**Explain what leaves the device.** [English](../ios/PhoneDiveApp/Resources/en.lproj/Localizable.strings#L271-L289) and [Arabic](../ios/PhoneDiveApp/Resources/ar.lproj/Localizable.strings#L271-L289) pairing copy broadly promises that all data stays on the phone. Scope this to the local pairing record. Before a live session, name who receives screen, notification content and voice, and how to stop. Show any [configured backup provider](../ios/PhoneDiveApp/PhoneDiveAgent.swift#L1336-L1373) and let the person choose whether it may receive a turn. Mobile Dive's [disclosure changes with the current step and selected provider](https://github.com/PallavAg/mobile-dive/blob/761c0b750521b134b60283cdeb2059842e9780c5/iOS/App/LiveView.swift#L443-L456). Avoid copying its provider names into unrelated modes.

**Make confirmation promises exact.** The [README](../README.md#L23-L28) promises explicit approval for sensitive actions. [Regular iOS flows](../ios/PhoneDiveApp/PhoneDiveAgent.swift#L1447-L1513) and [Android flows](../android/app/src/main/java/app/phonedive/Agent.kt#L1244-L1299) can auto-proceed on timeout. [iOS Skydive uses manual approval for questions it receives](../ios/PhoneDiveApp/PhoneDiveAgent.swift#L436-L443), as does [Android Skydive](../android/app/src/main/java/app/phonedive/SkydiveClient.kt#L702-L725). Whether the model asks is a separate issue. [Mobile Dive relies on broad permission in its instructions](https://github.com/PallavAg/mobile-dive/blob/761c0b750521b134b60283cdeb2059842e9780c5/iOS/App/PhoneSession.swift#L19-L25). For a beginner preset, require affirmative approval for payments, sending, publishing and destructive actions. Bind it to the exact action and target and invalidate on changes. Verify with synthetic targets, including silence and lost connections. Do not count shorter decision time from skipped approvals as a performance win.

**Make help work away from the pairing sheet.** PhoneDive has [coded faults](../ios/PhoneDiveApp/DiagnosticsReport.swift#L27-L131) and [copyable recovery details](../ios/PhoneDiveApp/PairingSheet.swift#L309-L352). Session failures often reach a [text error banner](../ios/PhoneDiveApp/PhoneDiveAgent.swift#L427-L432). Mobile Dive connects [account, service and connection faults](https://github.com/PallavAg/mobile-dive/blob/761c0b750521b134b60283cdeb2059842e9780c5/iOS/App/FlightFault.swift#L203-L258) to [a guide by code](https://github.com/PallavAg/mobile-dive/blob/761c0b750521b134b60283cdeb2059842e9780c5/Docs/Troubleshooting.md#L43-L84) and [tests the mapping](https://github.com/PallavAg/mobile-dive/blob/761c0b750521b134b60283cdeb2059842e9780c5/Tests/Flight/Faults.swift#L80-L116). Apply that to Start, account access, screen sharing, disconnection and Android permissions. Include a one-tap fix, a short explanation and a previewable report. PhoneDive [appends trace and timeline strings](../ios/PhoneDiveApp/DiagnosticsReport.swift#L164-L188) including [some free-form error descriptions](../ios/PhoneDiveApp/PhoneController.swift#L631-L649). Restrict shared reports to known fields and test with fake secrets. No actual leak was demonstrated.

**Reduce setup retries people have to manage.** Reuse the [existing pairing automation](../ios/PhoneDiveApp/PairingSheet.swift#L100-L112) and [preparation workflow](../ios/PhoneDiveApp/PhoneController.swift#L701-L758). Check trusted Wi-Fi before the initial pairing attempt, explain why a notification would help before [asking for one](../ios/PhoneDiveApp/PhoneController.swift#L545-L560), and disclose any required file download and device approval up front. Borrow [Mobile Dive's selective retry flow](https://github.com/PallavAg/mobile-dive/blob/761c0b750521b134b60283cdeb2059842e9780c5/iOS/App/FlightLive.swift#L317-L335) for transient checks with a visible Cancel button. Never silently retry a denied permission, an unconfirmed touch or an account refusal. [Issue 18](https://github.com/PallavAg/mobile-dive/issues/18) illustrates why third-party VPN instructions need version-specific verification.

## How to decide whether the changes worked

Mobile Dive's most reusable engineering asset is [its local speed test](https://github.com/PallavAg/mobile-dive/blob/761c0b750521b134b60283cdeb2059842e9780c5/iOS/App/SpeedCheck.swift#L93-L263). It checks where taps actually land, scroll drift after release, exact typed text, a busy page and frame preparation. The [frequently cited 32–86 ms figure](https://github.com/PallavAg/mobile-dive/blob/761c0b750521b134b60283cdeb2059842e9780c5/Docs/Checks.md#L48-L68) came from build 19 and a second WebRTC peer on one phone. It says nothing about the time a live provider took to think or PhoneDive's relative speed.

### Proposed tests and release criteria

1. **First use.** Watch five new users per platform without coaching, including Arabic and English speakers. Start at the public download page. Count installs, prerequisite failures, unnecessary permissions, successful local taps, first correct result, follow-up and independent Stop. Record time including sign-in and reboots, and separate active time from downloads. Report the exact count at each stage and why each person stopped. Treat this as a usability pilot.
2. **Local control.** Build a debug-only target with a counter, keyboard-covered list, horizontal carousel, paged feed and mixed English/Arabic field. Record issue → accepted → actual target hit → first changed capture → settled target. Count missed touches, extra pages, text mismatches, stale actions and drift 800 ms after release. Keep replay tests in both native suites and add a test that a user tap cannot rescue a failed self-test.
3. **End to end.** Use the same physical iPhone, OS, provider and account tier, task, language, network and entry point. Alternate builds, separate cold and warm starts and use at least 30 paired trials per priority task for an initial estimate. Show raw counts and uncertainty, especially for p95. Keep Android hardware capture and screenshot fallback separate. Never pool normal ChatGPT, Skydive, Gemini Live and OpenRouter runs.
4. **Time the boundaries.** Start → picker, approval → first screen and first audio, route ready, channel open, first usable foreground frame, end of speech → first correct action, action → first new frame, end of speech → verified task completion. Report median, p95, failures by timeout, steps, retries, wrong taps and reported cost per success including failed trials. Keep only timestamps, counters, route class and result codes by default.
5. **Recovery and consent.** Repeat with a lost connection mid-task, a changed foreground app, an unanswered confirmation, a moving list, mic denied, a cancelled picker and a replaced pairing. Require no stale or duplicated actions, no unapproved capture and no action after Stop beyond an already dispatched gesture. If a new path wins on time but loses correctness, keep it experimental.

### What PhoneDive should keep

- Android support, [brand-specific accessibility guidance](../README.md#L72-L87) and [multiple ways to start](../README.md#L48-L55). Mobile Dive offers no Android baseline.
- [Bilingual shortcuts and learned routines](../ios/PhoneDiveApp/PhoneDiveAgent.swift#L749-L778), [target-change checks](../ios/PhoneDiveApp/PhoneDiveAgent.swift#L916-L954) and [provider recovery before output](../ios/PhoneDiveApp/Failover.swift#L35-L77). Keep them available behind a simple first choice.
- A genuinely useful typed path, English and Arabic UX, and direct app launching. Validate these with real tasks before spending time on visual effects or more model choices.

## Reproduce the offline findings

PhoneDive's Swift package passed in a temporary copy with **6 XCTest cases and 91 Swift Testing cases** (55 + 7 + 29). The [package definition](../ios/Package.swift#L14-L51) excludes the app UI, capture and live session orchestration, so these tests do not validate a phone session. The Android check here compiled the Kotlin protocol and language catalog only. The matching source fixtures are [Mobile Dive policy tests](https://github.com/PallavAg/mobile-dive/blob/761c0b750521b134b60283cdeb2059842e9780c5/Tests/Flight/Policy.swift#L53-L91), [PhoneDive iOS tests](../ios/Tests/PhoneDiveLogicTests/SkydiveProtocolTests.swift#L8-L53) and [PhoneDive Android tests](../android/app/src/test/java/app/phonedive/SkydiveProtocolTest.kt).

<details>
<summary>Run the nine input sequences against both checkouts</summary>

Run with Bash on macOS from the PhoneDive root at the revisions above. Export `M` as the absolute path of the Mobile Dive checkout. Requires Swift, Python 3, Java, Kotlin supporting language version 2.2 and the Android project's cached org.json 20240303 jar. The Swift extraction omits the unrelated prompt builder. The harness writes only to a new temporary folder. Compare the final decoded action or rejection on each line, ignoring type names and floating-point rounding.

```bash
set -eu
: "${M:?Set M to the absolute path of the Mobile Dive checkout}"
P=$PWD
T=$(mktemp -d)
cd "$T"
cat > cases.json <<'JSON'
[
 ["page",0,[["scroll",0,-20]]],
 ["chat",0,[["move",360,512],["scroll",0,-20]]],
 ["row",0,[["move",360,256],["scroll",-20,0]]],
 ["pixels",0,[["move",360,640],["scroll",0,120]]],
 ["hold",1.6,[["move",360,320],["drag"],["release"]]],
 ["direct",1,[["hold",360,320],["release"]]],
 ["fast",0.05,[["move",360,915.2],["drag"],["move",360,293.12],["release"]]],
 ["slow",0.5,[["move",360,915.2],["drag"],["move",360,293.12],["release"]]],
 ["outside",0,[["click",720,300]]]
]
JSON
python3 - <<'PY'
import json
with open("inputs.json","w") as out:
    for name,dt,steps in json.load(open("cases.json")):
        messages=[]
        for kind,*args in steps:
            keys=["dx","dy"] if kind=="scroll" else ["x","y"]
            body={"type":"computer."+kind,**dict(zip(keys,args))}
            if kind=="drag": body["button"]="left"
            messages.append(body)
        print(json.dumps([name,dt,messages]),file=out)
PY
cat > main.swift <<'SWIFT'
import Foundation
while let line = readLine() {
    let row = try JSONSerialization.jsonObject(with:Data(line.utf8)) as! [Any]
    let steps = row[2] as! [[String:Any]]
    #if MOBILE
    var cursor = PilotCursor(width:720,height:1280)
    #else
    var cursor = SkydiveCursor(width:720,height:1280)
    #endif
    do {
        for (i, step) in steps.enumerated() {
            let t = 1.0 + (i == steps.count-1 ? row[1] as! Double : 0)
            let cmd = try cursor.decode(step,now:t)
            if i == steps.count-1 { print(row[0],cmd) }
        }
    } catch { print(row[0],"rejected",error) }
}
SWIFT
swiftc -D MOBILE "$M"/iOS/App/{LaunchName,Channel,PilotAction}.swift main.swift -o mobile
sed '/^public struct SkydiveInstructions:/,$d' "$P/ios/PhoneDiveApp/SkydiveProtocol.swift" > cursor.swift
swiftc cursor.swift main.swift -o phone
./mobile < inputs.json
./phone < inputs.json
cat > Cases.kt <<'KT'
package app.phonedive
import org.json.JSONArray
fun main() {
    generateSequence(::readLine).forEach {
        val row = JSONArray(it)
        val steps = row.getJSONArray(2)
        val cursor = SkydiveCursor(720,1280)
        try {
            for (i in 0 until steps.length()) {
                val t = 1.0 + if (i==steps.length()-1) row.getDouble(1) else 0.0
                val action = cursor.decode(steps.getJSONObject(i),t)
                if (i==steps.length()-1) println(row.getString(0)+" "+action)
            }
        } catch(e:SkydiveCursorException){ println(row.getString(0)+" rejected "+e.kind) }
    }
}
KT
J=$(find "$HOME/.gradle/caches/modules-2/files-2.1/org.json/json/20240303" -name '*.jar' | head -1)
kotlinc -language-version 2.2 -cp "$J" "$P"/android/app/src/main/java/app/phonedive/{SkydiveProtocol,Languages}.kt Cases.kt -include-runtime -d cases.jar
java -cp "cases.jar:$J" app.phonedive.CasesKt < inputs.json
echo "Replay files are in $T"
```

</details>
