@preconcurrency import ActivityKit
import Foundation
import Observation
import OSLog
import PhoneProbeCore
import UIKit

/// Master PhoneDive iOS coordinator uniting all 5 AI providers, voice I/O, on-device vision/HID,
/// Dynamic Island Live Activity, LocalTools, Teleportation, Skill Macros, and Safety Guard.
@MainActor
@Observable
final class PhoneDiveAgent {
    nonisolated static let osLog = Logger(subsystem: Bundle.main.bundleIdentifier ?? "app.phonedive", category: "agent")
    var prefs: PhoneDivePrefs
    let controller = PhoneController()
    let memory = MemoryStore()
    let chatGptAuth: ChatGptAuth
    let transcriber: SpeechTranscriber
    let speaker: SpeechSpeaker

    private(set) var sessionActive = false
    private(set) var phase: PhoneDiveAttributes.ContentState.Phase = .idle
    private(set) var statusText = L10n.t("status.ready")
    private(set) var liveTranscript = ""
    private(set) var answerText: String?
    private(set) var errorBanner: String?
    private(set) var micLevel: Float = 0
    private(set) var pendingConfirmQuestion: String?
    private(set) var logs: [String] = []
    private(set) var lastTaskText = ""
    /// Increments when the island "Type" button asks the app to focus the command field.
    private(set) var focusCommandToken = 0
    @ObservationIgnored private var islandUserText: String?
    @ObservationIgnored private var islandStep: String?
    @ObservationIgnored private var islandStepCount = 0
    @ObservationIgnored private var phaseSince = Date()
    @ObservationIgnored private var islandUpdatePending = false

    @ObservationIgnored private var liveClient: (any LiveSessionClient)?
    @ObservationIgnored private var runTask: Task<Void, Never>?
    @ObservationIgnored private var confirmCont: CheckedContinuation<Bool, Never>?
    @ObservationIgnored private var confirmToken = 0
    @ObservationIgnored private let liveActivityBox = LiveActivityBox()
    @ObservationIgnored private var earlyOpenedBundle: String?
    @ObservationIgnored private var followUpTask: Task<Void, Never>?
    @ObservationIgnored private var debugBridge: AnyObject?
    /// The text of a task that the user paused with "wait". "Resume" runs it again.
    private(set) var pausedTask: String?
    /// The newest task of this app run. "What are you doing" reads its action log.
    @ObservationIgnored private var currentAgentTask: AgentTask?
    @ObservationIgnored private var quickTask: Task<Void, Never>?

    init() {
        let p = PhoneDivePrefs()
        self.prefs = p
        self.chatGptAuth = ChatGptAuth(prefs: p)
        self.transcriber = SpeechTranscriber(prefs: p)
        self.speaker = SpeechSpeaker(prefs: p)
        wireCallbacks()
    }

    private func wireCallbacks() {
        PhoneDiveActivityActions.handler = { [weak self] action in
            self?.appendLog("island: \(action)")
            self?.handleDeepLink(URL(string: "phonedive://\(action)")!)
        }
        transcriber.onPartial = { [weak self] text in
            guard let self else { return }
            self.liveTranscript = text
            self.islandUserText = text
            self.updateLiveActivity()
            // Early-open: "Open YouTube and ..." opens YouTube while the user is still speaking!
            if self.earlyOpenedBundle == nil, let bundle = Teleport.matchEarlyOpen(text, installedApps: self.controller.launcher.installedApps()), self.controller.launcher.isAvailable {
                self.earlyOpenedBundle = bundle
                self.appendLog("early-open: \(bundle)")
                Task { _ = await self.controller.launcher.launch(bundleID: bundle) }
            }
        }
        transcriber.onFinal = { [weak self] text in
            guard let self else { return }
            self.earlyOpenedBundle = nil
            self.liveTranscript = text
            self.handle(text)
        }
        transcriber.onRms = { [weak self] rms in self?.micLevel = rms }
        transcriber.onAutoSleep = { [weak self] in
            guard let self, self.sessionActive, !self.prefs.provider.isLive else { return }
            if self.runTask == nil && self.pendingConfirmQuestion == nil {
                self.setPhase(.idle, status: self.loc("status.ready"))
            }
        }
        transcriber.onError = { [weak self] msg in
            guard let self else { return }
            self.errorBanner = msg
            self.appendLog("stt error: \(msg)")
        }
        speaker.onFinished = { [weak self] in
            guard let self, self.sessionActive, !self.prefs.provider.isLive else { return }
            self.transcriber.setPaused(false)
            if self.runTask == nil && self.pendingConfirmQuestion == nil {
                self.scheduleFollowUpIfNeeded()
            }
        }
    }

    func boot() async {
        DiagnosticsLog.shared.start()
        #if DEBUG
        if debugBridge == nil { debugBridge = DebugBridge(agent: self) }
        #endif
        controller.installOpenPromptHandler()
        // Clear any orphaned Live Activities left over from an earlier termination.
        let box = liveActivityBox
        await box.clearAll()
        await controller.prepare(useEmbeddedTunnel: prefs.useEmbeddedTunnel, peerIP: prefs.vpnPeerIP)
        // Consume any action queued before boot (e.g. cold launch from Control Center widget).
        if let pending = PhoneDiveActivityActions.consumePending() {
            appendLog("intent-pending: \(pending)")
            handleDeepLink(URL(string: "phonedive://\(pending)")!)
            return
        }
        // Pre-warm paired iPhone control immediately on launch so tapping Start Diving is instant!
        // With no VPN profile, a connection attempt shows the system question. Wait for the user to start.
        if !controller.devices.isEmpty && !controller.hasSession && prefs.useEmbeddedTunnel
            && !controller.tunnelProfileMissing {
            if prefs.autoStartOnOpen {
                await startSession(listenNow: prefs.micMode != .type)
            } else {
                Task { @MainActor [weak self] in
                    guard let self, !self.controller.hasSession, !self.sessionActive else { return }
                    let ok = await self.controller.connect()
                    self.appendLog("auto-connect: \(ok ? "live (\(self.controller.lastTransportMode))" : (self.controller.lastError ?? "deferred"))")
                }
            }
        }
    }

    // MARK: - Session Lifecycle

    /// True while "Start Diving" connects. The button shows a spinner and ignores more taps.
    private(set) var starting = false

    func startSession(listenNow: Bool = true) async {
        guard !starting, !sessionActive else { return }
        starting = true
        defer { starting = false }
        errorBanner = nil
        if !controller.hasSession {
            setPhase(.thinking, status: loc("status.connecting_iphone"))
            let connected = await controller.connect()
            if !connected {
                appendLog("control not connected yet: \(controller.lastError ?? "unpaired")")
            }
        }
        sessionActive = true
        // PhoneDive opens other apps, so it is often in the background during a task.
        // Without this, iOS suspends it after about 30 s and the task stops on "Acting…".
        BackgroundKeepAlive.shared.acquire("session")
        setPhase(.idle, status: controller.hasSession ? loc("status.ready") : loc("status.ready_no_control"))
        startLiveActivity()

        if prefs.provider.isLive {
            setupLiveClient()
            liveClient?.start()
            if listenNow && prefs.micMode != .type {
                liveClient?.setMicActive(true)
            }
        } else {
            if prefs.micMode == .live || (listenNow && prefs.micMode != .type) {
                startListeningTurn(followUp: false)
            } else {
                setPhase(.idle, status: loc("status.ready"))
            }
        }
        appendLog("session started (\(prefs.provider.displayName))")
    }

    func stopSession() async {
        sessionActive = false
        BackgroundKeepAlive.shared.release("session")
        runTask?.cancel(); runTask = nil
        quickTask?.cancel(); quickTask = nil
        pausedTask = nil
        followUpTask?.cancel(); followUpTask = nil
        transcriber.stop()
        speaker.stop()
        liveClient?.close(); liveClient = nil
        resolveConfirm(false)
        setPhase(.idle, status: loc("status.stopped"))
        endLiveActivity()
        if !prefs.keepTunnelWhenStopped {
            await controller.stopTunnel()
        }
        appendLog("session stopped (tunnel=\(controller.tunnelText))")
    }

    /// Restarts the active listening / Live client cleanly when provider or mic mode changes mid-session.
    func applySettingsIfActive() {
        guard sessionActive else { return }
        followUpTask?.cancel(); followUpTask = nil
        transcriber.stop()
        speaker.stop()
        liveClient?.close(); liveClient = nil
        if prefs.provider.isLive {
            setupLiveClient()
            liveClient?.start()
            if prefs.micMode == .live {
                liveClient?.setMicActive(true)
            } else {
                setPhase(.idle, status: loc("status.ready"))
            }
        } else if prefs.micMode == .live {
            startListeningTurn(followUp: false)
        } else {
            setPhase(.idle, status: loc("status.ready"))
        }
        appendLog("settings applied (\(prefs.provider.displayName), \(prefs.micMode.title))")
    }

    func toggleMic() {
        if !sessionActive {
            Task { await startSession(listenNow: true) }
            return
        }
        // A new utterance starts: the island must not show the old words while it listens.
        let turningOn = prefs.provider.isLive ? !(liveClient?.micStreaming ?? false) : !transcriber.listening
        if turningOn { islandUserText = nil }
        if prefs.provider.isLive {
            if let lc = liveClient {
                lc.setMicActive(!lc.micStreaming)
            } else {
                setupLiveClient()
                liveClient?.setMicActive(true)
            }
        } else {
            if transcriber.listening {
                transcriber.stop()
                setPhase(.idle, status: loc("status.ready"))
            } else {
                startListeningTurn(followUp: false)
            }
        }
    }

    private func startListeningTurn(followUp: Bool = false) {
        followUpTask?.cancel()
        speaker.stop()
        earlyOpenedBundle = nil
        let continuous = prefs.micMode == .live
        let windowSec: Int? = continuous ? nil : (followUp ? max(4, prefs.followUpSeconds) : max(10, prefs.followUpSeconds))
        setPhase(.listening, status: followUp ? loc("status.listening_followup") : loc("status.listening"))
        transcriber.start(continuous: continuous, followUpSeconds: windowSec)
    }

    private func setupLiveClient() {
        liveClient?.close()
        let lc: any LiveSessionClient = prefs.provider == .openaiRealtime
            ? OpenAIRealtimeClient(prefs: prefs, controller: controller)
            : GeminiLiveClient(prefs: prefs, controller: controller)
        lc.onPhase = { [weak self] p, s in self?.setPhase(p, status: s) }
        lc.onUserTranscript = { [weak self] t in
            self?.liveTranscript = t
            self?.islandUserText = t
            self?.updateLiveActivity()
        }
        lc.onNewUserTurn = { [weak self] in self?.beginIslandTask(userText: nil) }
        lc.onStep = { [weak self] raw in self?.noteStep(raw) }
        lc.onAgentTranscript = { [weak self] t in
            guard let self else { return }
            self.answerText = t
            ReplyInboxStore.shared.record(text: t, prompt: self.liveTranscript)
            self.setPhase(.answering, status: self.loc("status.reply"), detail: t)
        }
        lc.onRms = { [weak self] r in self?.micLevel = r }
        lc.onMicSleep = { [weak self] in self?.setPhase(.idle, status: self?.loc("status.sleeping") ?? "") }
        lc.onError = { [weak self] e in
            self?.errorBanner = e
            self?.appendLog("live error: \(e)")
            self?.setPhase(.error, status: self?.loc("status.error") ?? "", detail: e)
        }
        lc.onLog = { [weak self] l in self?.appendLog(l) }
        lc.onConfirmRequest = { [weak self] q in
            guard let self else { return false }
            return await self.askUserConfirm(question: q)
        }
        lc.onConfirmSpoken = { [weak self] yes in
            self?.resolveConfirm(yes)
        }
        controller.onNewFrame = { [weak lc] _ in lc?.pushScreenIfChanged(force: false) }
        liveClient = lc
    }

    // MARK: - Handling Any Spoken or Typed Request

    func handle(_ rawText: String) {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        liveTranscript = text
        errorBanner = nil
        beginIslandTask(userText: text)

        // 0. Instant voice commands (0 LLM calls). The whole utterance must match.
        // A pending Yes/No question keeps its own words ("go on", "stop"), so it goes first.
        if pendingConfirmQuestion == nil, let quick = QuickCommandMatcher.match(text),
           runQuickCommand(quick, spoken: text) {
            return
        }
        lastTaskText = text
        pausedTask = nil

        if Words.isStop(text) {
            performStop(spoken: text)
            return
        }

        // If waiting on a confirmation prompt, resolve it directly
        if pendingConfirmQuestion != nil, let yn = Words.yesNo(text) {
            resolveConfirm(yn)
            return
        }

        // 1. 0ms LocalTools (battery, storage, time, world clock, unit conversions, calculator)
        if let instantAnswer = LocalTools.answer(text) {
            appendLog("local-tool: \(instantAnswer)")
            presentAnswer(instantAnswer)
            scheduleFollowUpIfNeeded()
            return
        }

        // 2. Live voice+screen session (Gemini Live / OpenAI Realtime) -> route directly into live session
        if prefs.provider.isLive {
            Task {
                if !sessionActive { await startSession(listenNow: false) }
                if liveClient == nil { setupLiveClient() }
                liveClient?.sendText(text)
            }
            return
        }

        // 3. Turn-based execution loop (Teleport -> Macro Replay -> Streaming AI Planner)
        runTask?.cancel()
        runTask = Task { [weak self] in
            guard let self else { return }
            defer { self.runTask = nil }
            if !self.sessionActive {
                self.sessionActive = true
                self.startLiveActivity()
            }
            await self.runTurnBasedTask(text)
        }
    }

    // MARK: - Instant Voice Commands (0 LLM calls)

    /// Stops the active task, the speech, and any open question.
    private func performStop(spoken: String) {
        runTask?.cancel(); runTask = nil
        pausedTask = nil
        speaker.stop()
        resolveConfirm(false)
        setPhase(.idle, status: Prompt.stopped(lang: uiLang(for: spoken)))
    }

    /// Shows a short message in the status line. The old status returns after two seconds.
    private func flashStatus(_ text: String) {
        let previous = statusText
        let phaseAtFlash = phase
        statusText = text
        updateLiveActivity()
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, self.statusText == text, self.phase == phaseAtFlash else { return }
            self.statusText = previous
            self.updateLiveActivity()
        }
    }

    /// Runs one quick command. Returns `false` when the command does not apply, so the request goes on to the AI.
    private func runQuickCommand(_ command: QuickCommand, spoken: String) -> Bool {
        appendLog("quick: \(command.rawValue)")
        let live = prefs.provider.isLive
        switch command {
        case .stop:
            performStop(spoken: spoken)

        case .wait:
            // A live session runs its own task, so the model handles the words.
            if live { return false }
            guard runTask != nil else {
                flashStatus(loc("quick.nothing_running"))
                scheduleFollowUpIfNeeded(forceListen: true)
                return true
            }
            pausedTask = lastTaskText
            runTask?.cancel(); runTask = nil
            speaker.stop()
            setPhase(.idle, status: loc("status.paused"), detail: lastTaskText)
            // The microphone stays ready for "go on".
            scheduleFollowUpIfNeeded(forceListen: true)

        case .resume:
            if live { return false }
            guard let task = pausedTask else {
                flashStatus(loc("quick.nothing_to_resume"))
                scheduleFollowUpIfNeeded(forceListen: true)
                return true
            }
            pausedTask = nil
            appendLog("quick: resume \"\(task)\"")
            flashStatus(locf("quick.resuming", task))
            handle(task)

        case .quiet:
            prefs.ttsMode = .off
            prefs.quietAfterActions = true
            speaker.stop()
            flashStatus(loc("quick.quiet_on"))
            if live { applySettingsIfActive() }
            if runTask == nil { scheduleFollowUpIfNeeded(forceListen: true) }

        case .talk:
            prefs.ttsMode = prefs.geminiKey.isEmpty ? .system : .gemini
            prefs.quietAfterActions = false
            flashStatus(loc("quick.talk_on"))
            if live {
                applySettingsIfActive()
            } else {
                transcriber.setPaused(true)
                speaker.speak(loc("quick.talk_on"))
            }

        case .home:
            runDeviceQuickCommand(label: "home") { agent in
                _ = await agent.controller.execute(Cmd(verb: "home", raw: "home"), observation: nil)
            }
        case .back:
            runDeviceQuickCommand(label: "back") { agent in
                _ = await agent.controller.execute(Cmd(verb: "back", raw: "back"), observation: nil)
            }
        case .scrollDown:
            runDeviceQuickCommand(label: "scroll down") { agent in
                _ = await agent.controller.execute(Cmd(verb: "scroll", word: "down", raw: "scroll down"), observation: nil)
            }
        case .scrollUp:
            runDeviceQuickCommand(label: "scroll up") { agent in
                _ = await agent.controller.execute(Cmd(verb: "scroll", word: "up", raw: "scroll up"), observation: nil)
            }
        case .closeApp:
            runDeviceQuickCommand(label: "close app") { agent in
                let c = agent.controller
                _ = await c.execute(Cmd(verb: "recents", raw: "recents"), observation: nil)
                try? await Task.sleep(for: .milliseconds(650))
                // The App Switcher shows the front app as the middle card. A swipe up closes it.
                _ = await c.execute(Cmd(verb: "swipe", nums: [500, 520, 500, 60, 220], raw: "swipe 500 520 500 60 220"), observation: nil)
                try? await Task.sleep(for: .milliseconds(350))
                _ = await c.execute(Cmd(verb: "home", raw: "home"), observation: nil)
            }

        case .status:
            presentAnswer(statusAnswer())
            scheduleFollowUpIfNeeded()
        }
        return true
    }

    /// Runs a phone action for a quick command. A running task stops first, because the user takes control.
    private func runDeviceQuickCommand(label: String, _ body: @escaping @MainActor (PhoneDiveAgent) async -> Void) {
        if runTask != nil {
            runTask?.cancel(); runTask = nil
            speaker.stop()
        }
        quickTask?.cancel()
        setPhase(.acting, status: loc("status.acting"), detail: label)
        quickTask = Task { @MainActor [weak self] in
            guard let self else { return }
            if !self.controller.hasSession { _ = await self.controller.connect() }
            await body(self)
            guard !Task.isCancelled else { return }
            if self.runTask == nil, self.phase == .acting {
                self.setPhase(.idle, status: self.loc("status.done"))
                self.scheduleFollowUpIfNeeded()
            }
        }
    }

    /// The answer for "what are you doing". It reads the newest action log and calls no AI.
    private func statusAnswer() -> String {
        guard let task = currentAgentTask else { return loc("quick.status_none") }
        let steps = task.log.suffix(3).map { entry -> String in
            entry.components(separatedBy: " -> ").first ?? entry
        }
        let list = steps.isEmpty ? loc("quick.status_no_steps") : steps.joined(separator: ", ")
        let key = runTask != nil ? "quick.status_working" : "quick.status_last"
        return locf(key, task.text, list)
    }

    private func runTurnBasedTask(_ text: String) async {
        let arabic = Words.hasArabic(text)

        // 3a. Instant bilingual Teleportation (0 LLM calls!)
        if prefs.teleportEnabled, let match = Teleport.matchInstant(text, installedApps: controller.launcher.installedApps()), let cmd = Grammar.parse(match.cmdLine) {
            setPhase(.acting, status: loc("status.teleporting"), detail: match.cmdLine)
            let out = await controller.execute(cmd, observation: nil)
            appendLog("teleport: \(cmd.raw) -> \(out.note)")
            if out.ok && match.completesTask {
                setPhase(.idle, status: loc("status.done"))
                scheduleFollowUpIfNeeded()
                return
            }
        }

        // 3b. Learned Skill Macro replay (0 LLM calls!)
        if prefs.macroReplayEnabled, let macro = memory.matchMacro(text) {
            setPhase(.acting, status: locf("status.replaying", macro.name))
            appendLog("macro replay: \(macro.name) (\(macro.steps.count) steps)")
            if await replayMacro(macro) {
                memory.bumpRuns(id: macro.id)
                setPhase(.idle, status: loc("status.done"))
                scheduleFollowUpIfNeeded()
                return
            }
        }

        // 3c. Ensure iPhone control session is live before multi-step vision loop
        if !controller.hasSession {
            _ = await controller.connect()
        }

        guard let planner = makePlanner() else {
            let msg = locf("error.configure_credentials", prefs.provider.displayName)
            errorBanner = msg
            setPhase(.error, status: loc("status.missing_key"), detail: msg)
            return
        }

        let task = AgentTask(text: text)
        currentAgentTask = task
        var loopGuard = LoopProgressGuard(maxNoOpRepeats: 2)
        var turnNum = 0
        let taskStartedAt = Date()
        let maxTurns = 30
        let maxTaskSeconds: TimeInterval = 15 * 60
        appendLog("task [\(planner.name)]: \(text)")

        while !Task.isCancelled && turnNum < maxTurns && Date().timeIntervalSince(taskStartedAt) < maxTaskSeconds {
            turnNum += 1
            setPhase(.thinking, status: locf("status.thinking_n", turnNum))
            let beforeSample = controller.currentViewportSample()
            // Fast OCR-first observation: in "auto" mode, skip heavy 960px JPEG when OCR already has >= 6 elements
            // (makes DeepSeek & ChatGPT turns 3-4x faster while still attaching images on sparse/stuck/visual turns).
            let quickObs = await controller.observe(includeImage: false, annotateSoM: false)
            let sparse = (quickObs?.elements.count ?? 0) < 6
            let wantImage: Bool = switch prefs.screenshotsMode {
            case "always": true
            case "never": false
            default:
                task.lookNext || task.stuck > 0 || sparse || (turnNum == 1 && Prompt.visual(task.text))
            }
            task.lookNext = false
            let obs: ScreenObservation
            if wantImage {
                let useSom = prefs.setOfMarks && (sparse || task.stuck > 0)
                obs = await controller.observe(
                    includeImage: true,
                    maxDim: 960,
                    quality: 0.78,
                    annotateSoM: useSom
                ) ?? quickObs ?? ScreenObservation(width: 1000, height: 2000, appHint: controller.activeAppHint, elements: [], fingerprint: 0, imageBase64: nil, somAnnotated: false)
            } else {
                obs = quickObs ?? ScreenObservation(width: 1000, height: 2000, appHint: controller.activeAppHint, elements: [], fingerprint: 0, imageBase64: nil, somAnnotated: false)
            }

            let note = memory.noteFor(appName: obs.appHint)
            let useThinking = AdaptiveThinking.shouldThink(
                mode: prefs.thinkingMode.rawValue,
                turnNumber: turnNum,
                stuckCount: task.stuck,
                elementCount: obs.elements.count,
                lastLog: task.log.last
            )
            if useThinking {
                appendLog("turn \(turnNum): adaptive thinking=on (stuck=\(task.stuck), elems=\(obs.elements.count))")
            }
            let promptText = Prompt.turn(task: task, obs: obs, turnNumber: turnNum, appNote: note)
            let turn = PlannerTurn(
                taskID: task.id,
                system: Prompt.systemPrompt(for: prefs.provider, languageMode: prefs.languageMode),
                text: promptText,
                imageBase64: obs.imageBase64,
                thinking: useThinking
            )

            let splitter = LineSplitter()
            @MainActor final class TurnProgress {
                var finished = false
                var shouldBreakTurn = false
                var turnChangedScreen = false
                var lastCommand = ""
                var actionKind: ScreenSettleTracker.ActionKind = .tapOrGesture
            }
            let progress = TurnProgress()

            do {
                try await planner.stream(turn: turn) { [weak self] chunk in
                    guard let self else { return }
                    let lines = splitter.feed(chunk)
                    for line in lines {
                        if progress.finished || progress.shouldBreakTurn || Task.isCancelled { return }
                        let res = await self.processStreamedLine(line, task: task, obs: obs, arabic: arabic)
                        if res.done { progress.finished = true }
                        if res.stopTurn { progress.shouldBreakTurn = true }
                        if res.mutated {
                            progress.turnChangedScreen = true
                            progress.lastCommand = line
                            if let kind = res.actionKind { progress.actionKind = kind }
                        }
                    }
                }
                if !progress.finished && !progress.shouldBreakTurn && !Task.isCancelled {
                    for line in splitter.flush() {
                        let res = await processStreamedLine(line, task: task, obs: obs, arabic: arabic)
                        if res.done { progress.finished = true; break }
                        if res.mutated {
                            progress.turnChangedScreen = true
                            progress.lastCommand = line
                            if let kind = res.actionKind { progress.actionKind = kind }
                        }
                    }
                }
            } catch {
                if Task.isCancelled { return }
                let msg = error.localizedDescription
                errorBanner = msg
                appendLog("planner error: \(msg)")
                setPhase(.error, status: loc("status.error"), detail: msg)
                return
            }

            if progress.finished {
                await planner.end(taskID: task.id)
                scheduleFollowUpIfNeeded()
                return
            }

            if progress.turnChangedScreen {
                let settle = await controller.waitUntilSettled(before: beforeSample, action: progress.actionKind)
                let didChange = settle?.didChange ?? true
                task.stuck = didChange ? 0 : task.stuck + 1
                if let beforeHash = beforeSample?.visualHash, let afterHash = settle?.sample.visualHash {
                    let verdict = loopGuard.recordAfter(
                        command: progress.lastCommand,
                        beforeHash: beforeHash,
                        afterHash: afterHash,
                        visuallyChanged: didChange
                    )
                    if verdict != .allow {
                        appendLog("turn-loop guard triggered: \(verdict)")
                        task.stuck = max(task.stuck, 2)
                        if case .oscillating = verdict {
                            await planner.end(taskID: task.id)
                            setPhase(.idle, status: loc("status.stopped_oscillating"))
                            return
                        }
                        if task.stuck >= 3 {
                            await planner.end(taskID: task.id)
                            setPhase(.idle, status: loc("status.stopped_no_progress"))
                            return
                        }
                    }
                }
            }
        }
        if !Task.isCancelled && (turnNum >= maxTurns || Date().timeIntervalSince(taskStartedAt) >= maxTaskSeconds) {
            appendLog("task stopped: reached limit (\(turnNum) turns, \(Int(Date().timeIntervalSince(taskStartedAt)))s)")
            await planner.end(taskID: task.id)
            setPhase(.idle, status: loc("status.stopped_turn_limit"))
        }

        await planner.end(taskID: task.id)
        // A cancelled task already has its own status (Stopped or Paused). Do not replace it.
        if !Task.isCancelled { setPhase(.idle, status: loc("status.stopped")) }
    }

    private func processStreamedLine(_ line: String, task: AgentTask, obs: ScreenObservation, arabic: Bool) async -> (done: Bool, stopTurn: Bool, mutated: Bool, actionKind: ScreenSettleTracker.ActionKind?) {
        guard let cmd = Grammar.parse(line) else { return (false, false, false, nil) }
        appendLog("cmd: \(cmd.raw)")

        switch cmd.verb {
        case "ignore":
            setPhase(.idle, status: loc("status.ignored"))
            return (true, true, false, nil)

        case "done":
            if phase != .answering {
                setPhase(.idle, status: loc("status.done"))
            }
            return (true, true, false, nil)

        case "answer":
            if let txt = cmd.text { presentAnswer(txt) }
            return (false, false, false, nil)

        case "ask":
            if let q = cmd.text {
                answerText = q
                setPhase(.answering, status: loc("status.question"), detail: q)
                speaker.speak(q)
                scheduleFollowUpIfNeeded(forceListen: true)
            }
            return (true, true, false, nil)

        case "look":
            task.lookNext = true
            return (false, true, false, nil)

        case "read_clip", "read_notifs":
            task.extraContext = prefs.phoneBrainEnabled ? PhoneBrain.readClipboard() : "Phone Brain is disabled."
            return (false, true, false, nil)

        case "list_apps":
            let q = cmd.text ?? ""
            task.extraContext = AppCatalog.formatListResponse(query: q, installedApps: controller.launcher.installedApps(), limit: 25)
            return (false, true, false, nil)

        case "device_info":
            task.extraContext = LocalTools.deviceSummary(activeApp: controller.activeAppHint)
            return (false, true, false, nil)

        case "note":
            if let n = cmd.text { task.notes.append(n) }
            return (false, false, false, nil)

        default:
            // Safety confirmation gate
            if !task.approved, let risk = SafetyGuard.risk(for: cmd, observation: obs) {
                let promptLang = arabic ? "ar" : prefs.appLanguage.rawValue
                let question = risk.hasPrefix("!")
                    ? Prompt.confirmQuestion(lang: promptLang, what: String(risk.dropFirst()))
                    : Prompt.riskyTap(lang: promptLang, label: risk)
                let ok = await askUserConfirm(question: question)
                if !ok {
                    setPhase(.idle, status: Prompt.declined(lang: promptLang))
                    return (true, true, false, nil)
                }
                task.approved = true
            }

            noteStep(cmd.raw)
            setPhase(.acting, status: loc("status.acting"))
            let out = await controller.execute(cmd, observation: obs)
            task.log.append("\(cmd.raw) -> \(out.note)")
            if out.ok {
                recordTraceStep(cmd: cmd, obs: obs, task: task)
            }
            let kind: ScreenSettleTracker.ActionKind = switch cmd.verb {
            case "open", "appsearch", "settings", "maps", "navigate", "yt", "appstore", "playstore",
                 "websearch", "whatsapp", "sms", "mail", "call", "shortcut", "url", "home":
                .appLaunch
            case "type", "replace", "key", "enter", "set_clip":
                .typeOrKey
            default:
                .tapOrGesture
            }
            return (false, cmd.screenChanging, cmd.mutating, kind)
        }
    }

    private func recordTraceStep(cmd: Cmd, obs: ScreenObservation, task: AgentTask) {
        switch cmd.verb {
        case "open":
            task.trace.append(MacroStep(verb: "open", text: cmd.text ?? ""))
        case "tap":
            if let ref = cmd.ref, let el = obs.element(ref) {
                task.trace.append(MacroStep(verb: "tap", label: el.label, gridX: el.gridX, gridY: el.gridY))
            } else if cmd.nums.count >= 2 {
                task.trace.append(MacroStep(verb: "tap", gridX: cmd.nums[0], gridY: cmd.nums[1]))
            }
        case "type":
            task.trace.append(MacroStep(verb: "type", text: cmd.text ?? ""))
        case "enter", "home", "back":
            task.trace.append(MacroStep(verb: cmd.verb))
        default: break
        }
    }

    private func replayMacro(_ macro: SkillMacro) async -> Bool {
        for step in macro.steps {
            if Task.isCancelled { return false }
            let cmd: Cmd
            switch step.verb {
            case "open":
                cmd = Cmd(verb: "open", text: step.text, raw: "open \"\(step.text)\"")
            case "tap":
                if !step.label.isEmpty, let obs = await controller.observe(includeImage: false, annotateSoM: false),
                   let match = obs.elements.first(where: { Words.norm($0.label) == Words.norm(step.label) }) {
                    cmd = Cmd(verb: "tap", nums: [match.gridX, match.gridY], raw: "tap \(match.gridX) \(match.gridY)")
                } else if step.gridX >= 0 && step.gridY >= 0 {
                    cmd = Cmd(verb: "tap", nums: [step.gridX, step.gridY], raw: "tap \(step.gridX) \(step.gridY)")
                } else { return false }
            case "type":
                cmd = Cmd(verb: "type", text: step.text, raw: "type \"\(step.text)\"")
            default:
                cmd = Cmd(verb: step.verb, raw: step.verb)
            }
            let beforeSample = controller.currentViewportSample()
            let out = await controller.execute(cmd, observation: nil)
            if !out.ok { return false }
            let kind: ScreenSettleTracker.ActionKind = (cmd.verb == "open" ? .appLaunch : (cmd.verb == "type" ? .typeOrKey : .tapOrGesture))
            _ = await controller.waitUntilSettled(before: beforeSample, action: kind)
        }
        return true
    }

    func saveLastTaskAsMacro(name: String, trigger: String, steps: [MacroStep]) {
        memory.saveMacro(SkillMacro(name: name, trigger: trigger, steps: steps, taughtByUser: true))
    }

    /// The planner for one provider. It is `nil` when the provider has no credentials or no turn-based mode.
    private func makeSinglePlanner(_ provider: AIProvider, openrouterModelOverride: String? = nil) -> (any Planner)? {
        switch provider {
        case .chatgpt:
            guard prefs.chatGptSignedIn else { return nil }
            return ChatGptPlanner(auth: chatGptAuth, model: prefs.chatGptModel,
                                  effort: prefs.chatGptEffectiveEffort(prefs.chatGptModel))
        case .deepseek:
            guard !prefs.deepseekKey.isEmpty else { return nil }
            return DeepSeekPlanner(apiKey: prefs.deepseekKey, model: prefs.deepseekModel)
        case .geminiFlash:
            guard !prefs.geminiKey.isEmpty else { return nil }
            return GeminiFlashPlanner(apiKey: prefs.geminiKey, model: prefs.geminiFlashModel)
        case .claude:
            return ClaudeBridgePlanner(baseURL: prefs.bridgeUrl, model: prefs.claudeModel, effort: prefs.claudeEffort)
        case .openrouter:
            guard !prefs.openrouterKey.isEmpty else { return nil }
            let model = (openrouterModelOverride ?? prefs.openrouterModel).trimmingCharacters(in: .whitespacesAndNewlines)
            return OpenRouterPlanner(apiKey: prefs.openrouterKey, model: model.isEmpty ? OpenRouterCatalog.defaultModel : model)
        case .geminiLive, .openaiRealtime:
            return nil
        }
    }

    /// The provider order for the `auto` backup. Claude Bridge is only a backup when the user picks it.
    private static let autoBackupOrder: [AIProvider] = [.openrouter, .chatgpt, .deepseek, .geminiFlash]

    /// The primary planner, wrapped with the backups when the user set any.
    private func makePlanner() -> (any Planner)? {
        guard let primary = makeSinglePlanner(prefs.provider) else { return nil }
        var fallbacks: [any Planner] = []

        // 1. A second OpenRouter model, on the same key.
        if prefs.provider == .openrouter {
            let backup = prefs.openrouterBackupModel.trimmingCharacters(in: .whitespacesAndNewlines)
            let main = prefs.openrouterModel.trimmingCharacters(in: .whitespacesAndNewlines)
            if !backup.isEmpty, backup != main,
               let planner = makeSinglePlanner(.openrouter, openrouterModelOverride: backup) {
                fallbacks.append(planner)
            }
        }

        // 2. A second provider.
        let choice = prefs.backupProvider
        if choice != "off" {
            var other: AIProvider?
            if choice == "auto" {
                other = Self.autoBackupOrder.first { $0 != prefs.provider && makeSinglePlanner($0) != nil }
            } else if let named = AIProvider(rawValue: choice), !named.isLive, named != prefs.provider,
                      makeSinglePlanner(named) != nil {
                other = named
            }
            if let other, let planner = makeSinglePlanner(other) { fallbacks.append(planner) }
        }

        guard !fallbacks.isEmpty else { return primary }
        return FailoverPlanner(primary: primary, fallbacks: fallbacks) { [weak self] failed, next, reason in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.appendLog("failover: \(failed) failed (\(reason)). Retrying on \(next)")
                self.setPhase(.thinking, status: self.loc("status.failover"))
            }
        }
    }

    // MARK: - Answer, Confirm, Follow-up

    func presentAnswer(_ text: String) {
        answerText = text
        ReplyInboxStore.shared.record(text: text, prompt: liveTranscript.isEmpty ? nil : liveTranscript)
        setPhase(.answering, status: loc("status.answer"), detail: text)
        if prefs.ttsMode != .off {
            transcriber.setPaused(true)
        }
        speaker.speak(text)
    }

    func askUserConfirm(question: String) async -> Bool {
        let lang = uiLang(for: question)
        pendingConfirmQuestion = question
        setPhase(.waitingConfirm, status: loc("status.confirm"), detail: nil, confirm: (question, Prompt.yes(lang: lang), Prompt.no(lang: lang)))
        // Speak a crisp offline cue so the user immediately hears PhoneDive paused for Yes/No
        // without changing AVAudioSession category or interrupting Live mic streaming.
        speaker.speakCue(question)
        confirmToken += 1
        let token = confirmToken
        let result = await withCheckedContinuation { cont in
            self.confirmCont = cont
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(30))
                // Only this question times out, not a later one.
                guard let self, self.confirmToken == token else { return }
                self.resolveConfirm(false)
            }
        }
        pendingConfirmQuestion = nil
        return result
    }

    func resolveConfirm(_ yes: Bool) {
        if let cont = confirmCont {
            confirmCont = nil
            pendingConfirmQuestion = nil
            cont.resume(returning: yes)
        }
    }

    private func scheduleFollowUpIfNeeded(forceListen: Bool = false) {
        guard sessionActive, !prefs.provider.isLive else { return }
        let wantHandsFree = prefs.micMode == .live
        let wantSmartFollowUp = prefs.micMode == .smart && prefs.followUpSeconds > 0
        guard wantHandsFree || wantSmartFollowUp || forceListen else { return }
        followUpTask?.cancel()
        followUpTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(160))
            guard let self, self.sessionActive, !self.speaker.speaking else { return }
            self.startListeningTurn(followUp: !wantHandsFree && !forceListen)
        }
    }

    // MARK: - Deep Links (Dynamic Island / Shortcuts)

    func handleDeepLink(_ url: URL) {
        guard url.scheme == "phonedive" else { return }
        switch url.host {
        case "start":
            if !sessionActive {
                Task { await startSession(listenNow: prefs.micMode != .type) }
            } else {
                toggleMic()
            }
        case "confirm-yes": resolveConfirm(true)
        case "confirm-no": resolveConfirm(false)
        case "listen": toggleMic()
        case "stop": Task { await stopSession() }
        case "reply": focusCommandToken += 1
        default: break
        }
    }

    // MARK: - Dynamic Island / Live Activity

    private func setPhase(
        _ newPhase: PhoneDiveAttributes.ContentState.Phase,
        status: String,
        detail: String? = nil,
        confirm: (String, String, String)? = nil
    ) {
        if newPhase != phase { phaseSince = Date() }
        phase = newPhase
        statusText = status
        updateLiveActivity(detail: detail, confirm: confirm)
    }

    private func startLiveActivity() {
        let state = makeContentState(detail: nil, confirm: nil)
        let box = liveActivityBox
        Task { await box.startOrUpdate(state: state) }
    }

    /// Sends the newest state to the island. Several calls in 0.25 s become one update,
    /// because iOS throttles an activity that updates too often.
    private func updateLiveActivity(detail: String? = nil, confirm: (String, String, String)? = nil) {
        if let confirm { pendingIslandConfirm = confirm }
        if confirm == nil && phase != .waitingConfirm { pendingIslandConfirm = nil }
        if let detail, phase == .answering || phase == .error { answerTextForIsland = detail }
        guard !islandUpdatePending else { return }
        islandUpdatePending = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard let self else { return }
            self.islandUpdatePending = false
            let state = self.makeContentState(detail: nil, confirm: self.pendingIslandConfirm)
            let box = self.liveActivityBox
            await box.update(state: state)
        }
    }

    @ObservationIgnored private var pendingIslandConfirm: (String, String, String)?
    @ObservationIgnored private var answerTextForIsland: String?

    /// A new request starts: clear the old reply and steps on the island.
    private func beginIslandTask(userText: String?) {
        islandUserText = userText
        islandStep = nil
        islandStepCount = 0
        answerTextForIsland = nil
        answerText = nil
        updateLiveActivity()
    }

    /// Shows one phone step on the island, for example `Tap "Search"`.
    func noteStep(_ raw: String) {
        islandStepCount += 1
        islandStep = Self.stepLabel(raw)
        updateLiveActivity()
    }

    static func stepLabel(_ raw: String) -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "_", with: " ")
        guard let first = text.first else { return "" }
        let label = first.uppercased() + text.dropFirst()
        return label.count > 48 ? String(label.prefix(47)) + "…" : label
    }

    private func endLiveActivity() {
        let finalState = makeContentState(detail: nil, confirm: nil)
        let box = liveActivityBox
        Task { await box.end(state: finalState) }
    }

    private func makeContentState(detail: String?, confirm: (String, String, String)?) -> PhoneDiveAttributes.ContentState {
        let micOn = (prefs.provider.isLive ? (liveClient?.micStreaming ?? false) : transcriber.listening)
        return PhoneDiveAttributes.ContentState(
            phase: phase,
            providerLabel: prefs.provider.displayName,
            statusText: statusText,
            detailText: detail ?? answerTextForIsland ?? answerText,
            confirmQuestion: confirm?.0,
            confirmYesLabel: confirm?.1,
            confirmNoLabel: confirm?.2,
            micActive: micOn,
            userText: islandUserText,
            stepText: islandStep,
            stepCount: islandStepCount,
            phaseSince: phaseSince,
            appLanguage: prefs.appLanguage.rawValue
        )
    }

    // MARK: - Localization

    /// The text for a key in the interface language.
    func loc(_ key: String) -> String {
        L10n.t(key, lang: prefs.appLanguage.rawValue)
    }

    /// The text for a key in the interface language, with format arguments.
    func locf(_ key: String, _ args: CVarArg...) -> String {
        String(format: loc(key), arguments: args)
    }

    /// Arabic text keeps an Arabic answer. Other text follows the interface language.
    func uiLang(for text: String) -> String {
        Words.hasArabic(text) ? "ar" : prefs.appLanguage.rawValue
    }

    /// Call after the interface language changes. It refreshes the idle status and the Live Activity.
    func appLanguageDidChange() {
        if phase == .idle { statusText = loc("status.ready") }
        updateLiveActivity()
    }

    func appendLog(_ line: String) {
        // Also to the system log, so tools/iphone.sh log can read it from the Mac.
        Self.osLog.notice("PD: \(line, privacy: .public)")
        DiagnosticsLog.shared.write(line)
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        logs.append("[\(f.string(from: Date()))] \(line)")
        if logs.count > 120 { logs.removeFirst(logs.count - 120) }
    }
}

private actor LiveActivityBox {
    private var activity: Activity<PhoneDiveAttributes>?

    func startOrUpdate(state: PhoneDiveAttributes.ContentState) async {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        if let existing = activity {
            await existing.update(ActivityContent(state: state, staleDate: nil))
        } else {
            activity = try? Activity.request(
                attributes: PhoneDiveAttributes(),
                content: ActivityContent(state: state, staleDate: nil),
                pushType: nil
            )
        }
    }

    func update(state: PhoneDiveAttributes.ContentState) async {
        guard let existing = activity else {
            DiagnosticsLog.shared.write("island: no activity for update (\(state.phase.rawValue))")
            return
        }
        await existing.update(ActivityContent(state: state, staleDate: nil))
        DiagnosticsLog.shared.write("island: \(state.phase.rawValue) \"\(state.statusText)\" step=\(state.stepCount) activity=\(existing.activityState)")
    }

    func end(state: PhoneDiveAttributes.ContentState) async {
        guard let existing = activity else { return }
        activity = nil
        await existing.end(ActivityContent(state: state, staleDate: nil), dismissalPolicy: .immediate)
    }

    func clearAll() async {
        activity = nil
        for existing in Activity<PhoneDiveAttributes>.activities {
            await existing.end(nil, dismissalPolicy: .immediate)
        }
    }
}
