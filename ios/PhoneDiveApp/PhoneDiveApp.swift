import SwiftUI

@main
struct PhoneDiveApp: App {
    @State private var agent = PhoneDiveAgent.shared

    private var launchSpeedCheck: Bool {
        let args = ProcessInfo.processInfo.arguments
        if let idx = args.firstIndex(of: "-selfcheck"), idx + 1 < args.count {
            return args[idx + 1] == "speed"
        }
        return false
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if launchSpeedCheck {
                    SpeedCheckSheet(agent: agent)
                } else {
                    ContentView(agent: agent)
                }
            }
                .preferredColorScheme(.light)
                .tint(DivePalette.skyBlue)
                .environment(\.layoutDirection, agent.prefs.appLanguage.isRTL ? .rightToLeft : .leftToRight)
                .task {
                    await agent.boot()
                    if let q = PhoneDiveIntentBridge.shared.consumeQuery() {
                        agent.handle(q)
                    } else if PhoneDiveIntentBridge.shared.consumeStart() {
                        await agent.startSession(listenNow: true)
                    }
                }
                .onOpenURL { url in
                    agent.handleDeepLink(url)
                }
                .onChange(of: PhoneDiveIntentBridge.shared.pendingStartAt) { _, _ in
                    if let q = PhoneDiveIntentBridge.shared.consumeQuery() {
                        agent.handle(q)
                    } else if PhoneDiveIntentBridge.shared.consumeStart() {
                        Task { await agent.toggleSessionFromIntent() }
                    }
                }
        }
    }
}
