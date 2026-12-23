import Foundation

/// Renewable dead-app lease for the embedded local packet tunnel.
/// While PhoneDive is alive it renews this lease once a minute via `sendProviderMessage`.
/// If PhoneDive crashes or is force-quit by iOS, the tunnel shuts itself down when the
/// lease expires instead of staying orphaned in the system VPN bar indefinitely.
public struct TunnelLease: Sendable, Equatable {
    public static let defaultLifetime: Duration = .seconds(900)
    public static let renewInterval: Duration = .seconds(60)
    public static let renewMessage = Data([0x50, 0x44, 0x01])
    public static let renewReply = Data([0x50, 0x44, 0x02])
    public static let inactiveReply = Data([0x50, 0x44, 0x00])

    public private(set) var end: ContinuousClock.Instant

    public init(from now: ContinuousClock.Instant = .now, lifetime: Duration = defaultLifetime) {
        self.end = now + lifetime
    }

    /// Renews only while the lease is still live; once expired it cannot be resurrected.
    @discardableResult
    public mutating func renew(at now: ContinuousClock.Instant = .now,
                               lifetime: Duration = defaultLifetime) -> Bool {
        guard now < end else { return false }
        end = now + lifetime
        return true
    }

    public func remainingSeconds(at now: ContinuousClock.Instant = .now) -> Double {
        max(0, (end - now) / .seconds(1))
    }

    public func isExpired(at now: ContinuousClock.Instant = .now) -> Bool {
        now >= end
    }
}
