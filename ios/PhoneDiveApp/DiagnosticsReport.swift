import Darwin
import Foundation

/// Structured, user-actionable diagnostic codes (`PD-10`…`PD-52`) and redacted support reports.
/// Reports include only fixed labels, device model, iOS version, route mode, discovered port,
/// and timing milestones — never credentials, pairing secrets, screen contents, or user text.
struct DiagnosticFault: Equatable, Sendable {
    enum Fix: Equatable, Sendable {
        case retry, pair, prepareDDI, openSettings, switchAssistant, typeOnly, checkControls, none
    }

    let code: Int
    let titleKey: String
    let messageKey: String
    let stepsKey: String
    let fix: Fix
    var trace: String?

    var label: String { "PD-\(code)" }

    func traced(_ detail: String) -> DiagnosticFault {
        var copy = self
        copy.trace = detail
        return copy
    }

    // MARK: 10–19 Pairing
    static let localNetwork = DiagnosticFault(
        code: 10,
        titleKey: "fault.pd10.title",
        messageKey: "fault.pd10.msg",
        stepsKey: "fault.pd10.steps",
        fix: .openSettings
    )
    static let pairWiFi = DiagnosticFault(
        code: 11,
        titleKey: "fault.pd11.title",
        messageKey: "fault.pd11.msg",
        stepsKey: "fault.pd11.steps",
        fix: .pair
    )
    static let pairTimeout = DiagnosticFault(
        code: 12,
        titleKey: "fault.pd12.title",
        messageKey: "fault.pd12.msg",
        stepsKey: "fault.pd12.steps",
        fix: .pair
    )
    static let pairRejected = DiagnosticFault(
        code: 13,
        titleKey: "fault.pd13.title",
        messageKey: "fault.pd13.msg",
        stepsKey: "fault.pd13.steps",
        fix: .pair
    )

    // MARK: 20–29 Local Tunnel / VPN
    static let vpnStart = DiagnosticFault(
        code: 21,
        titleKey: "fault.pd21.title",
        messageKey: "fault.pd21.msg",
        stepsKey: "fault.pd21.steps",
        fix: .retry
    )

    // MARK: 30–39 Loopback Controls
    static let cellularOnly = DiagnosticFault(
        code: 30,
        titleKey: "fault.pd30.title",
        messageKey: "fault.pd30.msg",
        stepsKey: "fault.pd30.steps",
        fix: .retry
    )
    static let controlsNotRunning = DiagnosticFault(
        code: 31,
        titleKey: "fault.pd31.title",
        messageKey: "fault.pd31.msg",
        stepsKey: "fault.pd31.steps",
        fix: .retry
    )
    static let proxyIntercept = DiagnosticFault(
        code: 32,
        titleKey: "fault.pd32.title",
        messageKey: "fault.pd32.msg",
        stepsKey: "fault.pd32.steps",
        fix: .retry
    )
    static let pairingStale = DiagnosticFault(
        code: 33,
        titleKey: "fault.pd33.title",
        messageKey: "fault.pd33.msg",
        stepsKey: "fault.pd33.steps",
        fix: .pair
    )
    static let deviceLocked = DiagnosticFault(
        code: 38,
        titleKey: "fault.pd38.title",
        messageKey: "fault.pd38.msg",
        stepsKey: "fault.pd38.steps",
        fix: .retry
    )

    // MARK: 40–49 Developer Mode & DDI
    static let devModeOff = DiagnosticFault(
        code: 40,
        titleKey: "fault.pd40.title",
        messageKey: "fault.pd40.msg",
        stepsKey: "fault.pd40.steps",
        fix: .openSettings
    )
    static let ddiMissing = DiagnosticFault(
        code: 41,
        titleKey: "fault.pd41.title",
        messageKey: "fault.pd41.msg",
        stepsKey: "fault.pd41.steps",
        fix: .prepareDDI
    )
    static let ddiFailed = DiagnosticFault(
        code: 42,
        titleKey: "fault.pd42.title",
        messageKey: "fault.pd42.msg",
        stepsKey: "fault.pd42.steps",
        fix: .prepareDDI
    )

    // MARK: 50–59 Session setup
    static let busyController = DiagnosticFault(
        code: 50,
        titleKey: "fault.pd50.title",
        messageKey: "fault.pd50.msg",
        stepsKey: "fault.pd50.steps",
        fix: .retry
    )

    // MARK: 60–65 Live & Planner Session Faults
    static let sessionAccount = DiagnosticFault(
        code: 60,
        titleKey: "fault.pd60.title",
        messageKey: "fault.pd60.msg",
        stepsKey: "fault.pd60.steps",
        fix: .switchAssistant
    )
    static let sessionSharing = DiagnosticFault(
        code: 61,
        titleKey: "fault.pd61.title",
        messageKey: "fault.pd61.msg",
        stepsKey: "fault.pd61.steps",
        fix: .retry
    )
    static let sessionMicrophone = DiagnosticFault(
        code: 62,
        titleKey: "fault.pd62.title",
        messageKey: "fault.pd62.msg",
        stepsKey: "fault.pd62.steps",
        fix: .typeOnly
    )
    static let sessionControls = DiagnosticFault(
        code: 63,
        titleKey: "fault.pd63.title",
        messageKey: "fault.pd63.msg",
        stepsKey: "fault.pd63.steps",
        fix: .checkControls
    )
    static let sessionService = DiagnosticFault(
        code: 64,
        titleKey: "fault.pd64.title",
        messageKey: "fault.pd64.msg",
        stepsKey: "fault.pd64.steps",
        fix: .retry
    )
    static let sessionUsageLimit = DiagnosticFault(
        code: 65,
        titleKey: "fault.pd65.title",
        messageKey: "fault.pd65.msg",
        stepsKey: "fault.pd65.steps",
        fix: .switchAssistant
    )

    /// Only transient connection faults may auto-retry; denied permissions, unconfirmed taps, and account refusals never auto-retry.
    var isTransient: Bool {
        code == 21 || code == 31 || code == 50 || code == 64
    }

    static func classifySession(provider: String, message: String) -> DiagnosticFault {
        let lower = message.lowercased()
        if lower.contains("usage limit") || lower.contains("rate limit") || lower.contains("429") ||
            lower.contains("quota") || lower.contains("credit") || lower.contains("402") {
            return sessionUsageLimit.traced(provider)
        }
        if lower.contains("microphone") || lower.contains("record permission") || lower.contains("no microphone") {
            return sessionMicrophone.traced(provider)
        }
        if lower.contains("screen sharing") || lower.contains("share entire screen") || lower.contains("locked") {
            return sessionSharing.traced(provider)
        }
        if lower.contains("control") || lower.contains("pair") || lower.contains("tunnel") || lower.contains("home") {
            return sessionControls.traced(provider)
        }
        if lower.contains("401") || lower.contains("403") || lower.contains("api key") ||
            lower.contains("sign in") || lower.contains("account") || lower.contains("declined") ||
            lower.contains("skydive access") || lower.contains("unauthorized") {
            return sessionAccount.traced(provider)
        }
        return sessionService.traced(provider)
    }
}

enum DiagnosticsReport {
    static func sysctlString(_ name: String) -> String {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, (1..<256).contains(size) else {
            return "unknown"
        }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctlbyname(name, &bytes, &size, nil, 0) == 0 else { return "unknown" }
        let trimmed = bytes.prefix { $0 != 0 }
        return String(decoding: trimmed, as: UTF8.self)
    }

    static var appVersion: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let short = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }

    static var deviceLine: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(sysctlString("hw.machine")) · iOS \(v.majorVersion).\(v.minorVersion).\(v.patchVersion) (\(sysctlString("kern.osversion")))"
    }

    static func build(
        fault: DiagnosticFault?,
        routeMode: String,
        network: NetworkKind,
        port: UInt16?,
        devMode: Bool?,
        transport: String,
        steps: [String]
    ) -> String {
        var lines: [String] = []
        let head = "PhoneDive \(appVersion)" + (fault.map { " · \($0.label)" } ?? "")
        lines.append(head)
        lines.append("Device: \(deviceLine)")
        lines.append("Network: \(network.rawValue)")
        lines.append(routeMode.hasPrefix("PhoneDive Tunnel") ? "Route: PhoneDive Tunnel" : "Route: Shared VPN")
        lines.append("Developer Mode: \(devMode.map { $0 ? "on" : "off" } ?? "unknown")")
        if let port {
            lines.append("Port: \(port == LoopbackPortFinder.usual ? "49152 (default)" : "\(port) (moved)")")
        }
        let known = Set(["pair-start", "pair-complete", "pair-err", "connect-start", "tunnel-start",
                         "tunnel-up", "tunnel-err", "devmode-off", "ddi-missing", "proxy-intercept",
                         "loopback-fallback", "connected-bonjour", "bonjour-err", "retry-err"])
        let events = steps.suffix(24).filter { line in
            let fields = line.split(separator: " ", omittingEmptySubsequences: false)
            guard fields.count == 2, known.contains(String(fields[1])), fields[0].last == "s",
                  let time = Double(fields[0].dropLast()), (0...10000).contains(time) else { return false }
            return fields[0].count <= 9
        }
        if !events.isEmpty {
            lines.append("Timeline:")
            lines.append(contentsOf: events)
        }
        return lines.joined(separator: "\n")
    }
}
