import AppIntents
import Foundation

/// Receives the Live Activity buttons inside the app process. The app sets the handler at launch.
@MainActor
public enum PhoneDiveActivityActions {
    public static var handler: (@MainActor (String) -> Void)?
}

/// A Live Activity button that acts without opening PhoneDive, so the user stays in the current app.
/// The action is one of: listen, stop, confirm-yes, confirm-no.
public struct PhoneDiveActivityButtonIntent: LiveActivityIntent {
    public static let title: LocalizedStringResource = "PhoneDive Island Button"
    public static let isDiscoverable = false

    @Parameter(title: "Action")
    public var action: String

    public init() {}

    public init(action: String) {
        self.action = action
    }

    @MainActor
    public func perform() async throws -> some IntentResult {
        PhoneDiveActivityActions.handler?(action)
        return .result()
    }
}

/// The island Talk button. iOS lets an app start the microphone from the background only
/// through an `AudioRecordingIntent` while its Live Activity shows.
public struct PhoneDiveListenIntent: AudioRecordingIntent, LiveActivityIntent {
    public static let title: LocalizedStringResource = "Talk to PhoneDive"
    public static let isDiscoverable = false

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult {
        PhoneDiveActivityActions.handler?("listen")
        return .result()
    }
}
