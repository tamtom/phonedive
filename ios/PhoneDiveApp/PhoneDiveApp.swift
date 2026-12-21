import SwiftUI

@main
struct PhoneDiveApp: App {
    @State private var agent = PhoneDiveAgent()

    var body: some Scene {
        WindowGroup {
            ContentView(agent: agent)
                .preferredColorScheme(.dark)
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
                        Task { await agent.startSession(listenNow: true) }
                    }
                }
        }
    }
}
