import AppIntents
import Foundation
import Observation

/// Bridges Siri, Apple Shortcuts, and the iPhone 16 Pro Max Action Button directly into PhoneDive.
@MainActor
@Observable
final class PhoneDiveIntentBridge {
    static let shared = PhoneDiveIntentBridge()
    private(set) var pendingStartAt: Date?
    private(set) var pendingQuery: String?

    func requestStart() {
        pendingStartAt = Date()
    }

    func requestQuery(_ query: String) {
        pendingQuery = query
        pendingStartAt = Date()
    }

    func consumeStart() -> Bool {
        guard let t = pendingStartAt else { return false }
        pendingStartAt = nil
        return Date().timeIntervalSince(t) <= 10
    }

    func consumeQuery() -> String? {
        defer { pendingQuery = nil }
        return pendingQuery
    }
}

struct StartPhoneDiveIntent: AudioRecordingIntent, AudioPlaybackIntent, LiveActivityIntent {
    static let title = LocalizedStringResource("intent.start.title", defaultValue: "Start PhoneDive")
    static let description = IntentDescription(
        LocalizedStringResource("intent.start.description", defaultValue: "Open PhoneDive and start voice control. Run again during a session to stop.")
    )
    static var supportedModes: IntentModes { [.background, .foreground(.dynamic)] }
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @MainActor
    func perform() async throws -> some IntentResult {
        if await PhoneDiveAgent.shared.toggleFromCurrentApp() { return .result() }
        if systemContext.currentMode.canContinueInForeground { try await continueInForeground(alwaysConfirm: false) }
        PhoneDiveIntentBridge.shared.requestStart()
        return .result()
    }
}

struct AskPhoneDiveIntent: AppIntent {
    static let title = LocalizedStringResource("intent.ask.title", defaultValue: "Ask PhoneDive")
    static let description = IntentDescription(
        LocalizedStringResource("intent.ask.description", defaultValue: "Send a command or question directly to PhoneDive.")
    )
    static var supportedModes: IntentModes { .foreground }
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: LocalizedStringResource("intent.ask.param", defaultValue: "Command or Question"))
    var command: String

    @MainActor
    func perform() async throws -> some IntentResult {
        PhoneDiveIntentBridge.shared.requestQuery(command)
        return .result()
    }
}

struct PhoneDiveAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartPhoneDiveIntent(),
            phrases: [
                "Start \(.applicationName)",
                "Dive in with \(.applicationName)",
                "Listen with \(.applicationName)"
            ],
            shortTitle: LocalizedStringResource("intent.start.short", defaultValue: "Start PhoneDive"),
            systemImageName: "waveform.circle.fill"
        )
        AppShortcut(
            intent: AskPhoneDiveIntent(),
            phrases: [
                "Ask \(.applicationName)",
                "Run command in \(.applicationName)"
            ],
            shortTitle: LocalizedStringResource("intent.ask.short", defaultValue: "Ask PhoneDive"),
            systemImageName: "bolt.circle.fill"
        )
    }
}
