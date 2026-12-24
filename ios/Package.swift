// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CellUse",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "CellUse", targets: ["CellUse"]),
        .library(name: "CellUseTunnel", targets: ["CellUseTunnel"])
    ],
    targets: [
        .target(name: "CellUse"),
        .target(name: "CellUseTunnel"),
        .target(
            name: "PhoneDiveLogic",
            path: "PhoneDiveApp",
            exclude: [
                "Assets.xcassets",
                "PrivacyInfo.xcprivacy",
                "Resources",
                "AppIntents.swift", "BackgroundKeepAlive.swift", "ChatGptAuth.swift",
                "ContentView.swift", "DDIStaging.swift", "DebugBridge.swift", "DiagnosticsLog.swift",
                "DirectLoopbackSession.swift", "DiveTheme.swift", "GeminiLiveClient.swift", "LocalTools.swift",
                "MemoryStore.swift", "ModelSheet.swift", "OpenAIRealtimeClient.swift", "OpenRouterProbe.swift",
                "PairingBackgroundTask.swift",
                "PairingSheet.swift", "PhoneController.swift", "PhoneDiveAgent.swift",
                "PhoneDiveApp.swift", "PhoneDiveBridge.h", "PhoneDivePrefs.swift",
                "Planners.swift", "Prompt.swift", "ReplyInbox.swift",
                "SharedDisplay.swift", "SkydiveAuth.swift", "SkydiveCapture.swift", "SkydiveClient.swift",
                "SkydiveSoloAudio.h", "SkydiveSoloAudio.m", "SkydiveSpokenReply.swift",
                "SpeedCheckView.swift", "VisionEngine.swift", "VoiceIO.swift"
            ],
            sources: [
                "Commands.swift", "Words.swift", "AppCatalog.swift", "ModelPrompts.swift", "ConversationMemory.swift",
                "OpenRouter.swift", "ModelNames.swift", "Failover.swift", "LoopbackDiscovery.swift", "DiagnosticsReport.swift",
                "UITree.swift", "SessionNotices.swift", "SkydiveProtocol.swift",
                "TypingLayout.swift", "ScreenPatch.swift"
            ],
            resources: [
                .copy("KeyboardLayouts.json")
            ]
        ),
        .testTarget(name: "CellUseTests", dependencies: ["CellUse"]),
        .testTarget(name: "CellUseTunnelTests", dependencies: ["CellUseTunnel"]),
        .testTarget(
            name: "PhoneDiveLogicTests",
            dependencies: ["PhoneDiveLogic"],
            path: "Tests/PhoneDiveLogicTests"
        )
    ]
)
