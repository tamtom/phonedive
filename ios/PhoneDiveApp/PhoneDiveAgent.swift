@preconcurrency import ActivityKit
import Foundation
import AVFoundation
import Observation
import OSLog
import PhoneProbeCore
import UIKit

/// Master PhoneDive iOS coordinator uniting all 5 AI providers, voice I/O, on-device vision/HID,
/// Dynamic Island Live Activity, LocalTools, Teleportation, Skill Macros, and Safety Guard.
@MainActor
@Observable
final class PhoneDiveAgent {
    static let shared = PhoneDiveAgent()
    var checkedDevice: String? {
        get { UserDefaults.standard.string(forKey: "verifiedControlDevice") }
        set { UserDefaults.standard.set(newValue, forKey: "verifiedControlDevice") }
    }
    private var startingInPlace = false
    private var controlApproved = false

    nonisolated static let osLog = Logger(subsystem: Bundle.main.bundleIdentifier ?? "app.phonedive", category: "agent")
    var prefs: PhoneDivePrefs
    let controller = PhoneController()
    let memory = MemoryStore()
    let chatGptAuth: ChatGptAuth
    let skydiveAuth: SkydiveAuth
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
    private(set) var pendingConfirmDeadline: Date?
    private(set) var pendingConfirmDuration: TimeInterval?
    private(set) var logs: [String] = []
    private(set) var lastTaskText = ""
    /// Increments when the island "Type" button asks the app to focus the command field.
    private(set) var focusCommandToken = 0
    @ObservationIgnored private var islandUserText: String?
    @ObservationIgnored private var islandStep: String?
    @ObservationIgnored private var islandStepCount = 0
    @ObservationIgnored private var phaseSince = Date()
    @ObservationIgnored private var islandUpdatePending = false

    private enum ConfirmOutcome {
        case approved
        case declined
        case steered(String)
    }

    @ObservationIgnored private var liveClient: (any LiveSessionClient)?
    @ObservationIgnored private var runTask: Task<Void, Never>?
    @ObservationIgnored private var confirmCont: CheckedContinuation<ConfirmOutcome, Never>?
    @ObservationIgnored private var confirmToken = 0
    @ObservationIgnored private var askCont: CheckedContinuation<String?, Never>?
    @ObservationIgnored private var askToken = 0
    @ObservationIgnored private var conversation = ConversationMemory()
    @ObservationIgnored private let liveActivityBox = LiveActivityBox()
    @ObservationIgnored private let noticeDesk = NoticeDesk()
    @ObservationIgnored private lazy var skydiveSpeaker = SkydiveSpokenReply(prefs: prefs) { [weak self] muted in
        (self?.liveClient as? SkydiveClient)?.setMicMutedForSpeech(muted)
    }
    @ObservationIgnored private lazy var sessionNotices = SessionNotices.local(noticeDesk) { [weak self] words in
        guard let self, self.sessionActive, self.prefs.provider == .skydive else { return }
        self.skydiveSpeaker.say(words)
    }
    @ObservationIgnored private var activeConfirmNoticeID: UUID?
    @ObservationIgnored private var earlyOpenedBundle: String?
    @ObservationIgnored private var followUpTask: Task<Void, Never>?
    @ObservationIgnored private var debugBridge: AnyObject?
    /// The text of a task that the user paused with "wait". "Resume" runs it again.
    private(set) var pausedTask: String?
    /// The newest task of this app run. "What are you doing" reads its action log.
    @ObservationIgnored private var currentAgentTask: AgentTask?
    /// The task whose model loop runs now. Speech during the loop goes into this task.
    @ObservationIgnored private var steerableTask: AgentTask?
    @ObservationIgnored private var steerPending = false
    /// Words that arrive before the model loop of the task starts.
    @ObservationIgnored private var earlySteers: [String] = []
    /// Requests that wait for the end of the active task.
    private(set) var queuedRequests: [String] = []
    @ObservationIgnored private var queueTask: Task<Void, Never>?
    @ObservationIgnored private var lastRunSucceeded = false
    @ObservationIgnored private var commandRunning = false
    @ObservationIgnored private var turnStream: Task<Void, Error>?
    @ObservationIgnored private var runGeneration = 0
    @ObservationIgnored private var quickTask: Task<Void, Never>?
    @ObservationIgnored private var echoFilter = SelfEchoFilter()
    @ObservationIgnored private var lockObserver: NSObjectProtocol?

    init() {
        let p = PhoneDivePrefs()
        self.prefs = p
        self.controller.uiTreeEnabled = p.uiTreeEnabled
        self.chatGptAuth = ChatGptAuth(prefs: p)
        self.skydiveAuth = SkydiveAuth(prefs: p)
        self.transcriber = SpeechTranscriber(prefs: p)
        self.speaker = SpeechSpeaker(prefs: p)
        wireCallbacks()
    }

    private func wireCallbacks() {
        noticeDesk.registerCategories(lang: prefs.appLanguage.rawValue)
        noticeDesk.onChoice = { [weak self] id, allowed in
            guard let self, self.activeConfirmNoticeID == id else { return }
            self.appendLog("notice-confirm: \(allowed ? "allow" : "deny")")
            self.resolveConfirm(allowed)
        }
        noticeDesk.onReply = { [weak self] text in
            guard let self else { return }
            self.appendLog("notice-reply: \(text)")
            self.handle(text)
        }
        noticeDesk.onUnseenQuestion = { [weak self] in
            guard let self else { return }
            self.appendLog("notice: question sent while notification banners are off -> bringing PhoneDive forward")
            if self.sessionActive {
                Task { await self.controller.bringPhoneDiveToFront() }
            }
        }
        skydiveSpeaker.onLog = { [weak self] msg in
            self?.appendLog(msg)
        }
        PhoneDiveActivityActions.handler = { [weak self] action in
            self?.appendLog("island: \(action)")
            self?.handleDeepLink(URL(string: "phonedive://\(action)")!)
        }
        if lockObserver == nil {
            lockObserver = NotificationCenter.default.addObserver(
                forName: UIApplication.protectedDataWillBecomeUnavailableNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.sessionActive else { return }
                    self.appendLog("system: iPhone locked -> stopping active session")
                    await self.stopSession()
                }
            }
        }
        transcriber.onPartial = { [weak self] text in
            guard let self else { return }
            if self.prefs.ttsMode != .off, self.echoFilter.isEcho(text, at: ProcessInfo.processInfo.systemUptime) {
                return
            }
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
            if self.prefs.ttsMode != .off, self.echoFilter.isEcho(text, at: ProcessInfo.processInfo.systemUptime) {
                self.appendLog("echo-filter: dropped self-echo (\(text.count) chars)")
                return
            }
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
        guard !startingInPlace && !sessionActive && UIApplication.shared.applicationState != .background else { return }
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
    private var sessionGeneration = 0

    func startSession(listenNow: Bool = true) async {
        guard !starting, !sessionActive, prefs.hasActiveCredentials else { return }
        let generation = sessionGeneration
        starting = true
        defer { starting = false }
        errorBanner = nil
        if !controller.isReady && !startingInPlace {
            setPhase(.thinking, status: loc("status.connecting_iphone"))
            let connected = await controller.connect()
            if !connected {
                appendLog("control not connected yet: \(controller.lastError ?? "unpaired")")
            }
        }
        guard generation == sessionGeneration, !Task.isCancelled else { return }
        guard controller.isReady || startingInPlace else {
            checkedDevice = nil
            errorBanner = controller.lastError ?? loc("status.ready_no_control")
            setPhase(.error, status: loc("status.ready_no_control"))
            return
        }
        if prefs.shareDisplay && prefs.provider != .skydive {
            let started = await controller.beginDisplaySharing { [weak self] in
                Task { @MainActor in await self?.stopSession() }
            }
            guard generation == sessionGeneration, !Task.isCancelled else {
                controller.endDisplaySharing()
                return
            }
            guard started else {
                setPhase(.idle, status: loc("adv.share_failed"))
                return
            }
        }
        sessionActive = true
        noticeDesk.registerCategories(lang: prefs.appLanguage.rawValue)
        if !startingInPlace && UserDefaults.standard.bool(forKey: "finishedPractice") {
            await SessionNotices.requestIfNeeded()
            guard generation == sessionGeneration, sessionActive else { return }
        }
        // PhoneDive opens other apps, so it is often in the background during a task.
        // Without this, iOS suspends it after about 30 s and the task stops on "Acting…".
        if !startingInPlace { BackgroundKeepAlive.shared.acquire("session") }
        setPhase(.idle, status: controller.isReady ? loc("status.ready") : loc("status.ready_no_control"))
        if !startingInPlace { startLiveActivity() }

        if prefs.provider.isLive {
            if prefs.provider == .skydive {
                // Pre-warm audio output engine while PhoneDive is still in the foreground (iOS 27 ScreenCaptureKit fix).
                if !startingInPlace { skydiveSpeaker.prepare() }
            }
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

    /// Action Button / Siri toggle: starts a session if idle, or cleanly stops an active session.
    func toggleFromCurrentApp() async -> Bool {
        if sessionActive {
            await stopSession()
            return true
        }
        guard !starting, UIApplication.shared.applicationState == .background,
              UIApplication.shared.isProtectedDataAvailable,
              prefs.provider == .skydive, prefs.skydiveSignedIn, checkedDevice != nil,
              prefs.micMode == .type || AVAudioApplication.shared.recordPermission == .granted else { return false }
        await controller.prepare(useEmbeddedTunnel: prefs.useEmbeddedTunnel, peerIP: prefs.vpnPeerIP, loadOnly: true)
        guard !controller.tunnelProfileMissing, controller.reachableDevice?.id.rawValue == checkedDevice,
              !sessionActive, !starting else { return false }
        startingInPlace = true
        await startSession(listenNow: prefs.micMode != .type)
        guard sessionActive else {
            startingInPlace = false
            controlApproved = false
            return false
        }
        let limit = ContinuousClock.now.advanced(by: .seconds(60))
        while sessionActive && !controlApproved && !Task.isCancelled && ContinuousClock.now < limit {
            try? await Task.sleep(for: .milliseconds(100))
        }
        if !controlApproved && sessionActive { await stopSession() }
        return true
    }

    func toggleSessionFromIntent() async {
        if sessionActive || starting {
            await stopSession()
        } else {
            await startSession(listenNow: prefs.micMode != .type)
        }
    }

    func stopSession() async {
        sessionGeneration &+= 1
        sessionActive = false
        echoFilter.clear()
        controller.endDisplaySharing()
        clearQueue()
        BackgroundKeepAlive.shared.release("session")
        runTask?.cancel(); runTask = nil
        quickTask?.cancel(); quickTask = nil
        pausedTask = nil
        followUpTask?.cancel(); followUpTask = nil
        transcriber.stop()
        speaker.stop()
        skydiveSpeaker.finish()
        liveClient?.close(); liveClient = nil
        resolveConfirm(false)
        resolveAsk(nil)
        noticeDesk.withdrawConfirm()
        sessionNotices.finish(nil)
        setPhase(.idle, status: loc("status.stopped"))
        endLiveActivity()
        if !prefs.keepTunnelWhenStopped && (!startingInPlace || controlApproved) {
            await controller.stopTunnel()
        }
        startingInPlace = false
        controlApproved = false
        appendLog("session stopped (tunnel=\(controller.tunnelText))")
    }

    /// Restarts the active listening / Live client cleanly when provider or mic mode changes mid-session.
    func applySettingsIfActive() {
        controller.uiTreeEnabled = prefs.uiTreeEnabled
        noticeDesk.registerCategories(lang: prefs.appLanguage.rawValue)
        guard sessionActive else { return }
        followUpTask?.cancel(); followUpTask = nil
        transcriber.stop()
        speaker.stop()
        skydiveSpeaker.finish()
        liveClient?.close(); liveClient = nil
        if prefs.provider.isLive {
            if prefs.provider == .skydive { skydiveSpeaker.prepare() }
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

    func resumePhoneControl() async {
        controller.tunnel.renewLease()
        if sessionActive && prefs.provider == .skydive {
            skydiveSpeaker.prepare()
        }
        guard sessionActive, !starting, !controller.connecting, !controller.isReady,
              !prefs.shareDisplay, !controller.nativePNGPaused else { return }
        let connected = await controller.connect()
        guard sessionActive else { return }
        if connected {
            liveClient?.pushScreenIfChanged(force: true)
        } else {
            await stopSession()
            setPhase(.error, status: loc("status.ready_no_control"))
        }
    }

    private func setupLiveClient() {
        liveClient?.close()
        let lc: any LiveSessionClient
        switch prefs.provider {
        case .skydive:
            let sd = SkydiveClient(prefs: prefs, auth: skydiveAuth, controller: controller)
            sd.inPlace = startingInPlace
            sd.prepareControl = { [weak self, weak sd] in
                guard let self, self.sessionActive, self.liveClient === sd else { return false }
                self.controlApproved = true
                BackgroundKeepAlive.shared.acquire("session")
                self.startLiveActivity()
                self.skydiveSpeaker.prepare()
                self.controller.warmForSkydive()
                let ok = await self.controller.connect()
                guard self.sessionActive, self.liveClient === sd else { return false }
                self.controller.setNativePNGPaused(true)
                return ok
            }
            sd.isSpeakingReply = { [weak self] in
                self?.skydiveSpeaker.isTalking == true
            }
            sd.onSessionEnded = { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.sessionActive else { return }
                    await self.stopSession()
                }
            }
            lc = sd
        case .openaiRealtime:
            lc = OpenAIRealtimeClient(prefs: prefs, controller: controller)
        default:
            lc = GeminiLiveClient(prefs: prefs, controller: controller)
        }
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
            self.sessionNotices.answer(t)
        }
        lc.onRms = { [weak self] r in self?.micLevel = r }
        lc.onMicSleep = { [weak self] in self?.setPhase(.idle, status: self?.loc("status.sleeping") ?? "") }
        lc.onError = { [weak self] e in
            self?.errorBanner = e
            self?.appendLog("live error: \(e)")
            self?.setPhase(.error, status: self?.loc("status.error") ?? "", detail: e)
            self?.sessionNotices.issue(e)
        }
        lc.onLog = { [weak self] l in self?.appendLog(l) }
        lc.conversationContext = { [weak self] in self?.conversation.promptBlock() ?? "" }
        lc.onTurnRecorded = { [weak self] turn in self?.conversation.record(turn) }
        let isSkydive = prefs.provider == .skydive
        lc.onConfirmRequest = { [weak self] q in
            guard let self else { return false }
            return await self.askUserConfirm(question: q, manualOnly: isSkydive)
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

        // 0a. If waiting for an inline answer to `ask "..."`, deliver directly to the active task (preserves full context!).
        if askCont != nil {
            if Words.isStop(text) {
                resolveAsk(nil)
                performStop(spoken: text)
            } else {
                resolveAsk(text)
            }
            return
        }

        if pendingConfirmQuestion != nil {
            if Words.isStop(text) {
                resolveConfirm(false)
                return
            }
            if let yn = Words.yesNo(text) {
                resolveConfirm(yn)
                return
            }
            resolveConfirmSteer(text)
            return
        }

        // 0c. A task runs now: change it, or put the request in the queue. "Stop", "wait" and the other
        // control commands go on to the next step, because they always act at once.
        if runTask != nil, !prefs.provider.isLive, !Words.isStop(text),
           [nil, .home, .back, .scrollUp, .scrollDown, .closeApp].contains(QuickCommandMatcher.match(text)) {
            let next = BusyRequest.route(text, queueByDefault: prefs.busyMode == .queue)
            if next.queue {
                queuedRequests.append(next.text)
                appendLog("queue (\(queuedRequests.count)): \(next.text)")
                flashStatus(locf("busy.queued", queuedRequests.count, next.text))
                return
            }
            guard let task = steerableTask else {
                // The task starts now, but its model loop does not run yet. Keep the words for it.
                appendLog("steer (early): \(text)")
                earlySteers.append(text)
                flashStatus(loc("busy.added"))
                return
            }
            appendLog("steer: \(text)")
            task.added.append(text)
            steerPending = true
            flashStatus(loc("busy.added"))
            // Do not cut a tap or a swipe in the middle. The loop stops before the next command.
            if !commandRunning { turnStream?.cancel() }
            return
        }

        beginIslandTask(userText: text)

        // 0d. Instant voice commands (0 LLM calls). The whole utterance must match.
        if let quick = QuickCommandMatcher.match(text),
           runQuickCommand(quick, spoken: text) {
            return
        }
        lastTaskText = text
        pausedTask = nil

        if Words.isStop(text) {
            performStop(spoken: text)
            return
        }

        // 1. 0ms LocalTools (battery, storage, time, world clock, unit conversions, calculator)
        if let instantAnswer = LocalTools.answer(text) {
            appendLog("local-tool: \(instantAnswer)")
            presentAnswer(instantAnswer)
            scheduleFollowUpIfNeeded()
            return
        }

        // 2. Live voice+screen session (Skydive / Gemini Live / OpenAI Realtime) -> route directly into live session
        if prefs.provider.isLive {
            Task {
                if !sessionActive { await startSession(listenNow: false) }
                guard sessionActive else { return }
                if liveClient == nil { setupLiveClient() }
                if prefs.provider == .skydive { skydiveSpeaker.stop() }
                liveClient?.sendText(text)
                if prefs.provider == .skydive && controller.isReady {
                    await controller.returnToLastTargetAppIfForeground()
                }
            }
            return
        }

        // 3. Turn-based execution loop (Teleport -> Macro Replay -> Streaming AI Planner)
        runTask?.cancel()
        runGeneration += 1
        earlySteers.removeAll()
        let generation = runGeneration
        runTask = Task { [weak self] in
            guard let self else { return }
            // A cancelled task can end after the next one starts. It must not clear the handle of the new task.
            defer { if self.runGeneration == generation { self.runTask = nil } }
            if !self.sessionActive {
                await self.startSession(listenNow: false)
                guard self.sessionActive, !Task.isCancelled else { return }
            }
            self.lastRunSucceeded = false
            await self.runTurnBasedTask(text)
            // The task ended without a model loop (an instant action), so the early words are the next request.
            if !Task.isCancelled, !self.earlySteers.isEmpty { self.queuedRequests.insert(self.earlySteers.joined(separator: ". "), at: 0) }
            if !Task.isCancelled { self.startNextInQueue(afterSuccess: self.lastRunSucceeded) }
        }
    }

    /// Runs the next request in the queue. After a failed task the queue is dropped,
    /// because the next request can depend on a result that does not exist.
    private func startNextInQueue(afterSuccess ok: Bool) {
        queueTask?.cancel()
        guard !queuedRequests.isEmpty else { return }
        guard ok else {
            appendLog("queue: dropped \(queuedRequests.count) after a failed task")
            queuedRequests.removeAll()
            flashStatus(loc("busy.cleared"))
            return
        }
        let showsAnswer = phase == .answering
        queueTask = Task { @MainActor [weak self] in
            // Give the user time to read the answer, and let the voice finish.
            try? await Task.sleep(for: .milliseconds(showsAnswer ? 2500 : 200))
            while let self, !Task.isCancelled, self.runTask != nil || self.speaker.speaking {
                try? await Task.sleep(for: .milliseconds(150))
            }
            guard let self, !Task.isCancelled, self.sessionActive, !self.queuedRequests.isEmpty else { return }
            let next = self.queuedRequests.removeFirst()
            self.appendLog("queue: start \"\(next)\"")
            self.handle(next)
        }
    }

    private func clearQueue() {
        queueTask?.cancel(); queueTask = nil
        queuedRequests.removeAll()
    }

    // MARK: - Instant Voice Commands (0 LLM calls)

    /// Stops the active task, the speech, and any open question.
    private func performStop(spoken: String) {
        clearQueue()
        runTask?.cancel(); runTask = nil
        quickTask?.cancel(); quickTask = nil
        if let client = liveClient {
            client.close()
            liveClient = nil
        }
        pausedTask = nil
        speaker.stop()
        resolveConfirm(false)
        resolveAsk(nil)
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
            if !self.sessionActive { await self.startSession(listenNow: false) }
            guard self.sessionActive, self.controller.isReady, !Task.isCancelled else { return }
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
                recordConversation(userText: text, appHint: controller.activeAppHint, summary: "\(cmd.raw) -> \(out.note)")
                lastRunSucceeded = true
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
                lastRunSucceeded = true
                recordConversation(userText: text, appHint: controller.activeAppHint, summary: "replayed the saved routine \"\(macro.name)\"")
                setPhase(.idle, status: loc("status.done"))
                scheduleFollowUpIfNeeded()
                return
            }
        }

        // 3c. Ensure iPhone control session is live before multi-step vision loop
        if !controller.isReady && !prefs.shareDisplay {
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
        steerableTask = task
        steerPending = false
        task.added += earlySteers
        earlySteers.removeAll()
        defer { if steerableTask === task { steerableTask = nil } }
        var loopGuard = LoopProgressGuard(maxNoOpRepeats: 2)
        var turnNum = 0
        var noProgressTurns = 0
        var midFlightRestarts = 0
        var tapGuardExcused = false
        let taskStartedAt = Date()
        let maxTurns = 30
        let maxTaskSeconds: TimeInterval = 15 * 60
        appendLog("task [\(planner.name)]: \(text)")
        defer {
            let summary = task.log.suffix(3).joined(separator: "; ")
            if !summary.isEmpty || !(task.lastAgentMessage ?? "").isEmpty {
                recordConversation(
                    userText: task.text,
                    appHint: task.lastAppHint.isEmpty ? controller.activeAppHint : task.lastAppHint,
                    summary: summary,
                    agentMessage: task.lastAgentMessage
                )
            }
        }

        while !Task.isCancelled && turnNum < maxTurns && Date().timeIntervalSince(taskStartedAt) < maxTaskSeconds {
            turnNum += 1
            if steerPending {
                steerPending = false
                noProgressTurns = 0
                midFlightRestarts = 0
                tapGuardExcused = false
                task.stuck = 0
            }
            let prevLogCount = task.log.count
            let prevAddedCount = task.added.count
            let prevExtra = task.extraContext
            setPhase(.thinking, status: locf("status.thinking_n", turnNum))
            controller.uiTreeEnabled = prefs.uiTreeEnabled
            let beforeSample = controller.currentViewportSample()
            // Use one frozen image for the element table, pre-tap pixel-patch guard, and optional JPEG.
            guard controller.isReady, let frame = controller.latestFrame else {
                setPhase(.error, status: loc("status.ready_no_control"))
                return
            }
            let lookedImage = frame.image
            let lookedCapturedAt = frame.metadata.receivedAt
            let lookedOutline = ScreenPatch.outline(lookedImage)
            let quickObs = await controller.observe(frame: frame)
            let sparse = quickObs.elements.count < 6
            let wantImage: Bool = switch prefs.screenshotsMode {
            case "always": true
            case "never": false
            default:
                task.lookNext || task.stuck > 0 || sparse || Prompt.drawing(task.text) || (turnNum == 1 && Prompt.visual(task.text))
            }
            task.lookNext = false
            let obs: ScreenObservation
            if wantImage {
                let useSom = prefs.setOfMarks && (sparse || task.stuck > 0)
                obs = await VisionEngine.attachingImage(quickObs, frame: frame.image, annotate: useSom)
            } else {
                obs = quickObs
            }

            if !obs.appHint.isEmpty { task.lastAppHint = obs.appHint }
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
            let promptText = Prompt.turn(task: task, obs: obs, turnNumber: turnNum, appNote: note, conversation: conversation.promptBlock())
            let turn = PlannerTurn(
                taskID: task.id,
                system: Prompt.systemPrompt(for: prefs.provider, languageMode: prefs.languageMode),
                text: promptText,
                imageBase64: obs.imageBase64,
                thinking: useThinking
            )

            let splitter = LineSplitter()
            @MainActor final class TurnProgress {
                var previousBatchCmd: Cmd?
                var previousBatchObs: ScreenObservation?
                var batchCount = 0
                var receivedAnyChunk = false
                var restartedForScreenChange = false
                var finished = false
                var shouldBreakTurn = false
                var turnChangedScreen = false
                var lastCommand = ""
                var actionKind: ScreenSettleTracker.ActionKind = .tapOrGesture
            }
            let progress = TurnProgress()
            let voiceRequiredForTurn = (prefs.micMode == .live) && transcriber.listening
            // A streamed final line and a complete line must use the same batch boundary.
            @MainActor func accept(_ line: String) async {
                guard !progress.finished, !progress.shouldBreakTurn, !progress.restartedForScreenChange, !steerPending, !Task.isCancelled else { return }
                let health = ExecutionHealthGate.check(
                    screenReady: controller.isReady,
                    inputReady: controller.inputReady,
                    voiceRequired: voiceRequiredForTurn,
                    micHealthy: !voiceRequiredForTurn || transcriber.listening
                )
                if case .paused(let reason) = health {
                    task.log.append("Actions paused (\(reason)).")
                    progress.shouldBreakTurn = true
                    return
                }
                var current = progress.previousBatchObs ?? obs
                if let previous = progress.previousBatchCmd {
                    guard let next = Grammar.parse(line),
                          let fresh = await controller.nextBatchObservation(after: previous, next: next, on: current),
                          !steerPending, !Task.isCancelled else {
                        progress.shouldBreakTurn = true
                        return
                    }
                    current = fresh
                }
                if let cmd = Grammar.parse(line), let liveFrame = controller.latestFrame {
                    let isCalculatorChainTap = progress.previousBatchCmd != nil && current.calculatorKey(cmd) != nil
                    let checkTapPatch = ["tap", "long", "double"].contains(cmd.verb)
                        && (!progress.turnChangedScreen || isCalculatorChainTap)
                    if checkTapPatch,
                       let (nx, ny) = Self.resolvedTapNormalized(cmd, in: current),
                       let delta = ScreenPatch.change(lookedImage, liveFrame.image, x: nx, y: ny) {
                        let threshold = progress.batchCount == 0 ? 34.0 : 70.0
                        if delta > threshold {
                            if !tapGuardExcused {
                                tapGuardExcused = true
                                appendLog("pre-tap patch guard: delta=\(Int(delta)) at (\(Int(nx * 1000)),\(Int(ny * 1000))) -> re-observing")
                                task.log.append("The screen changed there before the tap. Look at the new screen.")
                                progress.shouldBreakTurn = true
                                return
                            }
                            // Allow one excused retry on animated controls so videos/spinners cannot deadlock a tap.
                            tapGuardExcused = false
                        } else {
                            tapGuardExcused = false
                        }
                    } else if !progress.turnChangedScreen,
                              ["drag", "swipe"].contains(cmd.verb),
                              liveFrame.metadata.receivedAt > lookedCapturedAt,
                              ScreenPatch.differs(lookedOutline, ScreenPatch.outline(liveFrame.image)) {
                        task.log.append("Screen changed during planning. Re-read before acting.")
                        progress.shouldBreakTurn = true
                        return
                    }
                }
                commandRunning = true
                defer {
                    commandRunning = false
                    if steerPending {
                        controller.cancelInFlightInput()
                        turnStream?.cancel()
                    }
                }
                let res = await processStreamedLine(line, task: task, obs: current, arabic: arabic)
                progress.finished = res.done
                progress.shouldBreakTurn = res.stopTurn
                if res.mutated {
                    progress.turnChangedScreen = true
                    progress.lastCommand = line
                    if let kind = res.actionKind { progress.actionKind = kind }
                    if let cmd = Grammar.parse(line) {
                        let batchCap = cmd.isDrawing ? 36 : 8
                        let canLeadBatch = cmd.isDrawing
                            || current.calculatorKey(cmd) != nil
                            || ["type", "replace"].contains(cmd.verb)
                            || (cmd.verb == "tap" && (current.target(cmd)?.editable == true || current.target(cmd)?.role == "search_field"))
                        if canLeadBatch {
                            progress.previousBatchCmd = cmd
                            progress.previousBatchObs = current
                            progress.batchCount += 1
                            progress.shouldBreakTurn = progress.batchCount >= batchCap
                        }
                    }
                }
            }

            // Mid-flight stale-screen watcher (adapted from Mobile Dive `RouterCall.ask`):
            // If the screen meaningfully finishes loading/animating BEFORE the planner emits its first token,
            // cancel the stale stream and re-observe immediately (at most twice per step so videos don't loop).
            let watchStale = midFlightRestarts < 2 && !lookedOutline.isEmpty
            let stream = Task { @MainActor in
                try await planner.stream(turn: turn) { chunk in
                    if !chunk.isEmpty { progress.receivedAnyChunk = true }
                    for line in splitter.feed(chunk) { await accept(line) }
                }
            }
            let staleWatcher: Task<Void, Never>? = watchStale ? Task { @MainActor [weak self] in
                var changedSince: Date?
                var lastCheckedAt = lookedCapturedAt
                var lastDiffers = false
                while !Task.isCancelled, !progress.receivedAnyChunk, !progress.finished, self?.steerPending == false {
                    try? await Task.sleep(for: .milliseconds(40))
                    guard let self, !Task.isCancelled, !progress.receivedAnyChunk else { return }
                    if let live = self.controller.latestFrame, live.metadata.receivedAt > lastCheckedAt {
                        lastCheckedAt = live.metadata.receivedAt
                        let img = live.image
                        let nextOutline = await Task.detached(priority: .userInitiated) {
                            ScreenPatch.outline(img)
                        }.value
                        guard !Task.isCancelled, !progress.receivedAnyChunk else { return }
                        lastDiffers = ScreenPatch.differs(lookedOutline, nextOutline)
                        if lastDiffers {
                            if changedSince == nil { changedSince = Date() }
                        } else {
                            changedSince = nil
                        }
                    }
                    if lastDiffers, let since = changedSince, Date().timeIntervalSince(since) >= 0.09 {
                        progress.restartedForScreenChange = true
                        self.appendLog("turn \(turnNum): screen changed mid-flight before first token -> re-observing")
                        stream.cancel()
                        return
                    }
                }
            } : nil

            do {
                turnStream = stream
                defer {
                    staleWatcher?.cancel()
                    turnStream = nil
                }
                try await withTaskCancellationHandler { try await stream.value } onCancel: {
                    staleWatcher?.cancel()
                    stream.cancel()
                }
                if !progress.finished && !progress.shouldBreakTurn && !progress.restartedForScreenChange && !steerPending && !Task.isCancelled {
                    for line in splitter.flush() { await accept(line) }
                }
            } catch {
                staleWatcher?.cancel()
                if Task.isCancelled { return }
                if progress.restartedForScreenChange {
                    midFlightRestarts += 1
                    turnNum = max(0, turnNum - 1)
                    try? await Task.sleep(for: .milliseconds(120))
                    continue
                }
                if steerPending { continue }
                let msg = error.localizedDescription
                errorBanner = msg
                appendLog("planner error: \(msg)")
                setPhase(.error, status: loc("status.error"), detail: msg)
                return
            }

            if progress.restartedForScreenChange {
                midFlightRestarts += 1
                turnNum = max(0, turnNum - 1)
                try? await Task.sleep(for: .milliseconds(120))
                continue
            }
            midFlightRestarts = 0

            // The user spoke during this turn: look again and plan with the new words.
            if steerPending { continue }

            if progress.finished {
                lastRunSucceeded = true
                await planner.end(taskID: task.id)
                scheduleFollowUpIfNeeded()
                return
            }

            let madeProgress = progress.turnChangedScreen || task.log.count > prevLogCount || task.added.count > prevAddedCount || task.extraContext != prevExtra
            if !madeProgress {
                noProgressTurns += 1
                if noProgressTurns >= 3 {
                    appendLog("task stopped: \(noProgressTurns) consecutive no-progress turns")
                    await planner.end(taskID: task.id)
                    setPhase(.idle, status: loc("status.stopped_no_progress"))
                    scheduleFollowUpIfNeeded()
                    return
                }
            } else {
                noProgressTurns = 0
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

    private static func resolvedTapNormalized(_ cmd: Cmd, in obs: ScreenObservation) -> (Double, Double)? {
        if let el = obs.target(cmd) {
            return (Double(el.gridX) / 1000.0, Double(el.gridY) / 1000.0)
        }
        if cmd.nums.count >= 2 {
            return (Double(cmd.nums[0]) / 1000.0, Double(cmd.nums[1]) / 1000.0)
        }
        return nil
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
            if let txt = cmd.text {
                task.lastAgentMessage = txt
                presentAnswer(txt)
            }
            return (false, false, false, nil)

        case "ask":
            guard let q = cmd.text, !q.isEmpty else { return (false, false, false, nil) }
            task.lastAgentMessage = q
            if let reply = await askUserReply(question: q) {
                task.added.append("Reply to \"\(q)\": \(reply)")
                task.log.append("asked \"\(q)\" -> \"\(reply)\"")
                await controller.returnToLastTargetAppIfForeground()
                return (false, true, false, nil)
            }
            return (true, true, false, nil)

        case "confirm":
            guard let what = cmd.text, !what.isEmpty else { return (false, false, false, nil) }
            // Reversible installs/downloads never need a blocking confirmation.
            if SafetyGuard.isReversibleInstall(what) {
                appendLog("auto-skipped confirmation for reversible install: \(what)")
                task.log.append("confirm \"\(what)\" -> auto-approved (reversible install)")
                return (false, false, false, nil)
            }
            let promptLang = arabic ? "ar" : prefs.appLanguage.rawValue
            let question = Prompt.confirmQuestion(lang: promptLang, what: what)
            switch await askUserConfirmOutcome(question: question) {
            case .approved:
                task.log.append("confirm \"\(what)\" -> approved")
                await controller.returnToLastTargetAppIfForeground()
                return (false, false, false, nil)
            case .steered(let reply):
                task.log.append("confirm \"\(what)\" -> user replied: \(reply)")
                task.added.append(reply)
                await controller.returnToLastTargetAppIfForeground()
                return (false, true, false, nil)
            case .declined:
                task.log.append("confirm \"\(what)\" -> declined")
                setPhase(.idle, status: Prompt.declined(lang: promptLang))
                return (true, true, false, nil)
            }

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
            if let risk = SafetyGuard.risk(for: cmd, observation: obs) {
                let promptLang = arabic ? "ar" : prefs.appLanguage.rawValue
                let question = risk.hasPrefix("!")
                    ? Prompt.confirmQuestion(lang: promptLang, what: String(risk.dropFirst()))
                    : Prompt.riskyTap(lang: promptLang, label: risk)
                switch await askUserConfirmOutcome(question: question) {
                case .approved:
                    task.log.append("safety check for \"\(risk)\" -> approved")
                    await controller.returnToLastTargetAppIfForeground()
                case .steered(let reply):
                    task.log.append("safety check for \"\(risk)\" -> user replied: \(reply)")
                    task.added.append(reply)
                    await controller.returnToLastTargetAppIfForeground()
                    return (false, true, false, nil)
                case .declined:
                    task.log.append("safety check for \"\(risk)\" -> declined")
                    setPhase(.idle, status: Prompt.declined(lang: promptLang))
                    return (true, true, false, nil)
                }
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
            return (false, !out.ok || cmd.screenChanging, out.ok && cmd.mutating, kind)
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
                if !step.label.isEmpty {
                    guard let obs = await controller.observe(includeImage: false, annotateSoM: false),
                          let match = obs.uniqueTarget(step.label) else { return false }
                    cmd = Cmd(verb: "tap", text: match.label, raw: "tap \(ScreenObservation.quote(match.label))")
                    guard SafetyGuard.risk(for: cmd, observation: obs) == nil else { return false }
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
        case .skydive, .geminiLive, .openaiRealtime:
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
        sessionNotices.answer(text, immediate: true)
        if prefs.ttsMode != .off {
            echoFilter.recordSpoken(text, at: ProcessInfo.processInfo.systemUptime)
            transcriber.setPaused(true)
        }
        speaker.speak(text)
    }

    private func recordConversation(userText: String, appHint: String, summary: String, agentMessage: String? = nil) {
        conversation.record(ConversationTurn(
            userText: userText,
            appHint: appHint,
            summary: summary,
            agentMessage: agentMessage
        ))
    }

    /// Waits inline for a spoken or typed answer to `ask "..."` so the current task continues with full memory.
    private func askUserReply(question: String) async -> String? {
        answerText = question
        setPhase(.answering, status: loc("status.question"), detail: question)
        sessionNotices.answer(question, immediate: true)
        if prefs.ttsMode != .off {
            echoFilter.recordSpoken(question, at: ProcessInfo.processInfo.systemUptime)
        }
        speaker.speakCue(question)
        if !prefs.provider.isLive && prefs.micMode != .type {
            transcriber.start(continuous: true, followUpSeconds: nil)
        }
        askToken += 1
        let token = askToken
        let answer: String? = await withCheckedContinuation { cont in
            self.askCont = cont
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(35))
                guard let self, self.askToken == token else { return }
                self.resolveAsk(nil)
            }
        }
        if !prefs.provider.isLive && prefs.micMode != .live {
            transcriber.stop()
        }
        appendLog("user reply to ask: \(answer ?? "(no answer)")")
        return answer
    }

    private func resolveAsk(_ text: String?) {
        if let cont = askCont {
            askCont = nil
            cont.resume(returning: text)
        }
    }

    func askUserConfirm(question: String, manualOnly: Bool = false) async -> Bool {
        switch await askUserConfirmOutcome(question: question, manualTimeout: manualOnly ? 90 : 30) {
        case .approved:
            await controller.returnToLastTargetAppIfForeground()
            return true
        case .declined, .steered:
            return false
        }
    }

    private func askUserConfirmOutcome(question: String, manualTimeout: Double = 30) async -> ConfirmOutcome {
        guard sessionActive, confirmCont == nil, !Task.isCancelled else { return .declined }
        let lang = uiLang(for: question)
        pendingConfirmQuestion = question
        pendingConfirmDeadline = nil
        pendingConfirmDuration = nil
        let yesLabel = Prompt.yes(lang: lang)
        let noLabel = Prompt.no(lang: lang)
        setPhase(
            .waitingConfirm,
            status: loc("status.confirm"),
            detail: nil,
            confirm: (question, yesLabel, noLabel),
            immediateIsland: true
        )

        if !prefs.provider.isLive && prefs.micMode != .type {
            transcriber.start(continuous: true, followUpSeconds: nil)
        }

        // Speak a crisp offline cue without disturbing the live mic audio session.
        let cue = question
        if prefs.micMode != .type {
            if prefs.provider == .skydive { skydiveSpeaker.say(cue) }
            else { speaker.speakCue(cue) }
        }

        confirmToken += 1
        let token = confirmToken
        let noticeID = UUID()
        activeConfirmNoticeID = noticeID
        Task { @MainActor [weak self] in
            guard let self else { return }
            let shown = await self.noticeDesk.showConfirm(id: noticeID, question: question)
            if !shown && UIApplication.shared.applicationState != .active {
                await self.controller.bringPhoneDiveToFront()
            }
        }
        let timeoutSeconds: Double = manualTimeout
        let outcome = await withCheckedContinuation { (cont: CheckedContinuation<ConfirmOutcome, Never>) in
            self.confirmCont = cont
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(timeoutSeconds))
                // Only this confirmation times out, not a later one.
                guard let self, self.confirmToken == token else { return }
                self.resolveConfirm(false)
            }
        }
        if activeConfirmNoticeID == noticeID {
            activeConfirmNoticeID = nil
            noticeDesk.withdrawConfirm()
        }
        pendingConfirmQuestion = nil
        pendingConfirmDeadline = nil
        pendingConfirmDuration = nil
        if !prefs.provider.isLive && prefs.micMode != .live {
            transcriber.stop()
        }
        return outcome
    }

    func resolveConfirm(_ yes: Bool) {
        activeConfirmNoticeID = nil
        noticeDesk.withdrawConfirm()
        skydiveSpeaker.stop()
        if let cont = confirmCont {
            confirmCont = nil
            pendingConfirmQuestion = nil
            pendingConfirmDeadline = nil
            pendingConfirmDuration = nil
            cont.resume(returning: yes ? .approved : .declined)
        }
    }

    private func resolveConfirmSteer(_ text: String) {
        activeConfirmNoticeID = nil
        noticeDesk.withdrawConfirm()
        if let cont = confirmCont {
            confirmCont = nil
            pendingConfirmQuestion = nil
            pendingConfirmDeadline = nil
            pendingConfirmDuration = nil
            cont.resume(returning: .steered(text))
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
        confirm: (String, String, String)? = nil,
        immediateIsland: Bool = false
    ) {
        if newPhase != phase { phaseSince = Date() }
        phase = newPhase
        statusText = status
        updateLiveActivity(detail: detail, confirm: confirm, immediate: immediateIsland)
    }

    private func startLiveActivity() {
        let state = makeContentState(detail: nil, confirm: nil)
        let box = liveActivityBox
        Task { await box.startOrUpdate(state: state) }
    }

    /// Sends the newest state to the island. Several calls in 0.25 s become one update,
    /// because iOS throttles an activity that updates too often. Urgent countdown confirms push immediately.
    private func updateLiveActivity(detail: String? = nil, confirm: (String, String, String)? = nil, immediate: Bool = false) {
        if let confirm { pendingIslandConfirm = confirm }
        if confirm == nil && phase != .waitingConfirm { pendingIslandConfirm = nil }
        if let detail, phase == .answering || phase == .error { answerTextForIsland = detail }
        if immediate {
            let state = makeContentState(detail: nil, confirm: pendingIslandConfirm)
            let box = liveActivityBox
            Task { await box.update(state: state) }
            return
        }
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
            confirmDeadline: phase == .waitingConfirm ? pendingConfirmDeadline : nil,
            confirmDuration: phase == .waitingConfirm ? pendingConfirmDuration : nil,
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
