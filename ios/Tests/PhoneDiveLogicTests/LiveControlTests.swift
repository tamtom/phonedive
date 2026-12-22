import Foundation
import Testing
@testable import PhoneDiveLogic

@Suite("Live control regression replay")
struct LiveControlTests {
    private func screen(_ labels: [String], app: String = "Calculator", moved: Int? = nil,
                        disabled: Int? = nil, native: Bool = true) -> ScreenObservation {
        let elements = labels.enumerated().map { index, label in
            ScreenElement(id: index + 1, label: label, gridX: 300,
                gridY: (index + 1) * 14 + 70 + (moved == index + 1 ? 40 : 0),
                box: CGRect(x: 0.21, y: 0.15, width: 0.18, height: 0.03),
                role: "button", clickable: true, enabled: disabled != index + 1,
                flags: ["enabled"], source: native ? .axTree : .ocr)
        }
        return ScreenObservation(width: 1290, height: 2796, appHint: app, elements: elements,
            fingerprint: 1, imageBase64: nil, somAnnotated: false, hasNativeUITree: native)
    }

    @Test func targetSelection() throws {
        #expect(screen(["Play", "Play"]).uniqueTarget("Play") == nil)
        #expect(screen(["Playlists", "Play Next"]).uniqueTarget("Play") == nil)
        #expect(screen(["Play"], disabled: 1).uniqueTarget("Play") == nil)
        #expect(screen(["Play"]).uniqueTarget(" play ")?.id == 1)
        #expect(screen(["+", "−", "="]).uniqueTarget("−")?.id == 2)
        let mismatch = try #require(Grammar.parse("tap #1 \"Pause\""))
        #expect(screen(["Play"]).target(mismatch) == nil)
        #expect(Grammar.parse("tap 1140 1700") == nil)
        #expect(Grammar.parse("double -2 12") == nil)
        #expect(Grammar.parse("swipe 500 700 500 200 1300")?.screenChanging == true)
        #expect(Grammar.parse("scroll down")?.screenChanging == true)
    }

    @Test func keypadBatch() throws {
        let keys = ["1","2","3","4","5","6","7","8","9","0","−","+","×","÷",".","="]
        let original = screen(keys)
        let cmds = ["tap #7","tap #12","tap #5","tap #16"].compactMap(Grammar.parse)
        #expect(cmds.count == 4)
        let pairs = zip(cmds, cmds.dropFirst())
        #expect(pairs.filter { original.allowsKeyPair($0, $1, fresh: screen(keys)) }.count == 3)
        for changed in [screen(keys, app: "Notes"), screen(keys, moved: 12), screen(keys, disabled: 12),
                        screen(keys + ["Dismiss"]), screen(keys, native: false)] {
            #expect(!original.allowsKeyPair(cmds[0], cmds[1], fresh: changed))
        }
        let coords = try #require(Grammar.parse("tap 300 700"))
        #expect(!original.allowsKeyPair(cmds[0], coords, fresh: original))
        #expect(!original.sameTarget(77, as: original))
    }

    @Test func completeTable() {
        let table = screen((1...60).map { "Sample item number \($0)" }).describe()
        #expect(table.count > 2200)
        #expect(table.split(separator: "\n").count == 60)
        #expect(table.hasSuffix("#60 button \"Sample item number 60\" (300,910) [enabled]"))
    }

    @Test func reasoningLifecycle() {
        #expect(LiveReasoning.level(model: "unknown", preference: "LOW") == "MINIMAL")
        #expect(LiveReasoning.level(model: "gemini-live-1", preference: "MEDIUM") == "MEDIUM")
        #expect(LiveReasoning.finished(level: "MINIMAL", status: nil, turnComplete: true))
        #expect(!LiveReasoning.finished(level: "LOW", status: "IN_PROGRESS", turnComplete: true))
        #expect(LiveReasoning.finished(level: "LOW", status: "IDLE", turnComplete: false))
        let prompt = ModelPrompts.systemPrompt(for: .geminiLive, languageMode: "auto")
        #expect(prompt.contains("mixed-language"))
        #expect(!prompt.contains("NO MIXING"))
        let rtPrompt = ModelPrompts.systemPrompt(for: .openaiRealtime, languageMode: "en")
        #expect(!rtPrompt.contains("Never refuse by saying you cannot control a phone"))
    }

    @Test func uiTreePrioritizerKeepsFocusedFieldsAndBottomControlsUnderDenseLimit() {
        var dense: [ScreenElement] = []
        // 95 passive middle text rows that would normally push out bottom actions at a raw prefix(75) cap
        for i in 1...95 {
            dense.append(ScreenElement(
                id: i, label: "Row \(i)", gridX: 400, gridY: 200 + (i * 5),
                box: CGRect(x: 0.1, y: 0.2 + Double(i) * 0.005, width: 0.8, height: 0.01),
                role: "text", clickable: false, enabled: true, source: .axTree
            ))
        }
        // Bottom Send button & focused search field at indices 96 and 97
        dense.append(ScreenElement(
            id: 96, label: "Search", gridX: 500, gridY: 120,
            box: CGRect(x: 0.1, y: 0.10, width: 0.8, height: 0.04),
            role: "search_field", clickable: true, editable: true, enabled: true, focused: true, source: .axTree
        ))
        dense.append(ScreenElement(
            id: 97, label: "Send", gridX: 900, gridY: 920,
            box: CGRect(x: 0.85, y: 0.90, width: 0.12, height: 0.05),
            role: "button", clickable: true, enabled: true, source: .axTree
        ))
        let chosen = UITreePrioritizer.select(dense, budget: 40)
        #expect(chosen.count == 40)
        #expect(chosen.contains { $0.label == "Search" })
        #expect(chosen.contains { $0.label == "Send" })
    }

    @Test func targetResolverRejectsAmbiguousContactsAndPicksUniqueExact() {
        let contacts = ["Ahmad Ali", "Ahmad Hasan", "Omar Tamimi"]
        let amb = TargetResolver.resolve(query: "Ahmad", in: contacts, label: { $0 })
        if case .ambiguous(let matches) = amb {
            #expect(matches.count == 2)
        } else {
            Issue.record("Expected ambiguous match for two Ahmads")
        }
        let uniq = TargetResolver.resolve(query: "Omar", in: contacts, label: { $0 })
        if case .unique(let hit) = uniq {
            #expect(hit == "Omar Tamimi")
        } else {
            Issue.record("Expected unique match for Omar")
        }
    }

    @Test func batchPolicyExtendsBeyondCalculatorToFormsAndDrawing() throws {
        let field = ScreenElement(
            id: 1, label: "To", gridX: 500, gridY: 200,
            box: CGRect(x: 0.1, y: 0.18, width: 0.8, height: 0.05),
            role: "text_field", clickable: true, editable: true, enabled: true, source: .axTree
        )
        let field2 = ScreenElement(
            id: 2, label: "Subject", gridX: 500, gridY: 320,
            box: CGRect(x: 0.1, y: 0.30, width: 0.8, height: 0.05),
            role: "text_field", clickable: true, editable: true, enabled: true, source: .axTree
        )
        let before = ScreenObservation(width: 1290, height: 2796, appHint: "Mail", elements: [field, field2],
            fingerprint: 10, imageBase64: nil, somAnnotated: false, hasNativeUITree: true, keyboard: false, screenRevision: 1)
        let afterFocus = ScreenObservation(width: 1290, height: 2796, appHint: "Mail", elements: [field, field2],
            fingerprint: 11, imageBase64: nil, somAnnotated: false, hasNativeUITree: true, keyboard: true, screenRevision: 2)
        let tapField1 = try #require(Grammar.parse("tap #1"))
        let typeText = try #require(Grammar.parse("type \"hello\""))
        let tapField2 = try #require(Grammar.parse("tap #2"))
        let pressEnter = try #require(Grammar.parse("enter"))
        #expect(BatchPolicy.canContinue(after: tapField1, next: typeText, before: before, fresh: afterFocus))
        #expect(BatchPolicy.canContinue(after: typeText, next: pressEnter, before: afterFocus, fresh: afterFocus))
        #expect(BatchPolicy.canContinue(after: typeText, next: tapField2, before: afterFocus, fresh: afterFocus))

        let switchedApp = ScreenObservation(width: 1290, height: 2796, appHint: "Safari", elements: [],
            fingerprint: 12, imageBase64: nil, somAnnotated: false, hasNativeUITree: true, keyboard: false, screenRevision: 3)
        #expect(!BatchPolicy.canContinue(after: tapField1, next: typeText, before: before, fresh: switchedApp))
    }

    @Test func outcomeVerifierSuggestsSingleRetryOnUnchangedTap() throws {
        let btn = ScreenElement(
            id: 1, label: "Next", gridX: 500, gridY: 700,
            box: CGRect(x: 0.3, y: 0.68, width: 0.4, height: 0.05),
            role: "button", clickable: true, enabled: true, source: .axTree
        )
        let obs = ScreenObservation(width: 1290, height: 2796, appHint: "Settings", elements: [btn],
            fingerprint: 42, imageBase64: nil, somAnnotated: false, hasNativeUITree: true, screenRevision: 5)
        let tap = try #require(Grammar.parse("tap #1"))
        let check = ActionOutcomeVerifier.verify(cmd: tap, before: obs, after: obs, visuallyChanged: false, allowRetry: true)
        #expect(check == .retryTarget(btn))
        let changed = ActionOutcomeVerifier.verify(cmd: tap, before: obs, after: obs, visuallyChanged: true, allowRetry: true)
        if case .verified = changed {} else { Issue.record("Expected verified when visually changed") }
    }

    @Test func liveQuestionDetectorAndExecutionHealthGate() {
        #expect(LiveQuestionDetector.isClarifyingQuestion("Which Ahmad do you mean"))
        #expect(LiveQuestionDetector.isClarifyingQuestion("أي أحمد تقصد"))
        #expect(LiveQuestionDetector.isClarifyingQuestion("Send it now?"))
        #expect(!LiveQuestionDetector.isClarifyingQuestion("Opened Notes."))

        #expect(ExecutionHealthGate.check(screenReady: true, inputReady: true, voiceRequired: false, micHealthy: false) == .ready)
        #expect(!ExecutionHealthGate.check(screenReady: true, inputReady: true, voiceRequired: true, micHealthy: false).isReady)
        #expect(!ExecutionHealthGate.check(screenReady: false, inputReady: true, voiceRequired: false, micHealthy: true).isReady)
    }

    @Test @MainActor func sessionNoticesCoalescesDeduplicatesAndRateLimitsIssues() async {
        var events: [SessionNotices.Event] = []
        var fakeNow: TimeInterval = 100
        let notices = SessionNotices(
            delay: .milliseconds(40),
            retryDelay: .milliseconds(80),
            issueCooldownSeconds: 60,
            now: { fakeNow },
            post: { events.append($0) }
        )

        // Streaming answer fragments coalesce into one notification.
        notices.answer("Which Ahmad")
        notices.answer("Which Ahmad do you mean?")
        try? await Task.sleep(for: .milliseconds(80))
        #expect(events == [.answer(text: "Which Ahmad do you mean?", isQuestion: true)])

        // Duplicate answer is suppressed; Arabic question flushes immediately when requested.
        notices.answer("Which Ahmad do you mean?", immediate: true)
        #expect(events.count == 1)
        notices.answer("أي أحمد تقصد؟", immediate: true)
        #expect(events.last == .answer(text: "أي أحمد تقصد؟", isQuestion: true))

        // Issue notices respect the 60s cooldown until recovered + elapsed.
        notices.issue("Connection dropped")
        notices.issue("Connection dropped again")
        #expect(events.filter { if case .issue = $0 { return true }; return false }.count == 1)

        notices.recovered()
        fakeNow += 61
        notices.issue("Still offline")
        #expect(events.last == .issue("Still offline"))

        notices.finish("Session ended")
        #expect(events.last == .issue("Session ended"))
    }
}
