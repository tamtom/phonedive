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

        public init(
            phase: Phase = .idle,
            providerLabel: String = "Gemini Live",
            statusText: String = "Ready",
            detailText: String? = nil,
            confirmQuestion: String? = nil,
            confirmYesLabel: String? = nil,
            confirmNoLabel: String? = nil,
            micActive: Bool = false
        ) {
            self.phase = phase
            self.providerLabel = providerLabel
            self.statusText = statusText
            self.detailText = detailText
            self.confirmQuestion = confirmQuestion
            self.confirmYesLabel = confirmYesLabel
            self.confirmNoLabel = confirmNoLabel
            self.micActive = micActive
        }
    }

    public var sessionID: String

    public init(sessionID: String = UUID().uuidString) {
        self.sessionID = sessionID
    }

    public static let openURL = URL(string: "phonedive://open")!
    public static let listenURL = URL(string: "phonedive://listen")!
    public static let stopURL = URL(string: "phonedive://stop")!
    public static let confirmYesURL = URL(string: "phonedive://confirm-yes")!
    public static let confirmNoURL = URL(string: "phonedive://confirm-no")!
}
