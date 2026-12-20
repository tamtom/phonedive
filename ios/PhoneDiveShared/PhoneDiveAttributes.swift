import ActivityKit
import Foundation

public struct PhoneDiveAttributes: ActivityAttributes, Sendable {
    public struct ContentState: Codable, Hashable, Sendable {
        public enum Phase: String, Codable, Hashable, Sendable {
            case idle
            case listening
            case thinking
            case acting
            case waitingConfirm
            case answering
            case error
        }

        public var phase: Phase
        public var providerLabel: String
        public var statusText: String
        public var detailText: String?
        public var confirmQuestion: String?
        public var confirmYesLabel: String?
        public var confirmNoLabel: String?
        public var micActive: Bool
        /// What the user said or typed for the current task.
        public var userText: String?
        /// The current phone step, for example `Tap "Search"`.
        public var stepText: String?
        /// The number of phone steps in the current task.
        public var stepCount: Int
        /// When the current phase started. The island shows a timer from this time.
        public var phaseSince: Date

        public init(
            phase: Phase = .idle,
            providerLabel: String = "Gemini Live",
            statusText: String = "Ready",
            detailText: String? = nil,
            confirmQuestion: String? = nil,
            confirmYesLabel: String? = nil,
            confirmNoLabel: String? = nil,
            micActive: Bool = false,
            userText: String? = nil,
            stepText: String? = nil,
            stepCount: Int = 0,
            phaseSince: Date = Date()
        ) {
            self.phase = phase
            self.providerLabel = providerLabel
            self.statusText = statusText
            self.detailText = detailText
            self.confirmQuestion = confirmQuestion
            self.confirmYesLabel = confirmYesLabel
            self.confirmNoLabel = confirmNoLabel
            self.micActive = micActive
            self.userText = userText
            self.stepText = stepText
            self.stepCount = stepCount
            self.phaseSince = phaseSince
        }
    }

    public var sessionID: String

    public init(sessionID: String = UUID().uuidString) {
        self.sessionID = sessionID
    }

    public static let openURL = URL(string: "phonedive://open")!
    public static let listenURL = URL(string: "phonedive://listen")!
    public static let replyURL = URL(string: "phonedive://reply")!
    public static let stopURL = URL(string: "phonedive://stop")!
    public static let confirmYesURL = URL(string: "phonedive://confirm-yes")!
    public static let confirmNoURL = URL(string: "phonedive://confirm-no")!
}
