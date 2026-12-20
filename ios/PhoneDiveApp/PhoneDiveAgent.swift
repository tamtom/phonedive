@preconcurrency import ActivityKit
import Foundation
import Observation
import UIKit

/// Master PhoneDive iOS coordinator uniting all 5 AI providers, voice I/O, on-device vision/HID,
/// Dynamic Island Live Activity, LocalTools, Teleportation, Skill Macros, and Safety Guard.
@MainActor
@Observable
final class PhoneDiveAgent {
    var prefs: PhoneDivePrefs
    let controller = PhoneController()
    let memory = MemoryStore()
    let chatGptAuth: ChatGptAuth
    let transcriber: SpeechTranscriber
    let speaker: SpeechSpeaker

    private(set) var sessionActive = false
    private(set) var phase: PhoneDiveAttributes.ContentState.Phase = .idle
    private(set) var statusText = "Ready"
    private(set) var liveTranscript = ""
    private(set) var answerText: String?
    private(set) var errorBanner: String?
    private(set) var micLevel: Float = 0
    private(set) var pendingConfirmQuestion: String?
    private(set) var logs: [String] = []
    private(set) var lastTaskText = ""

    @ObservationIgnored private var liveClient: GeminiLiveClient?
    @ObservationIgnored private var runTask: Task<Void, Never>?
    @ObservationIgnored private var confirmCont: CheckedContinuation<Bool, Never>?
    @ObservationIgnored private let liveActivityBox = LiveActivityBox()
    @ObservationIgnored private var earlyOpenedBundle: String?
    @ObservationIgnored private var followUpTask: Task<Void, Never>?

    init() {
        let p = PhoneDivePrefs()
        self.prefs = p
        self.chatGptAuth = ChatGptAuth(prefs: p)
        self.transcriber = SpeechTranscriber(prefs: p)
        self.speaker = SpeechSpeaker(prefs: p)
        wireCallbacks()
    }

    private func wireCallbacks() {
        transcriber.onPartial = { [weak self] text in
            guard let self else { return }
            self.liveTranscript = text
            self.updateLiveActivity(detail: text)
            // Early-open: "Open YouTube and ..." opens YouTube while the user is still speaking!
            if self.earlyOpenedBundle == nil, let bundle = Teleport.matchEarlyOpen(text), self.controller.launcher.isAvailable {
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
        transcriber.onError = { [weak self] msg in
            guard let self else { return }
            self.errorBanner = msg
            self.appendLog("stt error: \(msg)")
        }
    }

    func boot() async {
        // Clear any orphaned Live Activities left over from an earlier termination.
        let box = liveActivityBox
        await box.clearAll()
        await controller.prepare(useEmbeddedTunnel: prefs.useEmbeddedTunnel, peerIP: prefs.vpnPeerIP)
    }

    // MARK: - Session Lifecycle

    func startSession(listenNow: Bool = true) async {
        errorBanner = nil
        if !controller.hasSession {
            setPhase(.thinking, status: "Connecting to iPhone…")
            let connected = await controller.connect()
            if !connected {
                appendLog("control not connected yet: \(controller.lastError ?? "unpaired")")
            }
        }
        sessionActive = true
        startLiveActivity()

        if prefs.provider == .geminiLive {
            setupLiveClient()
            liveClient?.start()
            if listenNow && prefs.micMode != .type {
                liveClient?.setMicActive(true)
            }
        } else {
            if listenNow && prefs.micMode != .type {
                startListeningTurn()
            } else {
                setPhase(.idle, status: "Ready")
            }
        }
        appendLog("session started (\(prefs.provider.displayName))")
    }

    func stopSession() async {
        sessionActive = false
        runTask?.cancel(); runTask = nil
        followUpTask?.cancel(); followUpTask = nil
        transcriber.stop()
        speaker.stop()
        liveClient?.close(); liveClient = nil
        resolveConfirm(false)
        setPhase(.idle, status: "Stopped")
        endLiveActivity()
        appendLog("session stopped")
    }

    func toggleMic() {
        if !sessionActive {
            Task { await startSession(listenNow: true) }
            return
        }
        if prefs.provider == .geminiLive {
            if let lc = liveClient {
                lc.setMicActive(!lc.micStreaming)
            } else {
                setupLiveClient()
                liveClient?.setMicActive(true)
            }
        } else {
            if transcriber.listening {
                transcriber.stop()
                setPhase(.idle, status: "Ready")
            } else {
                startListeningTurn()
            }
        }
    }

    private func startListeningTurn() {
        followUpTask?.cancel()
        speaker.stop()
        earlyOpenedBundle = nil
        setPhase(.listening, status: "Listening…")
        transcriber.start()
    }

    private func setupLiveClient() {
        liveClient?.close()
        let lc = GeminiLiveClient(prefs: prefs, controller: controller)
        lc.onPhase = { [weak self] p, s in self?.setPhase(p, status: s) }
        lc.onUserTranscript = { [weak self] t in
            self?.liveTranscript = t
            self?.updateLiveActivity(detail: t)
        }
        lc.onAgentTranscript = { [weak self] t in
            self?.answerText = t
            self?.setPhase(.answering, status: "Reply", detail: t)
        }
        lc.onRms = { [weak self] r in self?.micLevel = r }
        lc.onMicSleep = { [weak self] in self?.setPhase(.idle, status: "Sleeping") }
        lc.onError = { [weak self] e in
            self?.errorBanner = e
            self?.setPhase(.error, status: "Error", detail: e)
        }
        lc.onLog = { [weak self] l in self?.appendLog(l) }
        lc.onConfirmRequest = { [weak self] q in
            guard let self else { return false }
            return await self.askUserConfirm(question: q)
        }
        lc.onConfirmSpoken = { [weak self] yes in
            self?.resolveConfirm(yes)
        }
        controller.onNewFrame = { [weak lc] _ in lc?.pushScreenIfChanged() }
        liveClient = lc
    }

    // MARK: - Handling Any Spoken or Typed Request

    func handle(_ rawText: String) {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        liveTranscript = text
        lastTaskText = text
        errorBanner = nil

        if Words.isStop(text) {
            runTask?.cancel(); runTask = nil
            speaker.stop()
            resolveConfirm(false)
            setPhase(.idle, status: Prompt.stopped(arabic: Words.hasArabic(text)))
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
            return
        }

        // 2. Gemini Live active session -> route directly into live session
        if prefs.provider == .geminiLive {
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
            if !self.sessionActive {
                self.sessionActive = true
                self.startLiveActivity()
            }
            await self.runTurnBasedTask(text)
        }
    }

    private func runTurnBasedTask(_ text: String) async {
        let arabic = Words.hasArabic(text)

        // 3a. Instant bilingual Teleportation (0 LLM calls!)
        if prefs.teleportEnabled, let match = Teleport.matchInstant(text), let cmd = Grammar.parse(match.cmdLine) {
            setPhase(.acting, status: "Teleporting…", detail: match.cmdLine)
            let out = await controller.execute(cmd, observation: nil)
            appendLog("teleport: \(cmd.raw) -> \(out.note)")
            if out.ok && match.completesTask {
                setPhase(.idle, status: "Done")
                scheduleFollowUpIfNeeded()
                return
            }
        }

        // 3b. Learned Skill Macro replay (0 LLM calls!)
        if prefs.macroReplayEnabled, let macro = memory.matchMacro(text) {
            setPhase(.acting, status: "Replaying \(macro.name)…")
            appendLog("macro replay: \(macro.name) (\(macro.steps.count) steps)")
            if await replayMacro(macro) {
                memory.bumpRuns(id: macro.id)
                setPhase(.idle, status: "Done")
                scheduleFollowUpIfNeeded()
                return
            }
        }

        // 3c. Ensure iPhone control session is live before multi-step vision loop
        if !controller.hasSession {
            _ = await controller.connect()
        }

        guard let planner = makePlanner() else {
            let msg = "Configure your \(prefs.provider.displayName) credentials in Settings first."
            errorBanner = msg
            setPhase(.error, status: "Missing key", detail: msg)
            return
        }

        let task = AgentTask(text: text)
        appendLog("task [\(planner.name)]: \(text)")

        for turnNum in 1...18 {
            if Task.isCancelled { return }
            setPhase(.thinking, status: "Thinking (\(turnNum))…")
            let obs = await controller.observe(
                includeImage: true,
                maxDim: 960,
                quality: 0.78,
                annotateSoM: prefs.setOfMarks
            ) ?? ScreenObservation(width: 1000, height: 2000, appHint: controller.activeAppHint, elements: [], fingerprint: 0, imageBase64: nil, somAnnotated: false)

            let note = memory.noteFor(appName: obs.appHint)
            let promptText = Prompt.turn(task: task, obs: obs, turnNumber: turnNum, appNote: note)
            let turn = PlannerTurn(taskID: task.id, system: Prompt.system, text: promptText, imageBase64: obs.imageBase64)

            let splitter = LineSplitter()
            @MainActor final class TurnProgress {
                var finished = false
                var shouldBreakTurn = false
                var turnChangedScreen = false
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
                        if res.mutated { progress.turnChangedScreen = true }
                    }
                }
                if !progress.finished && !progress.shouldBreakTurn && !Task.isCancelled {
                    for line in splitter.flush() {
                        let res = await processStreamedLine(line, task: task, obs: obs, arabic: arabic)
                        if res.done { progress.finished = true; break }
                        if res.mutated { progress.turnChangedScreen = true }
                    }
                }
            } catch {
                if Task.isCancelled { return }
                let msg = error.localizedDescription
                errorBanner = msg
                appendLog("planner error: \(msg)")
                setPhase(.error, status: "Error", detail: msg)
                return
            }

            if progress.finished {
                await planner.end(taskID: task.id)
                scheduleFollowUpIfNeeded()
                return
            }

            if progress.turnChangedScreen {
                await controller.waitForFreshFrame(timeoutMs: 1100)
                if let after = await controller.observe(includeImage: false, annotateSoM: false) {
                    task.stuck = (after.fingerprint == obs.fingerprint) ? task.stuck + 1 : 0
                }
            }
        }

        await planner.end(taskID: task.id)
        setPhase(.idle, status: "Stopped (max turns)")
    }

    private func processStreamedLine(_ line: String, task: AgentTask, obs: ScreenObservation, arabic: Bool) async -> (done: Bool, stopTurn: Bool, mutated: Bool) {
        guard let cmd = Grammar.parse(line) else { return (false, false, false) }
        appendLog("cmd: \(cmd.raw)")

        switch cmd.verb {
        case "ignore":
            setPhase(.idle, status: "Ignored")
            return (true, true, false)

        case "done":
            if phase != .answering {
                setPhase(.idle, status: "Done")
            }
            return (true, true, false)

        case "answer":
            if let txt = cmd.text { presentAnswer(txt) }
            return (false, false, false)

        case "ask":
            if let q = cmd.text {
                answerText = q
                setPhase(.answering, status: "Question", detail: q)
                speaker.speak(q)
                scheduleFollowUpIfNeeded(forceListen: true)
            }
            return (true, true, false)

        case "look":
            task.lookNext = true
            return (false, true, false)

        case "read_clip", "read_notifs":
            task.extraContext = prefs.phoneBrainEnabled ? PhoneBrain.readClipboard() : "Phone Brain is disabled."
            return (false, true, false)

        case "note":
            if let n = cmd.text { task.notes.append(n) }
            return (false, false, false)

        default:
            // Loop breaker
            let dedupKey = "\(obs.fingerprint)|\(cmd.raw)"
            if cmd.mutating && task.attempted.contains(dedupKey) {
                task.log.append("\(cmd.raw) -> skipped (already tried on this screen)")
                return (false, true, false)
            }
            if cmd.mutating { task.attempted.insert(dedupKey) }

            // Safety confirmation gate
            if !task.approved, let risk = SafetyGuard.risk(for: cmd, observation: obs) {
                let question = risk.hasPrefix("!")
                    ? Prompt.confirmQuestion(arabic: arabic, what: String(risk.dropFirst()))
                    : Prompt.riskyTap(arabic: arabic, label: risk)
                let ok = await askUserConfirm(question: question)
                if !ok {
                    setPhase(.idle, status: Prompt.declined(arabic: arabic))
                    return (true, true, false)
                }
                task.approved = true
            }

            setPhase(.acting, status: "Acting…", detail: cmd.raw)
            let out = await controller.execute(cmd, observation: obs)
            task.log.append("\(cmd.raw) -> \(out.note)")
            if out.ok {
                recordTraceStep(cmd: cmd, obs: obs, task: task)
            }
            return (false, cmd.screenChanging, cmd.mutating)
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
            let out = await controller.execute(cmd, observation: nil)
            if !out.ok { return false }
            await controller.waitForFreshFrame(timeoutMs: 800)
        }
        return true
    }

    func saveLastTaskAsMacro(name: String, trigger: String, steps: [MacroStep]) {
        memory.saveMacro(SkillMacro(name: name, trigger: trigger, steps: steps, taughtByUser: true))
    }

    private func makePlanner() -> (any Planner)? {
        switch prefs.provider {
        case .chatgpt:
            guard prefs.chatGptSignedIn else { return nil }
            return ChatGptPlanner(auth: chatGptAuth, model: prefs.chatGptModel)
        case .deepseek:
            guard !prefs.deepseekKey.isEmpty else { return nil }
            return DeepSeekPlanner(apiKey: prefs.deepseekKey, model: prefs.deepseekModel)
        case .geminiFlash:
            guard !prefs.geminiKey.isEmpty else { return nil }
            return GeminiFlashPlanner(apiKey: prefs.geminiKey, model: prefs.geminiFlashModel)
        case .claude:
            return ClaudeBridgePlanner(baseURL: prefs.bridgeUrl, model: prefs.claudeModel, effort: prefs.claudeEffort)
        case .geminiLive:
            return nil
        }
    }

    // MARK: - Answer, Confirm, Follow-up

    func presentAnswer(_ text: String) {
        answerText = text
        setPhase(.answering, status: "Answer", detail: text)
        speaker.speak(text)
    }

    func askUserConfirm(question: String) async -> Bool {
        let arabic = Words.hasArabic(question)
        pendingConfirmQuestion = question
        setPhase(.waitingConfirm, status: "Confirm", detail: nil, confirm: (question, Prompt.yes(arabic: arabic), Prompt.no(arabic: arabic)))
        let result = await withCheckedContinuation { cont in
            self.confirmCont = cont
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(30))
                self?.resolveConfirm(false)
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
        guard sessionActive else { return }
        if prefs.micMode == .live || forceListen {
            followUpTask?.cancel()
            followUpTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(350))
                guard let self, self.sessionActive, !self.speaker.speaking else { return }
                self.startListeningTurn()
            }
        }
    }

    // MARK: - Deep Links (Dynamic Island / Shortcuts)

    func handleDeepLink(_ url: URL) {
        guard url.scheme == "phonedive" else { return }
        switch url.host {
        case "confirm-yes": resolveConfirm(true)
        case "confirm-no": resolveConfirm(false)
        case "listen": toggleMic()
        case "stop": Task { await stopSession() }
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
        phase = newPhase
        statusText = status
        updateLiveActivity(detail: detail, confirm: confirm)
    }

    private func startLiveActivity() {
        let state = makeContentState(detail: nil, confirm: nil)
        let box = liveActivityBox
        Task { await box.startOrUpdate(state: state) }
    }

    private func updateLiveActivity(detail: String? = nil, confirm: (String, String, String)? = nil) {
        let state = makeContentState(detail: detail, confirm: confirm)
        let box = liveActivityBox
        Task { await box.update(state: state) }
    }

    private func endLiveActivity() {
        let finalState = makeContentState(detail: nil, confirm: nil)
        let box = liveActivityBox
        Task { await box.end(state: finalState) }
    }

    private func makeContentState(detail: String?, confirm: (String, String, String)?) -> PhoneDiveAttributes.ContentState {
        let micOn = (prefs.provider == .geminiLive ? (liveClient?.micStreaming ?? false) : transcriber.listening)
        return PhoneDiveAttributes.ContentState(
            phase: phase,
            providerLabel: prefs.provider.displayName,
            statusText: statusText,
            detailText: detail ?? answerText,
            confirmQuestion: confirm?.0,
            confirmYesLabel: confirm?.1,
            confirmNoLabel: confirm?.2,
            micActive: micOn
        )
    }

    func appendLog(_ line: String) {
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
        guard let existing = activity else { return }
        await existing.update(ActivityContent(state: state, staleDate: nil))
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
