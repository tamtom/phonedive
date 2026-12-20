#if DEBUG
import Foundation

/// Test channel from the Mac (debug builds only), used by `tools/iphone.sh pd …`.
///
/// While PhoneDive is connected, it owns the iPhone's only touch stream, so a Mac tool cannot tap.
/// The Mac writes commands to Documents/debug/cmd.txt and posts a Darwin notification. PhoneDive runs
/// the commands through its own session, also from the background, and logs the result with "PD:".
///
/// Commands, one per line:
///   run <text>       Same as typed text in the command bar.
///   do <command>     One phone command through PhoneDive's session (tap X Y, home, open "App", …).
///   start | stop     Start or stop the session.
///   state            Log the current state.
@MainActor
final class DebugBridge {
    static let notificationName = "com.omartamimi.phonedive.debug"
    private weak var agent: PhoneDiveAgent?

    init(agent: PhoneDiveAgent) {
        self.agent = agent
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let observer = Unmanaged.passUnretained(self).toOpaque()
        CFNotificationCenterAddObserver(center, observer, { _, observer, _, _, _ in
            guard let observer else { return }
            let bridge = Unmanaged<DebugBridge>.fromOpaque(observer).takeUnretainedValue()
            Task { @MainActor in await bridge.runPending() }
        }, Self.notificationName as CFString, nil, .deliverImmediately)
    }

    private var fileURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("debug/cmd.txt")
    }

    private func runPending() async {
        guard let agent, let text = try? String(contentsOf: fileURL, encoding: .utf8) else { return }
        try? FileManager.default.removeItem(at: fileURL)
        for raw in text.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            agent.appendLog("debug: \(line)")
            let (verb, rest) = line.split(separator: " ", maxSplits: 1).map(String.init).splitFirst()
            switch verb {
            case "run": agent.handle(rest)
            case "start": await agent.startSession(listenNow: false)
            case "stop": await agent.stopSession()
            case "do":
                guard let cmd = Grammar.parse(rest) else { agent.appendLog("debug: cannot parse \(rest)"); continue }
                let obs = await agent.controller.observe(includeImage: false, annotateSoM: false)
                let out = await agent.controller.execute(cmd, observation: obs)
                agent.appendLog("debug: \(cmd.raw) -> \(out.ok ? "ok" : "failed"): \(out.note)")
            case "state":
                let c = agent.controller
                agent.appendLog("debug: state phase=\(agent.phase) status=\(agent.statusText) session=\(agent.sessionActive) " +
                    "tunnel=\(c.tunnelText) paired=\(!c.devices.isEmpty) connected=\(c.hasSession) ready=\(c.isReady) " +
                    "frames=\(c.receivedFrames) error=\(c.lastError ?? "-")")
            default:
                agent.appendLog("debug: unknown command \(verb)")
            }
        }
    }
}

private extension Array where Element == String {
    func splitFirst() -> (String, String) { (first ?? "", count > 1 ? self[1] : "") }
}
#endif
