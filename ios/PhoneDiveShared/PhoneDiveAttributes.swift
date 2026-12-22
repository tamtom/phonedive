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
        /// When set during `.waitingConfirm`, the action auto-proceeds at this deadline unless cancelled.
        public var confirmDeadline: Date?
        /// Total cooldown seconds for the confirmation progress bar (e.g. 6.0).
        public var confirmDuration: TimeInterval?
        public var micActive: Bool
        /// What the user said or typed for the current task.
        public var userText: String?
        /// The current phone step, for example `Tap "Search"`.
        public var stepText: String?
        /// The number of phone steps in the current task.
        public var stepCount: Int
        /// When the current phase started. The island shows a timer from this time.
        public var phaseSince: Date
        /// The interface language code (`"en"` or `"ar"`). The Live Activity process reads it from here.
        public var appLanguage: String

        public init(
            phase: Phase = .idle,
            providerLabel: String = "Gemini Live",
            statusText: String = L10n.t("status.ready", lang: "en"),
            detailText: String? = nil,
            confirmQuestion: String? = nil,
            confirmYesLabel: String? = nil,
            confirmNoLabel: String? = nil,
            confirmDeadline: Date? = nil,
            confirmDuration: TimeInterval? = nil,
            micActive: Bool = false,
            userText: String? = nil,
            stepText: String? = nil,
            stepCount: Int = 0,
            phaseSince: Date = Date(),
            appLanguage: String = "en"
        ) {
            self.phase = phase
            self.providerLabel = providerLabel
            self.statusText = statusText
            self.detailText = detailText
            self.confirmQuestion = confirmQuestion
            self.confirmYesLabel = confirmYesLabel
            self.confirmNoLabel = confirmNoLabel
            self.confirmDeadline = confirmDeadline
            self.confirmDuration = confirmDuration
            self.micActive = micActive
            self.userText = userText
            self.stepText = stepText
            self.stepCount = stepCount
            self.phaseSince = phaseSince
            self.appLanguage = appLanguage
        }

        enum CodingKeys: String, CodingKey {
            case phase, providerLabel, statusText, detailText, confirmQuestion, confirmYesLabel
            case confirmNoLabel, confirmDeadline, confirmDuration, micActive, userText, stepText, stepCount, phaseSince, appLanguage
        }

        /// An older saved state has no language. It reads as English.
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            phase = try c.decode(Phase.self, forKey: .phase)
            providerLabel = try c.decode(String.self, forKey: .providerLabel)
            statusText = try c.decode(String.self, forKey: .statusText)
            detailText = try c.decodeIfPresent(String.self, forKey: .detailText)
            confirmQuestion = try c.decodeIfPresent(String.self, forKey: .confirmQuestion)
            confirmYesLabel = try c.decodeIfPresent(String.self, forKey: .confirmYesLabel)
            confirmNoLabel = try c.decodeIfPresent(String.self, forKey: .confirmNoLabel)
            confirmDeadline = try c.decodeIfPresent(Date.self, forKey: .confirmDeadline)
            confirmDuration = try c.decodeIfPresent(TimeInterval.self, forKey: .confirmDuration)
            micActive = try c.decode(Bool.self, forKey: .micActive)
            userText = try c.decodeIfPresent(String.self, forKey: .userText)
            stepText = try c.decodeIfPresent(String.self, forKey: .stepText)
            stepCount = try c.decode(Int.self, forKey: .stepCount)
            phaseSince = try c.decode(Date.self, forKey: .phaseSince)
            appLanguage = try c.decodeIfPresent(String.self, forKey: .appLanguage) ?? "en"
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
