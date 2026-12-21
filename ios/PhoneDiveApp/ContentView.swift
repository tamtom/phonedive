import AVFoundation
import SwiftUI
import UIKit

/// Sleek Dark Control Hub matching PhoneDive's dark aesthetic (`#090C12` / `#111622` / electric blue-cyan orb).
struct ContentView: View {
    @Bindable var agent: PhoneDiveAgent
    @State private var quickCommand = ""
    @FocusState private var commandFocused: Bool
    @State private var showPairingSheet = false
    @State private var showSettingsSheet = false
    @State private var showAdvanced = false
    @State private var showLogs = false
    @State private var authBusy = false
    @State private var authStatus = ""
    @State private var refreshingModels = false
    @State private var customModel = ""
    @State private var newNoteApp = ""
    @State private var newNoteText = ""
    @State private var newMacroName = ""
    @State private var newMacroStepsText = ""
    @State private var probeBusy = false
    @State private var probeResultText = ""
    @State private var micGranted = AVAudioApplication.shared.recordPermission == .granted
    @State private var inlineGeminiKey = ""

    private let bgPage = Color(red: 0.035, green: 0.047, blue: 0.071)
    private let bgCard = Color(red: 0.067, green: 0.086, blue: 0.133)
    private let bgField = Color(red: 0.043, green: 0.059, blue: 0.098)
    private let strokeSubtle = Color(red: 0.122, green: 0.161, blue: 0.216)
    private let textPrimary = Color(red: 0.973, green: 0.980, blue: 0.988)
    private let textMuted = Color(red: 0.580, green: 0.639, blue: 0.722)
    private let accentBlue = Color(red: 0.231, green: 0.510, blue: 0.965)
    private let accentCyan = Color(red: 0.024, green: 0.714, blue: 0.831)
    private let accentGreen = Color(red: 0.063, green: 0.725, blue: 0.506)
    private let accentRed = Color(red: 0.937, green: 0.267, blue: 0.267)

    var body: some View {
        ZStack {
            bgPage.ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    headerBar
                    if needsOnboarding {
                        setupChecklistCard
                    }
                    heroControlCard
                    quickCommandBar
                    quickModelStrip

                    if let q = agent.pendingConfirmQuestion {
                        confirmCard(question: q)
                    }

                    if let err = agent.errorBanner, !err.isEmpty {
                        errorCard(err)
                    }

                    if !agent.liveTranscript.isEmpty || agent.answerText != nil {
                        transcriptAndAnswerCard
                    }

                    if !needsOnboarding && !agent.prefs.dismissedShortcutTip {
                        oneTapShortcutTipCard
                    }

                    starterSuggestionsCard
                }
                .padding(.horizontal, 18)
                .padding(.top, 12)
                .padding(.bottom, 32)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .onAppear {
            micGranted = AVAudioApplication.shared.recordPermission == .granted
        }
        .sheet(isPresented: $showPairingSheet, onDismiss: {
            micGranted = AVAudioApplication.shared.recordPermission == .granted
        }) {
            PairingSheet(agent: agent)
        }
        .sheet(isPresented: $showSettingsSheet) {
            settingsSheet
        }
    }

    private var needsOnboarding: Bool {
        agent.controller.devices.isEmpty
            || (!micGranted && agent.prefs.micMode != .type)
            || !agent.prefs.hasActiveCredentials
    }

    private var setupChecklistCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("QUICK 1-TIME SETUP")
                .font(.caption2.weight(.bold))
                .tracking(0.8)
                .foregroundStyle(.orange)

            if agent.controller.devices.isEmpty {
                Button {
                    showPairingSheet = true
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "iphone.radiowaves.left.and.right")
                            .foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("1. Pair this iPhone")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(textPrimary)
                            Text("Lets PhoneDive see & tap your screen on-device.")
                                .font(.caption2)
                                .foregroundStyle(textMuted)
                        }
                        Spacer()
                        Text("Set up")
                            .font(.caption.weight(.bold))
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(accentBlue, in: Capsule())
                            .foregroundStyle(.white)
                    }
                }
                .buttonStyle(.plain)
            }

            if !micGranted && agent.prefs.micMode != .type {
                if agent.controller.devices.isEmpty { Divider().overlay(strokeSubtle) }
                HStack(spacing: 10) {
                    Image(systemName: "mic.fill").foregroundStyle(accentCyan)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Microphone permission")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(textPrimary)
                        Text("Required for hands-free voice control.")
                            .font(.caption2)
                            .foregroundStyle(textMuted)
                    }
                    Spacer()
                    Button("Allow") {
                        Task {
                            micGranted = await AVAudioApplication.requestRecordPermission()
                        }
                    }
                    .font(.caption.weight(.bold))
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(accentBlue, in: Capsule())
                    .foregroundStyle(.white)
                }
            }

            if !agent.prefs.hasActiveCredentials {
                if agent.controller.devices.isEmpty || (!micGranted && agent.prefs.micMode != .type) {
                    Divider().overlay(strokeSubtle)
                }
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "sparkles").foregroundStyle(accentGreen)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Connect AI (free Gemini key or ChatGPT)")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(textPrimary)
                            Text("Sign in with ChatGPT or paste a free Google AI Studio key.")
                                .font(.caption2)
                                .foregroundStyle(textMuted)
                        }
                    }
                    HStack(spacing: 8) {
                        Button {
                            Task {
                                authBusy = true
                                do {
                                    _ = try await agent.chatGptAuth.signIn(newAccount: false)
                                    agent.prefs.provider = .chatgpt
                                } catch {
                                    authStatus = error.localizedDescription
                                }
                                authBusy = false
                            }
                        } label: {
                            Text(authBusy ? "Opening…" : "Sign in with ChatGPT")
                                .font(.caption.weight(.bold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 9)
                                .background(accentGreen, in: RoundedRectangle(cornerRadius: 10))
                                .foregroundStyle(.white)
                        }
                        .disabled(authBusy)

                        Button {
                            if let url = URL(string: "https://aistudio.google.com/apikey") {
                                UIApplication.shared.open(url)
                            }
                        } label: {
                            Text("Get free key ↗")
                                .font(.caption.weight(.bold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 9)
                                .background(bgField, in: RoundedRectangle(cornerRadius: 10))
                                .overlay(RoundedRectangle(cornerRadius: 10).stroke(strokeSubtle, lineWidth: 1))
                                .foregroundStyle(accentCyan)
                        }
                    }
                    HStack(spacing: 8) {
                        secureField("Paste Gemini API key (AIza…)", text: $inlineGeminiKey)
                        Button("Save") {
                            let k = inlineGeminiKey.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !k.isEmpty else { return }
                            agent.prefs.geminiKey = k
                            inlineGeminiKey = ""
                            if !agent.prefs.hasActiveCredentials {
                                agent.prefs.provider = .geminiLive
                            }
                        }
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .background(accentBlue, in: RoundedRectangle(cornerRadius: 10))
                        .foregroundStyle(.white)
                    }
                }
            }
        }
        .padding(14)
        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.orange.opacity(0.35), lineWidth: 1))
    }

    private var oneTapShortcutTipCard: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "bolt.circle.fill")
                .font(.title3)
                .foregroundStyle(accentCyan)
            VStack(alignment: .leading, spacing: 3) {
                Text("Start in 1 tap from any app")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(textPrimary)
                Text("Add PhoneDive to Control Center (+ → PhoneDive) or assign your Action Button to “Start PhoneDive”.")
                    .font(.caption2)
                    .foregroundStyle(textMuted)
            }
            Spacer(minLength: 4)
            Button {
                withAnimation { agent.prefs.dismissedShortcutTip = true }
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(textMuted)
                    .padding(6)
            }
        }
        .padding(13)
        .background(bgCard, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(strokeSubtle, lineWidth: 1))
    }

    private var starterSuggestionsCard: some View {
        let isArabic = agent.prefs.languageMode == .arabic
        let suggestions: [(icon: String, text: String)] = isArabic
            ? [
                ("play.rectangle.fill", "افتح يوتيوب"),
                ("battery.75percent", "كم البطارية؟"),
                ("gearshape.fill", "افتح الإعدادات"),
                ("message.fill", "افتح واتساب")
            ]
            : [
                ("play.rectangle.fill", "Open YouTube"),
                ("battery.75percent", "What's my battery?"),
                ("gearshape.fill", "Open Settings"),
                ("message.fill", "Open WhatsApp")
            ]
        return VStack(alignment: .leading, spacing: 10) {
            sectionTitle(isArabic ? "جرّب تحكي أو اضغط" : "TRY SAYING OR TAP")
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                ForEach(suggestions, id: \.text) { item in
                    Button {
                        agent.handle(item.text)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: item.icon)
                                .font(.caption)
                                .foregroundStyle(accentCyan)
                            Text(item.text)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(textPrimary)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 11)
                        .background(bgCard, in: RoundedRectangle(cornerRadius: 13))
                        .overlay(RoundedRectangle(cornerRadius: 13).stroke(strokeSubtle, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var quickModelStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(AIProvider.allCases) { p in
                    let selected = agent.prefs.provider == p
                    Button {
                        agent.prefs.provider = p
                        if p.isLive && agent.prefs.micMode == .smart {
                            agent.prefs.micMode = .live
                        }
                        agent.applySettingsIfActive()
                    } label: {
                        Text(p.displayName)
                            .font(.caption.weight(.bold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(selected ? accentBlue : bgCard, in: Capsule())
                            .overlay(Capsule().stroke(selected ? accentBlue : strokeSubtle, lineWidth: 1))
                            .foregroundStyle(selected ? .white : textMuted)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var settingsSheet: some View {
        NavigationStack {
            ZStack {
                bgPage.ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        phoneControlCard
                        providerSection
                        voiceSection
                        startupSection
                        advancedSection
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 12)
                    .padding(.bottom, 40)
                }
                .scrollDismissesKeyboard(.interactively)
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { showSettingsSheet = false }
                }
            }
            .preferredColorScheme(.dark)
        }
    }

    private var startupSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("STARTUP & TUNNEL")
            VStack(spacing: 10) {
                Toggle(isOn: $agent.prefs.autoStartOnOpen) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Auto-listen on open").font(.subheadline)
                        Text("Start voice control automatically as soon as PhoneDive opens.")
                            .font(.caption2).foregroundStyle(textMuted)
                    }
                }
                Divider().overlay(strokeSubtle)
                Toggle(isOn: $agent.prefs.keepTunnelWhenStopped) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Keep VPN tunnel on when stopped").font(.subheadline)
                        Text("Off: shuts down the local tunnel on Stop so the VPN badge disappears.")
                            .font(.caption2).foregroundStyle(textMuted)
                    }
                }
            }
            .tint(accentBlue)
            .padding(14)
            .background(bgCard, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(strokeSubtle, lineWidth: 1))
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("PhoneDive")
                    .font(.system(size: 28, weight: .bold, design: .rounded))
                    .foregroundStyle(textPrimary)
                Text("iOS 27 Voice & Screen Operator")
                    .font(.caption)
                    .foregroundStyle(textMuted)
            }
            Spacer()
            HStack(spacing: 8) {
                Button {
                    showPairingSheet = true
                } label: {
                    HStack(spacing: 6) {
                        if agent.controller.connecting || agent.controller.pairing || agent.controller.tunnelBusy {
                            ProgressView().controlSize(.mini).tint(textPrimary)
                        } else {
                            Circle()
                                .fill(agent.controller.isReady ? accentGreen : (agent.controller.devices.isEmpty ? accentRed : accentCyan))
                                .frame(width: 8, height: 8)
                        }
                        Text(agent.controller.connecting ? "Connecting"
                             : agent.controller.isReady ? "Live"
                             : (agent.controller.devices.isEmpty ? "Set up" : "Ready"))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(textPrimary)
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7)
                    .background(bgCard, in: Capsule())
                    .overlay(Capsule().stroke(strokeSubtle, lineWidth: 1))
                }
                Button {
                    showSettingsSheet = true
                } label: {
                    Image(systemName: "gearshape.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(textPrimary)
                        .frame(width: 34, height: 34)
                        .background(bgCard, in: Circle())
                        .overlay(Circle().stroke(strokeSubtle, lineWidth: 1))
                }
                .accessibilityLabel("Settings")
            }
        }
    }

    // MARK: - Hero Orb & Session Controls

    private var heroControlCard: some View {
        VStack(spacing: 14) {
            HStack(spacing: 14) {
                Button {
                    agent.toggleMic()
                } label: {
                    ZStack {
                        Circle()
                            .fill(orbGradient)
                            .frame(width: 66, height: 66)
                            .shadow(color: orbGlow.opacity(0.45), radius: 14)
                            .scaleEffect(1.0 + CGFloat(min(agent.micLevel, 0.45)) * 0.28)
                            .animation(.easeOut(duration: 0.12), value: agent.micLevel)
                        Image(systemName: orbSymbol)
                            .font(.system(size: 26, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                }
                .buttonStyle(.plain)

                VStack(alignment: .leading, spacing: 4) {
                    Text(agent.statusText)
                        .font(.headline)
                        .foregroundStyle(textPrimary)
                    Text("\(agent.prefs.provider.displayName) · \(agent.prefs.micMode.title) · \(agent.prefs.languageMode.title)")
                        .font(.caption)
                        .foregroundStyle(textMuted)
                    if agent.controller.receivedFrames > 0 {
                        let via = agent.controller.lastTransportMode.isEmpty ? "" : " · \(agent.controller.lastTransportMode)"
                        Text("Vision active · \(agent.controller.receivedFrames) frames\(via)")
                            .font(.caption2)
                            .foregroundStyle(accentCyan)
                    }
                }
                Spacer()
            }

            HStack(spacing: 10) {
                Button {
                    Task {
                        if agent.sessionActive {
                            await agent.stopSession()
                        } else if agent.controller.initialized && agent.controller.devices.isEmpty {
                            // Without pairing, PhoneDive cannot tap. Show the setup instead of a silent failure.
                            showPairingSheet = true
                        } else if !agent.prefs.hasActiveCredentials {
                            showSettingsSheet = true
                        } else {
                            if !micGranted && agent.prefs.micMode != .type {
                                micGranted = await AVAudioApplication.requestRecordPermission()
                            }
                            await agent.startSession(listenNow: agent.prefs.micMode != .type)
                        }
                    }
                } label: {
                    HStack(spacing: 8) {
                        if agent.starting {
                            ProgressView().tint(.white).controlSize(.small)
                        }
                        Text(agent.starting ? (agent.controller.connecting ? "Connecting to iPhone…" : "Starting…")
                             : (agent.sessionActive ? "Stop Session" : "Start Diving"))
                            .contentTransition(.opacity)
                    }
                        .font(.subheadline.weight(.bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(agent.sessionActive ? accentRed : accentBlue.opacity(agent.starting ? 0.7 : 1), in: RoundedRectangle(cornerRadius: 14))
                        .foregroundStyle(.white)
                }
                .disabled(agent.starting)
                .animation(.snappy, value: agent.starting)

                if agent.sessionActive {
                    Button {
                        agent.toggleMic()
                    } label: {
                        Image(systemName: agent.phase == .listening ? "mic.fill" : "mic")
                            .font(.headline)
                            .frame(width: 50, height: 46)
                            .background(agent.phase == .listening ? accentGreen : bgField, in: RoundedRectangle(cornerRadius: 14))
                            .overlay(RoundedRectangle(cornerRadius: 14).stroke(strokeSubtle, lineWidth: 1))
                            .foregroundStyle(.white)
                    }
                }
            }
        }
        .padding(16)
        .background(bgCard, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(strokeSubtle, lineWidth: 1))
    }

    private var orbGradient: LinearGradient {
        let colors: [Color] = switch agent.phase {
        case .listening: [accentGreen, accentCyan]
        case .thinking: [accentBlue, .purple]
        case .acting: [accentCyan, accentBlue]
        case .waitingConfirm: [.orange, accentRed]
        case .answering: [accentCyan, .indigo]
        case .error: [accentRed, .orange]
        case .idle: [accentBlue.opacity(0.85), Color(red: 0.14, green: 0.24, blue: 0.45)]
        }
        return LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    private var orbGlow: Color {
        switch agent.phase {
        case .listening: return accentGreen
        case .waitingConfirm: return .orange
        case .error: return accentRed
        default: return accentBlue
        }
    }

    private var orbSymbol: String {
        switch agent.phase {
        case .listening: return "waveform"
        case .thinking: return "sparkles"
        case .acting: return "bolt.fill"
        case .waitingConfirm: return "exclamationmark.shield.fill"
        case .answering: return "text.bubble.fill"
        case .error: return "exclamationmark.triangle.fill"
        case .idle: return "mic.fill"
        }
    }

    // MARK: - Quick Command Bar

    private var quickCommandBar: some View {
        HStack(spacing: 8) {
            TextField("Ask or run a command… (AR / EN)", text: $quickCommand)
                .focused($commandFocused)
                .onChange(of: agent.focusCommandToken) { _, _ in commandFocused = true }
                .font(.subheadline)
                .foregroundStyle(textPrimary)
                .submitLabel(.go)
                .onSubmit { submitQuickCommand() }

            Button("Run") { submitQuickCommand() }
                .font(.subheadline.weight(.bold))
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .background(accentBlue, in: RoundedRectangle(cornerRadius: 11))
                .foregroundStyle(.white)
        }
        .padding(.leading, 14)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .background(bgCard, in: RoundedRectangle(cornerRadius: 15))
        .overlay(RoundedRectangle(cornerRadius: 15).stroke(strokeSubtle, lineWidth: 1))
    }

    private func submitQuickCommand() {
        let q = quickCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        quickCommand = ""
        agent.handle(q)
    }

    // MARK: - Confirm / Error / Transcript Cards

    private func confirmCard(question: String) -> some View {
        let ar = Words.hasArabic(question)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "shield.lefthalf.filled")
                    .foregroundStyle(.orange)
                Text("Confirmation Required")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.orange)
            }
            Text(question)
                .font(.body.weight(.semibold))
                .foregroundStyle(textPrimary)
            HStack(spacing: 10) {
                Button {
                    agent.resolveConfirm(true)
                } label: {
                    Text(Prompt.yes(arabic: ar))
                        .font(.subheadline.weight(.bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(accentGreen, in: RoundedRectangle(cornerRadius: 12))
                        .foregroundStyle(.white)
                }
                Button {
                    agent.resolveConfirm(false)
                } label: {
                    Text(Prompt.no(arabic: ar))
                        .font(.subheadline.weight(.bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(accentRed, in: RoundedRectangle(cornerRadius: 12))
                        .foregroundStyle(.white)
                }
            }
        }
        .padding(14)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.orange.opacity(0.5), lineWidth: 1))
    }

    private func errorCard(_ msg: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(accentRed)
            Text(msg).font(.caption).foregroundStyle(textPrimary)
            Spacer()
        }
        .padding(12)
        .background(accentRed.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(accentRed.opacity(0.4), lineWidth: 1))
    }

    private var transcriptAndAnswerCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !agent.liveTranscript.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "quote.bubble.fill")
                        .font(.caption)
                        .foregroundStyle(accentCyan)
                    Text(agent.liveTranscript)
                        .font(.subheadline)
                        .foregroundStyle(textMuted)
                }
            }
            if let ans = agent.answerText, !ans.isEmpty {
                Text(ans)
                    .font(.body)
                    .foregroundStyle(textPrimary)
                    .textSelection(.enabled)
                HStack(spacing: 10) {
                    Button {
                        UIPasteboard.general.string = ans
                    } label: {
                        Label("Copy", systemImage: "doc.on.doc").font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .tint(accentCyan)

                    Button {
                        agent.speaker.speak(ans, force: true)
                    } label: {
                        Label("Speak", systemImage: "speaker.wave.2.fill").font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .tint(accentBlue)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(bgCard, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(strokeSubtle, lineWidth: 1))
    }

    // MARK: - Phone Control Card

    private var phoneControlCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("IPHONE CONTROL (ON-DEVICE)")
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(agent.controller.isReady ? "Connected & Controlling" : agent.controller.statusMessage)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(textPrimary)
                    Text("Tunnel: \(agent.controller.tunnelText) · Paired: \(agent.controller.devices.isEmpty ? "No" : "Yes") · App launch: \(agent.controller.launcher.isAvailable ? "Ready" : "Off")")
                        .font(.caption2)
                        .foregroundStyle(textMuted)
                }
                Spacer()
                Button(agent.controller.devices.isEmpty ? "Set up" : "Manage") {
                    showPairingSheet = true
                }
                .font(.caption.weight(.bold))
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(accentBlue.opacity(0.2), in: Capsule())
                .foregroundStyle(accentBlue)
            }
            .padding(14)
            .background(bgCard, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(strokeSubtle, lineWidth: 1))

            if !agent.controller.devices.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Button {
                            Task {
                                probeBusy = true
                                if let report = await agent.controller.probeLoopback() {
                                    probeResultText = report.summaryLine
                                } else {
                                    probeResultText = "Controller not initialized."
                                }
                                probeBusy = false
                            }
                        } label: {
                            HStack(spacing: 6) {
                                if probeBusy { ProgressView().controlSize(.mini).tint(.white) }
                                Text(probeBusy ? "Testing 10.7.0.1:49152…" : "Test Loopback / Cellular")
                                    .font(.caption.weight(.semibold))
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(bgField, in: Capsule())
                            .overlay(Capsule().stroke(strokeSubtle, lineWidth: 1))
                            .foregroundStyle(accentCyan)
                        }
                        .disabled(probeBusy)
                        Spacer()
                    }
                    if !probeResultText.isEmpty {
                        Text(probeResultText)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(textMuted)
                            .textSelection(.enabled)
                    }
                }
                .padding(12)
                .background(bgCard, in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(strokeSubtle, lineWidth: 1))
            }
        }
    }

    // MARK: - 5-Provider Model Section (Contextual Config)

    private var providerSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("MODEL (6 PROVIDERS)")
            VStack(alignment: .leading, spacing: 12) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(AIProvider.allCases) { p in
                            let selected = agent.prefs.provider == p
                            Button {
                                agent.prefs.provider = p
                                agent.applySettingsIfActive()
                            } label: {
                                Text(p.displayName)
                                    .font(.caption.weight(.bold))
                                    .padding(.horizontal, 13)
                                    .padding(.vertical, 8)
                                    .background(selected ? accentBlue : bgField, in: Capsule())
                                    .overlay(Capsule().stroke(selected ? accentBlue : strokeSubtle, lineWidth: 1))
                                    .foregroundStyle(selected ? .white : textMuted)
                            }
                        }
                    }
                }

                Text(agent.prefs.provider.subtitle)
                    .font(.caption)
                    .foregroundStyle(textMuted)

                providerFields
            }
            .padding(14)
            .background(bgCard, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(strokeSubtle, lineWidth: 1))
        }
    }

    @ViewBuilder
    private var providerFields: some View {
        switch agent.prefs.provider {
        case .geminiLive:
            secureField("Gemini API Key (AI Studio)", text: $agent.prefs.geminiKey)
            HStack(spacing: 8) {
                ForEach(["gemini-4-live", "gemini-live-1"], id: \.self) { m in
                    chipButton(m, selected: agent.prefs.geminiLiveModel == m) {
                        agent.prefs.geminiLiveModel = m
                    }
                }
            }
            Toggle(isOn: $agent.prefs.quietAfterActions) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Quiet after actions").font(.subheadline)
                    Text("On: Live speaks only when you ask a question. Off: it can say a short sentence after it acts.")
                        .font(.caption2).foregroundStyle(textMuted)
                }
            }
            .tint(accentGreen)
            HStack(spacing: 8) {
                Text("Keep-alive:").font(.caption).foregroundStyle(textMuted)
                chipButton("45s", selected: agent.prefs.liveIdleDisconnectSeconds == 45) {
                    agent.prefs.liveIdleDisconnectSeconds = 45
                }
                chipButton("10 min", selected: agent.prefs.liveIdleDisconnectSeconds == 600) {
                    agent.prefs.liveIdleDisconnectSeconds = 600
                }
            }

        case .openaiRealtime:
            secureField("OpenAI API Key (sk-…)", text: $agent.prefs.openaiKey)
            HStack(spacing: 8) {
                ForEach(["gpt-realtime-2.1", "gpt-realtime-2.1-mini", "gpt-realtime-2"], id: \.self) { m in
                    chipButton(m, selected: agent.prefs.openaiRealtimeModel == m) {
                        agent.prefs.openaiRealtimeModel = m
                    }
                }
            }
            Toggle(isOn: $agent.prefs.quietAfterActions) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Quiet after actions").font(.subheadline)
                    Text("On: Live speaks only when you ask a question. Off: it can say a short sentence after it acts.")
                        .font(.caption2).foregroundStyle(textMuted)
                }
            }
            .tint(accentGreen)
            Text("Uses the official OpenAI Realtime API (24 kHz voice + live screen + tools) with your OpenAI API key.")
                .font(.caption2).foregroundStyle(textMuted)

        case .chatgpt:
            HStack(spacing: 10) {
                Button {
                    Task {
                        authBusy = true
                        authStatus = "Opening ChatGPT sign-in…"
                        do {
                            let models = try await agent.chatGptAuth.signIn(newAccount: false)
                            authStatus = "Signed in (\(models.count) models loaded)"
                        } catch {
                            authStatus = error.localizedDescription
                        }
                        authBusy = false
                    }
                } label: {
                    Text(agent.prefs.chatGptSignedIn ? "Reconnect ChatGPT" : "Sign in with ChatGPT")
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(accentGreen, in: RoundedRectangle(cornerRadius: 10))
                        .foregroundStyle(.white)
                }
                .disabled(authBusy)

                if agent.prefs.chatGptSignedIn {
                    Button("Sign Out") {
                        Task { await agent.chatGptAuth.signOut(); authStatus = "Signed out" }
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(accentRed)
                }
            }
            if !authStatus.isEmpty {
                Text(authStatus).font(.caption2).foregroundStyle(textMuted)
            }
            chatGptPickers
            thinkingPicker

        case .deepseek:
            secureField("DeepSeek API Key", text: $agent.prefs.deepseekKey)
            HStack(spacing: 8) {
                ForEach(["deepseek-flash", "deepseek-chat"], id: \.self) { m in
                    chipButton(m, selected: agent.prefs.deepseekModel == m) {
                        agent.prefs.deepseekModel = m
                    }
                }
            }
            thinkingPicker

        case .geminiFlash:
            secureField("Gemini API Key (AI Studio)", text: $agent.prefs.geminiKey)
            plainField("Model", text: $agent.prefs.geminiFlashModel)
            thinkingPicker

        case .claude:
            plainField("Bridge URL (e.g. http://192.168.1.10:8765)", text: $agent.prefs.bridgeUrl)
            HStack(spacing: 8) {
                ForEach(["sonnet", "haiku", "opus"], id: \.self) { m in
                    chipButton(m, selected: agent.prefs.claudeModel == m) {
                        agent.prefs.claudeModel = m
                    }
                }
            }
        }
    }

    private var thinkingPicker: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Thinking").font(.caption.weight(.semibold)).foregroundStyle(textPrimary)
            HStack(spacing: 8) {
                ForEach(ThinkingMode.allCases) { mode in
                    chipButton(mode.title, selected: agent.prefs.thinkingMode == mode) {
                        agent.prefs.thinkingMode = mode
                    }
                }
            }
            Text(agent.prefs.thinkingMode.hint).font(.caption2).foregroundStyle(textMuted)
        }
    }

    // MARK: - Voice Section

    private var voiceSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("VOICE & SPEECH")
            VStack(alignment: .leading, spacing: 12) {
                Text("Listening Mode").font(.caption.weight(.semibold)).foregroundStyle(textPrimary)
                HStack(spacing: 8) {
                    ForEach(MicMode.allCases) { m in
                        chipButton(m.title, selected: agent.prefs.micMode == m) {
                            agent.prefs.micMode = m
                            agent.applySettingsIfActive()
                        }
                    }
                }
                Text(agent.prefs.micMode.hint).font(.caption2).foregroundStyle(textMuted)

                Divider().overlay(strokeSubtle)

                Text("Language").font(.caption.weight(.semibold)).foregroundStyle(textPrimary)
                HStack(spacing: 8) {
                    ForEach(LanguageMode.allCases) { mode in
                        chipButton(mode.title, selected: agent.prefs.languageMode == mode) {
                            agent.prefs.languageMode = mode
                            agent.applySettingsIfActive()
                        }
                    }
                }
                Text(agent.prefs.languageMode.hint).font(.caption2).foregroundStyle(textMuted)

                Divider().overlay(strokeSubtle)

                Text("Pause That Ends Your Sentence").font(.caption.weight(.semibold)).foregroundStyle(textPrimary)
                HStack(spacing: 8) {
                    ForEach([800, 1200, 1800, 2500], id: \.self) { ms in
                        let label = String(format: "%.1fs", Double(ms) / 1000.0)
                        chipButton(label, selected: agent.prefs.pauseMs == ms) {
                            agent.prefs.pauseMs = ms
                        }
                    }
                }

                Divider().overlay(strokeSubtle)

                Text("Spoken Replies").font(.caption.weight(.semibold)).foregroundStyle(textPrimary)
                HStack(spacing: 8) {
                    ForEach(TtsMode.allCases) { mode in
                        chipButton(mode.title, selected: agent.prefs.ttsMode == mode) {
                            agent.prefs.ttsMode = mode
                        }
                    }
                }
            }
            .padding(14)
            .background(bgCard, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(strokeSubtle, lineWidth: 1))
        }
    }

    // MARK: - Collapsible Routines, Notes, Options & Logs

    private var advancedSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation { showAdvanced.toggle() }
            } label: {
                HStack {
                    Text("Routines, Notes, Options & Logs")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(textMuted)
                    Spacer()
                    Image(systemName: showAdvanced ? "chevron.up" : "chevron.down")
                        .foregroundStyle(textMuted)
                }
                .padding(.vertical, 4)
            }

            if showAdvanced {
                VStack(alignment: .leading, spacing: 14) {
                    // Toggles
                    VStack(spacing: 10) {
                        Toggle("Instant URL & App Teleportation", isOn: $agent.prefs.teleportEnabled)
                        Toggle("960px Vision + Set-of-Marks (#N)", isOn: $agent.prefs.setOfMarks)
                        Toggle("Skill Macro Replay (0-LLM)", isOn: $agent.prefs.macroReplayEnabled)
                        Toggle("Phone Brain (Clipboard & OTP)", isOn: $agent.prefs.phoneBrainEnabled)
                        Toggle("Embedded Loopback Tunnel", isOn: $agent.prefs.useEmbeddedTunnel)
                    }
                    .font(.subheadline)
                    .tint(accentBlue)
                    .padding(14)
                    .background(bgCard, in: RoundedRectangle(cornerRadius: 16))
                    .overlay(RoundedRectangle(cornerRadius: 16).stroke(strokeSubtle, lineWidth: 1))

                    // Per-App Notes
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Per-App Personal Notes").font(.subheadline.weight(.bold)).foregroundStyle(textPrimary)
                        HStack(spacing: 8) {
                            plainField("App (or global)", text: $newNoteApp)
                            plainField("Note", text: $newNoteText)
                            Button("Save") {
                                agent.memory.setAppNote(app: newNoteApp, note: newNoteText)
                                newNoteApp = ""; newNoteText = ""
                            }
                            .font(.caption.weight(.bold))
                            .padding(.horizontal, 12).padding(.vertical, 9)
                            .background(accentBlue, in: RoundedRectangle(cornerRadius: 10))
                            .foregroundStyle(.white)
                        }
                        ForEach(Array(agent.memory.appNotes.keys.sorted()), id: \.self) { app in
                            HStack {
                                Text("\(app):").font(.caption.weight(.bold)).foregroundStyle(accentCyan)
                                Text(agent.memory.appNotes[app] ?? "").font(.caption).foregroundStyle(textMuted)
                                Spacer()
                                Button { agent.memory.setAppNote(app: app, note: "") } label: {
                                    Image(systemName: "trash").font(.caption).foregroundStyle(accentRed)
                                }
                            }
                        }
                    }
                    .padding(14)
                    .background(bgCard, in: RoundedRectangle(cornerRadius: 16))
                    .overlay(RoundedRectangle(cornerRadius: 16).stroke(strokeSubtle, lineWidth: 1))

                    // Saved Routines
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Saved Routines (\(agent.memory.macros.count))").font(.subheadline.weight(.bold)).foregroundStyle(textPrimary)
                        ForEach(agent.memory.macros) { macro in
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(macro.name).font(.caption.weight(.bold)).foregroundStyle(textPrimary)
                                    Text("\(macro.steps.count) steps · \(macro.runs) runs").font(.caption2).foregroundStyle(textMuted)
                                }
                                Spacer()
                                Button("Run") { agent.handle(macro.trigger) }
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(accentCyan)
                                Button { agent.memory.deleteMacro(id: macro.id) } label: {
                                    Image(systemName: "trash").font(.caption).foregroundStyle(accentRed)
                                }
                            }
                        }
                    }
                    .padding(14)
                    .background(bgCard, in: RoundedRectangle(cornerRadius: 16))
                    .overlay(RoundedRectangle(cornerRadius: 16).stroke(strokeSubtle, lineWidth: 1))

                    // Live Log
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Diagnostic Log").font(.subheadline.weight(.bold)).foregroundStyle(textPrimary)
                            Spacer()
                            Button("Copy") {
                                UIPasteboard.general.string = agent.logs.joined(separator: "\n")
                            }.font(.caption).foregroundStyle(accentCyan)
                        }
                        ForEach(agent.logs.suffix(25), id: \.self) { line in
                            Text(line)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(textMuted)
                        }
                    }
                    .padding(14)
                    .background(bgCard, in: RoundedRectangle(cornerRadius: 16))
                    .overlay(RoundedRectangle(cornerRadius: 16).stroke(strokeSubtle, lineWidth: 1))
                }
            }
        }
    }

    // MARK: - Helpers

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.bold))
            .tracking(0.8)
            .foregroundStyle(textMuted)
    }

    private func chipButton(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(selected ? accentBlue : bgField, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(selected ? accentBlue : strokeSubtle, lineWidth: 1))
                .foregroundStyle(selected ? .white : textMuted)
        }
    }

    private func plainField(_ placeholder: String, text: Binding<String>) -> some View {
        TextField(placeholder, text: text)
            .font(.caption)
            .foregroundStyle(textPrimary)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .padding(10)
            .background(bgField, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(strokeSubtle, lineWidth: 1))
    }

    private func secureField(_ placeholder: String, text: Binding<String>) -> some View {
        SecureField(placeholder, text: text)
            .font(.caption)
            .foregroundStyle(textPrimary)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .padding(10)
            .background(bgField, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(strokeSubtle, lineWidth: 1))
    }
}

// MARK: - ChatGPT model and reasoning pickers

extension ContentView {
    @ViewBuilder
    var chatGptPickers: some View {
        let prefs = agent.prefs
        let models = prefs.chatGptModels
        let model = prefs.chatGptModel
        let info = models.first { $0.id == model }
        let efforts = prefs.chatGptAllowedEfforts(model)
        let effort = prefs.chatGptEffectiveEffort(model)

        VStack(alignment: .leading, spacing: 6) {
            Text("Model").font(.caption.weight(.bold)).foregroundStyle(.secondary)
            Menu {
                ForEach(models) { m in
                    Button {
                        agent.prefs.chatGptModel = m.id
                    } label: {
                        if m.id == model { Label(m.name, systemImage: "checkmark") } else { Text(m.name) }
                    }
                }
                if models.isEmpty {
                    Text(prefs.chatGptSignedIn ? "No model list yet. Tap Refresh list." : "Sign in to load your model list.")
                }
            } label: {
                pickerLabel(info?.name ?? model)
            }
            if let info, !info.description.isEmpty {
                Text(info.description).font(.caption2).foregroundStyle(.secondary)
            } else if info == nil, !models.isEmpty {
                Text("This model is not in your list.").font(.caption2).foregroundStyle(.orange)
            }
            HStack(spacing: 8) {
                TextField("Other model id", text: $customModel)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.caption)
                    .padding(8)
                    .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                Button("Use") {
                    let id = customModel.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !id.isEmpty { agent.prefs.chatGptModel = id; customModel = "" }
                }
                .font(.caption.weight(.semibold))
                .disabled(customModel.trimmingCharacters(in: .whitespaces).isEmpty)
            }

            Text("Reasoning").font(.caption.weight(.bold)).foregroundStyle(.secondary).padding(.top, 4)
            Menu {
                ForEach(efforts, id: \.self) { e in
                    Button {
                        agent.prefs.chatGptEfforts[model] = e
                    } label: {
                        if e == effort { Label(Self.effortLabel(e), systemImage: "checkmark") } else { Text(Self.effortLabel(e)) }
                    }
                }
            } label: {
                pickerLabel(Self.effortLabel(effort))
            }
            Text("Higher levels think longer, so each phone step takes more time.")
                .font(.caption2).foregroundStyle(.secondary)

            if prefs.chatGptSignedIn {
                Button {
                    Task {
                        refreshingModels = true
                        do {
                            let list = try await agent.chatGptAuth.refreshModels()
                            authStatus = "\(list.count) models loaded"
                        } catch {
                            authStatus = error.localizedDescription
                        }
                        refreshingModels = false
                    }
                } label: {
                    HStack(spacing: 6) {
                        if refreshingModels { ProgressView().controlSize(.mini) }
                        Text(refreshingModels ? "Refreshing…" : "Refresh list")
                    }
                    .font(.caption.weight(.semibold))
                }
                .disabled(refreshingModels)
                .padding(.top, 2)
            }
        }
    }

    static func effortLabel(_ e: String) -> String {
        e == "xhigh" ? "Extra high" : e.prefix(1).uppercased() + e.dropFirst()
    }

    func pickerLabel(_ text: String) -> some View {
        HStack {
            Text(text).font(.subheadline).foregroundStyle(.white)
            Spacer()
            Image(systemName: "chevron.up.chevron.down").font(.caption).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.white.opacity(0.08)))
    }
}
