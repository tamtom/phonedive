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
    @State private var showReplyInbox = false
    @State private var showAdvanced = false
    @State private var showLogs = false
    @State private var authBusy = false
    @State private var authStatus = ""
    @State private var skydiveAuthBusy = false
    @State private var skydiveAuthStatus = ""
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
    @State private var micDenied = AVAudioApplication.shared.recordPermission == .denied
    @State private var showKeyEntry = false
    @State private var showOtherLanguage = false
    @State private var openRouterKeyDraft = ""
    @State private var openRouterPick: OpenRouterPickTarget?
    @State private var openRouterStatus = ""
    @State private var refreshingOpenRouter = false
    @State private var testingOpenRouterModel = false
    @State private var openRouterProbeText = ""
    @State private var openRouterProbeOK: Bool?
    @State private var showKeyboardLayoutSheet = false
    @State private var otherLanguageCode = ""
    @Environment(\.scenePhase) private var scenePhase

    /// The text for a key in the interface language. Reading the language here makes the view update when it changes.
    private func t(_ key: String) -> String { agent.loc(key) }

    private func f(_ key: String, _ args: CVarArg...) -> String {
        String(format: agent.loc(key), arguments: args)
    }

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
                        if let err = agent.errorBanner, !err.isEmpty {
                            errorCard(err)
                        }
                    } else {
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

                        if !agent.prefs.dismissedShortcutTip {
                            oneTapShortcutTipCard
                        }

                        starterSuggestionsCard
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 12)
                .padding(.bottom, 32)
                .animation(.snappy, value: needsOnboarding)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .onAppear { refreshMicState() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                refreshMicState()
                Task { await agent.resumePhoneControl() }
            }
        }
        .sheet(isPresented: $showPairingSheet, onDismiss: { refreshMicState() }) {
            PairingSheet(agent: agent)
        }
        .sheet(isPresented: $showSettingsSheet) {
            settingsSheet
        }
        .sheet(isPresented: $showReplyInbox) {
            ReplyInboxSheet(agent: agent)
        }
    }

    // MARK: - First-time setup

    /// The setup shows one step at a time. The main screen shows only after the last step.
    private enum SetupStep { case microphone, ai, pairing }

    private func refreshMicState() {
        let permission = AVAudioApplication.shared.recordPermission
        micGranted = permission == .granted
        micDenied = permission == .denied
    }

    /// The steps in order, easiest first. Type Only mode needs no microphone.
    private var setupSteps: [(step: SetupStep, done: Bool)] {
        #if DEBUG
        // A test launch with PD_SETUP_PREVIEW=0, 1 or 2 shows the setup at that step.
        if let raw = ProcessInfo.processInfo.environment["PD_SETUP_PREVIEW"], let at = Int(raw) {
            return [SetupStep.microphone, .ai, .pairing].enumerated().map { ($1, $0 < at) }
        }
        #endif
        var steps: [(step: SetupStep, done: Bool)] = []
        if agent.prefs.micMode != .type {
            steps.append((.microphone, micGranted))
        }
        steps.append((.ai, agent.prefs.hasActiveCredentials))
        // Before the controller loads its records, the pairing state is not known.
        steps.append((.pairing, !agent.controller.initialized || !agent.controller.devices.isEmpty))
        return steps
    }

    private var needsOnboarding: Bool {
        !agent.sessionActive && setupSteps.contains { !$0.done }
    }

    private func setupTitle(_ step: SetupStep) -> String {
        switch step {
        case .microphone: t("setup.mic.title")
        case .ai: t("setup.ai.title")
        case .pairing: t("setup.pair.title")
        }
    }

    private var setupChecklistCard: some View {
        let steps = setupSteps
        let current = steps.firstIndex { !$0.done } ?? 0
        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(t("setup.title"))
                    .font(.title3.weight(.bold))
                    .foregroundStyle(textPrimary)
                Text(f("setup.step_of", current + 1, steps.count))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(textMuted)
            }
            HStack(spacing: 6) {
                ForEach(steps.indices, id: \.self) { i in
                    Capsule()
                        .fill(steps[i].done ? accentGreen : (i == current ? accentBlue : strokeSubtle))
                        .frame(height: 4)
                }
            }
            ForEach(steps.indices, id: \.self) { i in
                if i == current {
                    currentSetupStep(steps[i].step)
                } else {
                    HStack(spacing: 10) {
                        Image(systemName: steps[i].done ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(steps[i].done ? accentGreen : strokeSubtle)
                        Text(setupTitle(steps[i].step))
                            .font(.subheadline)
                            .foregroundStyle(textMuted)
                        Spacer()
                    }
                }
            }
        }
        .padding(16)
        .background(bgCard, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(strokeSubtle, lineWidth: 1))
    }

    @ViewBuilder private func currentSetupStep(_ step: SetupStep) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(setupTitle(step))
                .font(.headline)
                .foregroundStyle(textPrimary)
            switch step {
            case .microphone:
                setupDetail(micDenied
                    ? t("setup.mic.denied_detail")
                    : t("setup.mic.detail"))
                setupPrimaryButton(micDenied ? t("setup.open_settings") : t("setup.allow_mic")) {
                    if micDenied {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    } else {
                        Task {
                            _ = await AVAudioApplication.requestRecordPermission()
                            refreshMicState()
                        }
                    }
                }
                if micDenied {
                    setupLinkButton(t("setup.type_instead")) {
                        agent.prefs.micMode = .type
                    }
                }
            case .ai:
                setupDetail(t("setup.ai.detail"))
                setupPrimaryButton(authBusy ? t("setup.opening") : t("setup.sign_in_chatgpt")) {
                    Task {
                        authBusy = true
                        authStatus = ""
                        do {
                            _ = try await agent.chatGptAuth.signIn(newAccount: false)
                            agent.prefs.provider = .chatgpt
                        } catch {
                            authStatus = error.localizedDescription
                        }
                        authBusy = false
                    }
                }
                .disabled(authBusy)
                if !authStatus.isEmpty {
                    Text(authStatus).font(.caption).foregroundStyle(accentRed)
                }
                if showKeyEntry {
                    HStack(spacing: 8) {
                        secureField(t("setup.paste_gemini"), text: $inlineGeminiKey)
                        Button(t("common.save")) {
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
                    setupLinkButton(t("setup.get_key")) {
                        if let url = URL(string: "https://aistudio.google.com/apikey") {
                            UIApplication.shared.open(url)
                        }
                    }
                } else {
                    setupLinkButton(t("setup.use_skydive")) {
                        Task {
                            skydiveAuthBusy = true
                            authStatus = ""
                            do {
                                try await agent.skydiveAuth.signIn(newAccount: false)
                                agent.prefs.provider = .skydive
                            } catch {
                                authStatus = error.localizedDescription
                            }
                            skydiveAuthBusy = false
                        }
                    }
                    .disabled(skydiveAuthBusy)
                    setupLinkButton(t("setup.use_gemini")) {
                        withAnimation(.snappy) { showKeyEntry = true }
                    }
                }
            case .pairing:
                setupDetail(t("setup.pair.detail"))
                setupPrimaryButton(t("setup.start_pairing")) { showPairingSheet = true }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(bgField, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(accentBlue.opacity(0.5), lineWidth: 1))
    }

    private func setupDetail(_ text: String) -> some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(textMuted)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func setupPrimaryButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.bold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background(accentBlue, in: RoundedRectangle(cornerRadius: 12))
                .foregroundStyle(.white)
        }
        .buttonStyle(.plain)
    }

    private func setupLinkButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(accentCyan)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
        }
        .buttonStyle(.plain)
    }

    private var oneTapShortcutTipCard: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "bolt.circle.fill")
                .font(.title3)
                .foregroundStyle(accentCyan)
            VStack(alignment: .leading, spacing: 3) {
                Text(t("tip.title"))
                    .font(.caption.weight(.bold))
                    .foregroundStyle(textPrimary)
                Text(t("tip.body"))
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
        let suggestions: [(icon: String, text: String)] = [
            ("play.rectangle.fill", t("starter.youtube")),
            ("battery.75percent", t("starter.battery")),
            ("gearshape.fill", t("starter.settings")),
            ("message.fill", t("starter.whatsapp"))
        ]
        return VStack(alignment: .leading, spacing: 10) {
            sectionTitle(t("starter.title"))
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
                        appLanguageSection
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
            .navigationTitle(t("common.settings"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(t("common.done")) { showSettingsSheet = false }
                }
            }
            .preferredColorScheme(.dark)
        }
        .sheet(item: $openRouterPick) { target in
            openRouterPickerSheet(for: target)
        }
        .sheet(isPresented: $showKeyboardLayoutSheet) {
            KeyboardLayoutPickerSheet(
                selectedID: agent.prefs.keyboardLayoutID,
                t: { agent.loc($0) },
                onSelect: { id in
                    agent.prefs.keyboardLayoutID = id
                }
            )
        }
    }

    private var startupSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle(t("section.startup"))
            VStack(spacing: 10) {
                Toggle(isOn: $agent.prefs.autoStartOnOpen) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t("startup.auto_title")).font(.subheadline)
                        Text(t("startup.auto_hint"))
                            .font(.caption2).foregroundStyle(textMuted)
                    }
                }
                Divider().overlay(strokeSubtle)
                Toggle(isOn: $agent.prefs.keepTunnelWhenStopped) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t("startup.vpn_title")).font(.subheadline)
                        Text(t("startup.vpn_hint"))
                            .font(.caption2).foregroundStyle(textMuted)
                    }
                }
                Divider().overlay(strokeSubtle)
                Toggle(isOn: $agent.prefs.quietAutoEnd) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t("startup.quiet_title")).font(.subheadline)
                        Text(t("startup.quiet_hint"))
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

    // MARK: - App language & audio language

    /// The display name of the audio input language, for example "English" or "Español".
    private var voiceLanguageTitle: String {
        VoiceLanguages.displayName(for: agent.prefs.languageMode, autoLabel: t("lang.auto"))
    }

    private var appLanguageSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle(t("section.app_language"))
            HStack(spacing: 8) {
                ForEach(AppLanguage.allCases) { language in
                    let selected = agent.prefs.appLanguage == language
                    Button {
                        withAnimation(.snappy) { agent.prefs.appLanguage = language }
                        agent.appLanguageDidChange()
                    } label: {
                        Text(language.nativeTitle)
                            .font(.subheadline.weight(.bold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                            .background(selected ? accentBlue : bgField, in: Capsule())
                            .overlay(Capsule().stroke(selected ? accentBlue : strokeSubtle, lineWidth: 1))
                            .foregroundStyle(selected ? .white : textMuted)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(6)
            .background(bgCard, in: RoundedRectangle(cornerRadius: 20))
            .overlay(RoundedRectangle(cornerRadius: 20).stroke(strokeSubtle, lineWidth: 1))
        }
    }

    private var audioLanguagePicker: some View {
        let current = VoiceLanguages.normalize(agent.prefs.languageMode)
        let isPreset = VoiceLanguages.presets.contains { $0.code == current }
        return VStack(alignment: .leading, spacing: 8) {
            Text(t("voice.language_label")).font(.caption.weight(.semibold)).foregroundStyle(textPrimary)
            Menu {
                ForEach(VoiceLanguages.presets) { option in
                    Button {
                        setVoiceLanguage(option.code)
                    } label: {
                        let name = option.code == VoiceLanguages.autoCode ? t("lang.auto") : option.nativeName
                        if option.code == current { Label(name, systemImage: "checkmark") } else { Text(name) }
                    }
                }
                Divider()
                Button {
                    otherLanguageCode = isPreset ? "" : current
                    showOtherLanguage = true
                } label: {
                    if isPreset { Text(t("lang.other")) } else { Label(t("lang.other"), systemImage: "checkmark") }
                }
            } label: {
                pickerLabel(voiceLanguageTitle)
            }
            Text(current == VoiceLanguages.autoCode
                 ? t("lang.hint.auto")
                 : f("lang.hint.locked", VoiceLanguages.displayName(for: current, autoLabel: t("lang.auto"))))
                .font(.caption2)
                .foregroundStyle(textMuted)
        }
        .alert(t("lang.other_title"), isPresented: $showOtherLanguage) {
            TextField(t("lang.other_placeholder"), text: $otherLanguageCode)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button(t("common.use")) {
                let code = otherLanguageCode.trimmingCharacters(in: .whitespacesAndNewlines)
                if !code.isEmpty { setVoiceLanguage(code) }
            }
            Button(t("common.cancel"), role: .cancel) {}
        } message: {
            Text(t("lang.other_message"))
        }
    }

    private func setVoiceLanguage(_ code: String) {
        agent.prefs.languageMode = VoiceLanguages.normalize(code)
        agent.applySettingsIfActive()
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("PhoneDive")
                    .font(.system(size: 28, weight: .bold, design: .rounded))
                    .foregroundStyle(textPrimary)
                Text(t("header.tagline"))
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
                        Text(agent.controller.connecting ? t("header.connecting")
                             : agent.controller.isReady ? t("header.live")
                             : (agent.controller.devices.isEmpty ? t("header.set_up") : t("header.ready")))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(textPrimary)
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7)
                    .background(bgCard, in: Capsule())
                    .overlay(Capsule().stroke(strokeSubtle, lineWidth: 1))
                }
                Button {
                    showReplyInbox = true
                } label: {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: "bubble.left.and.bubble.right.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(textPrimary)
                            .frame(width: 34, height: 34)
                            .background(bgCard, in: Circle())
                            .overlay(Circle().stroke(strokeSubtle, lineWidth: 1))
                        if !ReplyInboxStore.shared.items.isEmpty {
                            Circle()
                                .fill(accentCyan)
                                .frame(width: 8, height: 8)
                                .offset(x: 1, y: -1)
                        }
                    }
                }
                .accessibilityLabel(t("inbox.title"))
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
                .accessibilityLabel(t("common.settings"))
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
                    Text("\(agent.prefs.provider.displayName) · \(agent.prefs.micMode.title) · \(voiceLanguageTitle)")
                        .font(.caption)
                        .foregroundStyle(textMuted)
                    if agent.controller.receivedFrames > 0 {
                        let via = agent.controller.lastTransportMode.isEmpty ? "" : " · \(agent.controller.lastTransportMode)"
                        let axTag = (agent.prefs.uiTreeEnabled && agent.controller.uiTree.isAvailable) ? " · UI Tree" : ""
                        Text(f("hero.vision_active", agent.controller.receivedFrames, via + axTag))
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
                        Text(agent.starting ? (agent.controller.connecting ? t("status.connecting_iphone") : t("status.starting"))
                             : (agent.sessionActive ? t("hero.stop") : t("hero.start")))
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
            TextField(t("command.placeholder"), text: $quickCommand)
                .focused($commandFocused)
                .onChange(of: agent.focusCommandToken) { _, _ in commandFocused = true }
                .font(.subheadline)
                .foregroundStyle(textPrimary)
                .submitLabel(.go)
                .onSubmit { submitQuickCommand() }

            Button(t("common.run")) { submitQuickCommand() }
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
        let lang = agent.uiLang(for: question)
        let deadline = agent.pendingConfirmDeadline
        let total = agent.pendingConfirmDuration ?? 0
        return TimelineView(.periodic(from: .now, by: 0.1)) { timeline in
            let remaining = deadline.map { max(0, $0.timeIntervalSince(timeline.date)) } ?? 0
            let frac = (total > 0 && deadline != nil) ? min(1, max(0, remaining / total)) : 0
            let secLeft = Int(ceil(remaining))
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: "shield.lefthalf.filled")
                        .foregroundStyle(.orange)
                    Text(t("confirm.required"))
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.orange)
                    Spacer()
                    if deadline != nil, total > 0 {
                        Text("\(secLeft)s")
                            .font(.caption.monospacedDigit().weight(.bold))
                            .foregroundStyle(.orange)
                    }
                }
                Text(question)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(textPrimary)
                if deadline != nil, total > 0 {
                    VStack(alignment: .leading, spacing: 6) {
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.12))
                                Capsule()
                                    .fill(LinearGradient(colors: [.orange, accentRed], startPoint: .leading, endPoint: .trailing))
                                    .frame(width: max(2, geo.size.width * frac))
                            }
                        }
                        .frame(height: 6)
                        Text(L10n.f("confirm.auto_proceed_hint", lang: lang, secLeft))
                            .font(.caption)
                            .foregroundStyle(.orange.opacity(0.95))
                    }
                }
                HStack(spacing: 10) {
                    Button {
                        agent.resolveConfirm(false)
                    } label: {
                        Text(deadline != nil ? L10n.t("confirm.cancel", lang: lang) : Prompt.no(lang: lang))
                            .font(.subheadline.weight(.bold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(accentRed, in: RoundedRectangle(cornerRadius: 12))
                            .foregroundStyle(.white)
                    }
                    Button {
                        agent.resolveConfirm(true)
                    } label: {
                        Text(deadline != nil ? L10n.t("confirm.proceed_now", lang: lang) : Prompt.yes(lang: lang))
                            .font(.subheadline.weight(.bold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(accentGreen, in: RoundedRectangle(cornerRadius: 12))
                            .foregroundStyle(.white)
                    }
                }
            }
            .padding(14)
            .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.orange.opacity(0.5), lineWidth: 1))
        }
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
                        Label(t("common.copy"), systemImage: "doc.on.doc").font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .tint(accentCyan)

                    Button {
                        agent.speaker.speak(ans, force: true)
                    } label: {
                        Label(t("answer.speak"), systemImage: "speaker.wave.2.fill").font(.caption.weight(.semibold))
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
            sectionTitle(t("phone.title"))
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(agent.controller.isReady ? t("phone.connected") : agent.controller.statusMessage)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(textPrimary)
                    Text(f("phone.status_line", agent.controller.tunnelText, agent.controller.devices.isEmpty ? t("common.no") : t("common.yes"), agent.controller.launcher.isAvailable ? t("status.ready") : t("tunnel.off")))
                        .font(.caption2)
                        .foregroundStyle(textMuted)
                }
                Spacer()
                Button(agent.controller.devices.isEmpty ? t("header.set_up") : t("phone.manage")) {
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
                                    probeResultText = t("ctrl.not_initialized") + "."
                                }
                                probeBusy = false
                            }
                        } label: {
                            HStack(spacing: 6) {
                                if probeBusy { ProgressView().controlSize(.mini).tint(.white) }
                                Text(probeBusy ? t("phone.testing") : t("phone.test"))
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
            sectionTitle(f("section.model", AIProvider.allCases.count))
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

                if !agent.prefs.provider.isLive {
                    Divider().overlay(strokeSubtle)
                    backupFailoverMenu
                }
            }
            .padding(14)
            .background(bgCard, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(strokeSubtle, lineWidth: 1))
        }
    }

    @ViewBuilder
    private var providerFields: some View {
        switch agent.prefs.provider {
        case .skydive:
            HStack(spacing: 10) {
                Button {
                    Task {
                        skydiveAuthBusy = true
                        skydiveAuthStatus = t("skydive.opening")
                        do {
                            try await agent.skydiveAuth.signIn(newAccount: false)
                            skydiveAuthStatus = t("skydive.signed_in")
                        } catch {
                            skydiveAuthStatus = error.localizedDescription
                        }
                        skydiveAuthBusy = false
                    }
                } label: {
                    Text(agent.prefs.skydiveSignedIn ? t("skydive.reconnect") : t("skydive.sign_in"))
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(accentGreen, in: RoundedRectangle(cornerRadius: 10))
                        .foregroundStyle(.white)
                }
                .disabled(skydiveAuthBusy)

                if agent.prefs.skydiveSignedIn {
                    Button(t("chatgpt.sign_out")) {
                        agent.skydiveAuth.signOut()
                        skydiveAuthStatus = t("chatgpt.signed_out")
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(accentRed)
                }
            }
            if !skydiveAuthStatus.isEmpty {
                Text(skydiveAuthStatus).font(.caption2).foregroundStyle(textMuted)
            }
            Text(t("skydive.note"))
                .font(.caption2)
                .foregroundStyle(textMuted)

        case .geminiLive:
            secureField(t("field.gemini_key"), text: $agent.prefs.geminiKey)
            HStack(spacing: 8) {
                ForEach(["gemini-4-live", "gemini-live-1"], id: \.self) { m in
                    chipButton(m, selected: agent.prefs.geminiLiveModel == m) {
                        agent.prefs.geminiLiveModel = m
                        agent.applySettingsIfActive()
                    }
                }
            }
            Text(t("live.reasoning")).font(.caption).foregroundStyle(textMuted)
            HStack(spacing: 8) {
                ForEach(["MINIMAL", "LOW", "MEDIUM"], id: \.self) { level in
                    chipButton(t("live." + level), selected: agent.prefs.geminiLiveReasoning == level) {
                        agent.prefs.geminiLiveReasoning = level
                        agent.applySettingsIfActive()
                    }
                }
            }
            Toggle(isOn: $agent.prefs.quietAfterActions) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(t("quiet.title")).font(.subheadline)
                    Text(t("quiet.hint"))
                        .font(.caption2).foregroundStyle(textMuted)
                }
            }
            .tint(accentGreen)
            HStack(spacing: 8) {
                Text(t("keepalive.label")).font(.caption).foregroundStyle(textMuted)
                chipButton(t("keepalive.45"), selected: agent.prefs.liveIdleDisconnectSeconds == 45) {
                    agent.prefs.liveIdleDisconnectSeconds = 45
                }
                chipButton(t("keepalive.10m"), selected: agent.prefs.liveIdleDisconnectSeconds == 600) {
                    agent.prefs.liveIdleDisconnectSeconds = 600
                }
            }

        case .openaiRealtime:
            secureField(t("field.openai_key"), text: $agent.prefs.openaiKey)
            HStack(spacing: 8) {
                ForEach(["gpt-realtime-2.1", "gpt-realtime-2.1-mini", "gpt-realtime-2"], id: \.self) { m in
                    chipButton(m, selected: agent.prefs.openaiRealtimeModel == m) {
                        agent.prefs.openaiRealtimeModel = m
                    }
                }
            }
            Toggle(isOn: $agent.prefs.quietAfterActions) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(t("quiet.title")).font(.subheadline)
                    Text(t("quiet.hint"))
                        .font(.caption2).foregroundStyle(textMuted)
                }
            }
            .tint(accentGreen)
            Text(t("openai.note"))
                .font(.caption2).foregroundStyle(textMuted)

        case .chatgpt:
            HStack(spacing: 10) {
                Button {
                    Task {
                        authBusy = true
                        authStatus = t("chatgpt.opening")
                        do {
                            let models = try await agent.chatGptAuth.signIn(newAccount: false)
                            authStatus = f("chatgpt.signed_in", models.count)
                        } catch {
                            authStatus = error.localizedDescription
                        }
                        authBusy = false
                    }
                } label: {
                    Text(agent.prefs.chatGptSignedIn ? t("chatgpt.reconnect") : t("setup.sign_in_chatgpt"))
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(accentGreen, in: RoundedRectangle(cornerRadius: 10))
                        .foregroundStyle(.white)
                }
                .disabled(authBusy)

                if agent.prefs.chatGptSignedIn {
                    Button(t("chatgpt.sign_out")) {
                        Task { await agent.chatGptAuth.signOut(); authStatus = t("chatgpt.signed_out") }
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
            Link(t("skydive.desktop"), destination: URL(string: "https://help.openai.com/en/articles/20001745-using-skydive-on-mac-and-windows")!)
                .font(.caption)

        case .deepseek:
            secureField(t("field.deepseek_key"), text: $agent.prefs.deepseekKey)
            HStack(spacing: 8) {
                ForEach(["deepseek-flash", "deepseek-chat"], id: \.self) { m in
                    chipButton(m, selected: agent.prefs.deepseekModel == m) {
                        agent.prefs.deepseekModel = m
                    }
                }
            }
            thinkingPicker

        case .geminiFlash:
            secureField(t("field.gemini_key"), text: $agent.prefs.geminiKey)
            plainField(t("field.model"), text: $agent.prefs.geminiFlashModel)
            thinkingPicker

        case .claude:
            plainField(t("field.bridge_url"), text: $agent.prefs.bridgeUrl)
            HStack(spacing: 8) {
                ForEach(["sonnet", "haiku", "opus"], id: \.self) { m in
                    chipButton(m, selected: agent.prefs.claudeModel == m) {
                        agent.prefs.claudeModel = m
                    }
                }
            }

        case .openrouter:
            openRouterFields
        }
    }

    private var thinkingPicker: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(t("thinking.label")).font(.caption.weight(.semibold)).foregroundStyle(textPrimary)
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
            sectionTitle(t("section.voice"))
            VStack(alignment: .leading, spacing: 12) {
                Text(t("voice.listening_mode")).font(.caption.weight(.semibold)).foregroundStyle(textPrimary)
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

                Text(t("busy.label")).font(.caption.weight(.semibold)).foregroundStyle(textPrimary)
                HStack(spacing: 8) {
                    ForEach(BusyMode.allCases) { mode in
                        chipButton(mode.title, selected: agent.prefs.busyMode == mode) {
                            agent.prefs.busyMode = mode
                        }
                    }
                }
                Text(agent.prefs.busyMode.hint).font(.caption2).foregroundStyle(textMuted)

                Divider().overlay(strokeSubtle)

                audioLanguagePicker

                Divider().overlay(strokeSubtle)

                VStack(alignment: .leading, spacing: 6) {
                    Text(t("keyboard.title")).font(.caption.weight(.semibold)).foregroundStyle(textPrimary)
                    Button { showKeyboardLayoutSheet = true } label: {
                        let chosen = TypingLayout.selected(agent.prefs.keyboardLayoutID)
                        pickerLabel(chosen.id == TypingLayout.screen.id ? t("keyboard.on_screen") : chosen.name)
                    }
                    .buttonStyle(.plain)
                    Text(t("keyboard.hint")).font(.caption2).foregroundStyle(textMuted)
                }

                Divider().overlay(strokeSubtle)

                Text(t("voice.pause_title")).font(.caption.weight(.semibold)).foregroundStyle(textPrimary)
                HStack(spacing: 8) {
                    ForEach([800, 1200, 1800, 2500], id: \.self) { ms in
                        let label = f("voice.pause_chip", Double(ms) / 1000.0)
                        chipButton(label, selected: agent.prefs.pauseMs == ms) {
                            agent.prefs.pauseMs = ms
                        }
                    }
                }

                Divider().overlay(strokeSubtle)

                Text(t("voice.spoken_replies")).font(.caption.weight(.semibold)).foregroundStyle(textPrimary)
                HStack(spacing: 8) {
                    ForEach(TtsMode.allCases) { mode in
                        chipButton(mode.title, selected: agent.prefs.ttsMode == mode) {
                            agent.prefs.ttsMode = mode
                            if mode == .neural {
                                NeuralReplyVoice.shared.prepareDownload()
                            }
                        }
                    }
                }
                if agent.prefs.ttsMode == .neural {
                    Text(NeuralReplyVoice.shared.statusNote)
                        .font(.caption2)
                        .foregroundStyle(NeuralReplyVoice.shared.state == .ready ? accentGreen : textMuted)
                }
                if agent.prefs.ttsMode != .off {
                    Toggle(t("voice.listen_while_speaking"), isOn: $agent.prefs.listenWhileSpeaking)
                        .font(.caption.weight(.semibold))
                        .tint(accentBlue)
                    Text(t("voice.listen_while_speaking_hint"))
                        .font(.caption2)
                        .foregroundStyle(textMuted)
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
                    Text(t("adv.title"))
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
                        #if !targetEnvironment(simulator)
                        Toggle(t("adv.share_display"), isOn: $agent.prefs.shareDisplay)
                            .disabled(agent.sessionActive || agent.starting)
                        Text(t("adv.share_hint")).font(.caption2).foregroundStyle(textMuted)
                        #endif
                        Toggle(t("adv.ui_tree"), isOn: $agent.prefs.uiTreeEnabled)
                            .onChange(of: agent.prefs.uiTreeEnabled) { _, on in
                                agent.controller.uiTreeEnabled = on
                            }
                        Toggle(t("adv.teleport"), isOn: $agent.prefs.teleportEnabled)
                        Toggle(t("adv.som"), isOn: $agent.prefs.setOfMarks)
                        Toggle(t("adv.macro"), isOn: $agent.prefs.macroReplayEnabled)
                        Toggle(t("adv.brain"), isOn: $agent.prefs.phoneBrainEnabled)
                        Toggle(t("adv.tunnel"), isOn: $agent.prefs.useEmbeddedTunnel)
                    }
                    .font(.subheadline)
                    .tint(accentBlue)
                    .padding(14)
                    .background(bgCard, in: RoundedRectangle(cornerRadius: 16))
                    .overlay(RoundedRectangle(cornerRadius: 16).stroke(strokeSubtle, lineWidth: 1))

                    // Per-App Notes
                    VStack(alignment: .leading, spacing: 10) {
                        Text(t("adv.notes_title")).font(.subheadline.weight(.bold)).foregroundStyle(textPrimary)
                        HStack(spacing: 8) {
                            plainField(t("adv.app_field"), text: $newNoteApp)
                            plainField(t("common.note"), text: $newNoteText)
                            Button(t("common.save")) {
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
                        Text(f("adv.routines", agent.memory.macros.count)).font(.subheadline.weight(.bold)).foregroundStyle(textPrimary)
                        ForEach(agent.memory.macros) { macro in
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(macro.name).font(.caption.weight(.bold)).foregroundStyle(textPrimary)
                                    Text(f("adv.routine_meta", macro.steps.count, macro.runs)).font(.caption2).foregroundStyle(textMuted)
                                }
                                Spacer()
                                Button(t("common.run")) { agent.handle(macro.trigger) }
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
                            Text(t("adv.log")).font(.subheadline.weight(.bold)).foregroundStyle(textPrimary)
                            Spacer()
                            Button(t("common.copy")) {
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
            Text(t("field.model")).font(.caption.weight(.bold)).foregroundStyle(.secondary)
            Menu {
                ForEach(models) { m in
                    Button {
                        agent.prefs.chatGptModel = m.id
                    } label: {
                        if m.id == model { Label(m.name, systemImage: "checkmark") } else { Text(m.name) }
                    }
                }
                if models.isEmpty {
                    Text(prefs.chatGptSignedIn ? t("gpt.no_list_signed_in") : t("gpt.sign_in_to_load"))
                }
            } label: {
                pickerLabel(info?.name ?? model)
            }
            if let info, !info.description.isEmpty {
                Text(info.description).font(.caption2).foregroundStyle(.secondary)
            } else if info == nil, !models.isEmpty {
                Text(t("gpt.not_in_list")).font(.caption2).foregroundStyle(.orange)
            }
            HStack(spacing: 8) {
                TextField(t("gpt.other_id"), text: $customModel)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.caption)
                    .padding(8)
                    .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                Button(t("common.use")) {
                    let id = customModel.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !id.isEmpty { agent.prefs.chatGptModel = id; customModel = "" }
                }
                .font(.caption.weight(.semibold))
                .disabled(customModel.trimmingCharacters(in: .whitespaces).isEmpty)
            }

            Text(t("gpt.reasoning")).font(.caption.weight(.bold)).foregroundStyle(.secondary).padding(.top, 4)
            Menu {
                ForEach(efforts, id: \.self) { e in
                    Button {
                        agent.prefs.chatGptEfforts[model] = e
                    } label: {
                        if e == effort { Label(effortLabel(e), systemImage: "checkmark") } else { Text(effortLabel(e)) }
                    }
                }
            } label: {
                pickerLabel(effortLabel(effort))
            }
            Text(t("gpt.effort_hint"))
                .font(.caption2).foregroundStyle(.secondary)

            if prefs.chatGptSignedIn {
                Button {
                    Task {
                        refreshingModels = true
                        do {
                            let list = try await agent.chatGptAuth.refreshModels()
                            authStatus = f("gpt.models_loaded", list.count)
                        } catch {
                            authStatus = error.localizedDescription
                        }
                        refreshingModels = false
                    }
                } label: {
                    HStack(spacing: 6) {
                        if refreshingModels { ProgressView().controlSize(.mini) }
                        Text(refreshingModels ? t("gpt.refreshing") : t("gpt.refresh"))
                    }
                    .font(.caption.weight(.semibold))
                }
                .disabled(refreshingModels)
                .padding(.top, 2)
            }
        }
    }

    func effortLabel(_ e: String) -> String {
        let localized = t("effort.\(e)")
        return localized == "effort.\(e)" ? e.prefix(1).uppercased() + e.dropFirst() : localized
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

// MARK: - OpenRouter configuration and Backup Failover

/// Which OpenRouter model the picker sheet sets.
enum OpenRouterPickTarget: String, Identifiable {
    case main
    case backup

    var id: String { rawValue }
}

extension ContentView {
    /// The live catalog when it was loaded, else the offline presets.
    private var openRouterCatalogModels: [OpenRouterModelInfo] {
        agent.prefs.openrouterModels.isEmpty ? OpenRouterCatalog.presets : agent.prefs.openrouterModels
    }

    @ViewBuilder
    var openRouterFields: some View {
        let prefs = agent.prefs
        let models = openRouterCatalogModels

        if prefs.openrouterKey.isEmpty {
            HStack(spacing: 8) {
                secureField(t("field.openrouter_key"), text: $openRouterKeyDraft)
                Button(t("common.save")) {
                    let key = openRouterKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !key.isEmpty else { return }
                    agent.prefs.openrouterKey = key
                    openRouterKeyDraft = ""
                }
                .font(.caption.weight(.bold))
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(accentBlue, in: RoundedRectangle(cornerRadius: 10))
                .foregroundStyle(.white)
                .disabled(openRouterKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            Button(t("openrouter.get_key")) {
                if let url = URL(string: "https://openrouter.ai/keys") { UIApplication.shared.open(url) }
            }
            .font(.caption2.weight(.semibold))
            .foregroundStyle(accentCyan)
        } else {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.seal.fill").foregroundStyle(accentGreen)
                Text(f("openrouter.key_saved", String(prefs.openrouterKey.suffix(4))))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(textPrimary)
                Spacer()
                Button(t("common.clear")) { agent.prefs.openrouterKey = "" }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(accentRed)
            }
            .padding(10)
            .background(bgField, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(strokeSubtle, lineWidth: 1))
        }

        VStack(alignment: .leading, spacing: 6) {
            Text(t("openrouter.main_model")).font(.caption.weight(.bold)).foregroundStyle(.secondary)
            Button { openRouterPick = .main } label: {
                pickerLabel(OpenRouterCatalog.displayName(for: prefs.openrouterModel, in: models))
            }
            .buttonStyle(.plain)
            Text(prefs.openrouterModel).font(.system(size: 10, design: .monospaced)).foregroundStyle(textMuted)

            Text(t("openrouter.backup_model")).font(.caption.weight(.bold)).foregroundStyle(.secondary).padding(.top, 4)
            Button { openRouterPick = .backup } label: {
                pickerLabel(prefs.openrouterBackupModel.isEmpty
                            ? t("openrouter.none")
                            : OpenRouterCatalog.displayName(for: prefs.openrouterBackupModel, in: models))
            }
            .buttonStyle(.plain)
            if !prefs.openrouterBackupModel.isEmpty {
                Text(prefs.openrouterBackupModel).font(.system(size: 10, design: .monospaced)).foregroundStyle(textMuted)
            }
        }

        VStack(alignment: .leading, spacing: 6) {
            Text(t("thinking.label")).font(.caption.weight(.semibold)).foregroundStyle(textPrimary)
            Picker(t("thinking.label"), selection: $agent.prefs.thinkingMode) {
                ForEach(ThinkingMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            Text(agent.prefs.thinkingMode.hint).font(.caption2).foregroundStyle(textMuted)
        }

        HStack(spacing: 12) {
            Button {
                Task {
                    refreshingOpenRouter = true
                    do {
                        let list = try await OpenRouterCatalog.fetchModels()
                        agent.prefs.openrouterModels = list
                        openRouterStatus = f("openrouter.models_loaded", list.count)
                    } catch {
                        openRouterStatus = error.localizedDescription
                    }
                    refreshingOpenRouter = false
                }
            } label: {
                HStack(spacing: 6) {
                    if refreshingOpenRouter { ProgressView().controlSize(.mini) }
                    Image(systemName: "arrow.triangle.2.circlepath")
                    Text(refreshingOpenRouter ? t("openrouter.refreshing") : t("openrouter.refresh"))
                }
                .font(.caption.weight(.semibold))
            }
            .disabled(refreshingOpenRouter)

            Spacer(minLength: 4)

            Button {
                Task {
                    testingOpenRouterModel = true
                    openRouterProbeOK = nil
                    openRouterProbeText = t("probe.running")
                    let outcome = await OpenRouterProbe.run(
                        apiKey: agent.prefs.openrouterKey,
                        model: agent.prefs.openrouterModel
                    )
                    switch outcome {
                    case .hit(let sec):
                        openRouterProbeOK = true
                        openRouterProbeText = f("probe.hit", sec)
                    case .wrongScalePixels(let sec):
                        openRouterProbeOK = false
                        openRouterProbeText = f("probe.wrong_scale", sec)
                    case .missed(let raw):
                        openRouterProbeOK = false
                        openRouterProbeText = f("probe.missed", raw)
                    case .failed(let msg):
                        openRouterProbeOK = false
                        openRouterProbeText = msg
                    }
                    testingOpenRouterModel = false
                }
            } label: {
                HStack(spacing: 5) {
                    if testingOpenRouterModel { ProgressView().controlSize(.mini) }
                    Image(systemName: "scope")
                    Text(testingOpenRouterModel ? t("probe.testing") : t("probe.button"))
                }
                .font(.caption.weight(.bold))
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(accentBlue.opacity(0.20), in: Capsule())
                .foregroundStyle(accentCyan)
            }
            .disabled(testingOpenRouterModel || agent.prefs.openrouterKey.isEmpty)
        }
        if !openRouterProbeText.isEmpty {
            Text(openRouterProbeText)
                .font(.caption2.weight(.medium))
                .foregroundStyle(openRouterProbeOK == true ? accentGreen : (openRouterProbeOK == false ? accentRed : textMuted))
        }
        if !openRouterStatus.isEmpty {
            Text(openRouterStatus).font(.caption2).foregroundStyle(textMuted)
        }
        let sessionSpend = OpenRouterSpendTracker.shared.total
        if sessionSpend > 0 {
            Text(f("openrouter.session_spend", sessionSpend))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(textMuted)
        }
    }

    /// The sheet for the main or the backup OpenRouter model.
    func openRouterPickerSheet(for target: OpenRouterPickTarget) -> some View {
        let isMain = target == .main
        return OpenRouterModelPickerSheet(
            title: isMain ? t("openrouter.main_model") : t("openrouter.backup_model"),
            models: openRouterCatalogModels,
            selected: isMain ? agent.prefs.openrouterModel : agent.prefs.openrouterBackupModel,
            allowNone: !isMain,
            t: { agent.loc($0) },
            onSelect: { id in
                if isMain {
                    agent.prefs.openrouterModel = id
                } else {
                    agent.prefs.openrouterBackupModel = id
                }
            }
        )
    }

    /// The choices for the backup provider. Live providers have no turn-based mode, so they are not listed.
    private var backupProviderChoices: [AIProvider] {
        AIProvider.allCases.filter { !$0.isLive && $0 != agent.prefs.provider }
    }

    private func backupProviderTitle(_ value: String) -> String {
        switch value {
        case "auto": return t("backup.auto")
        case "off": return t("backup.off")
        default: return AIProvider(rawValue: value)?.displayName ?? value
        }
    }

    var backupFailoverMenu: some View {
        let current = agent.prefs.backupProvider
        return VStack(alignment: .leading, spacing: 6) {
            Text(t("backup.title")).font(.caption.weight(.semibold)).foregroundStyle(textPrimary)
            Menu {
                ForEach(["auto", "off"], id: \.self) { value in
                    Button {
                        agent.prefs.backupProvider = value
                    } label: {
                        if current == value { Label(backupProviderTitle(value), systemImage: "checkmark") } else { Text(backupProviderTitle(value)) }
                    }
                }
                Divider()
                ForEach(backupProviderChoices) { p in
                    Button {
                        agent.prefs.backupProvider = p.rawValue
                    } label: {
                        if current == p.rawValue { Label(p.displayName, systemImage: "checkmark") } else { Text(p.displayName) }
                    }
                }
            } label: {
                pickerLabel(backupProviderTitle(current))
            }
            Text(t("backup.hint")).font(.caption2).foregroundStyle(textMuted)
        }
    }
}

// MARK: - OpenRouter model picker sheet

/// A searchable model list on dark Liquid Glass. It sets one model id and closes.
struct OpenRouterModelPickerSheet: View {
    let title: String
    let models: [OpenRouterModelInfo]
    let selected: String
    let allowNone: Bool
    let t: (String) -> String
    let onSelect: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var visionOnly = true
    @State private var showCustom = false
    @State private var customID = ""

    private let bgPage = Color(red: 0.035, green: 0.047, blue: 0.071)
    private let textPrimary = Color(red: 0.973, green: 0.980, blue: 0.988)
    private let textMuted = Color(red: 0.580, green: 0.639, blue: 0.722)
    private let accentBlue = Color(red: 0.231, green: 0.510, blue: 0.965)
    private let accentGreen = Color(red: 0.063, green: 0.725, blue: 0.506)

    private var filtered: [OpenRouterModelInfo] {
        OpenRouterCatalog.filter(models, query: query, visionOnly: visionOnly)
    }
    private var recommended: [OpenRouterModelInfo] { filtered.filter { OpenRouterCatalog.isPreset($0.id) } }
    private var others: [OpenRouterModelInfo] { filtered.filter { !OpenRouterCatalog.isPreset($0.id) } }
    private var cleanQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            ZStack {
                bgPage.opacity(0.55).ignoresSafeArea()
                VStack(spacing: 10) {
                    searchBar
                    Picker("", selection: $visionOnly) {
                        Text(t("openrouter.picker.vision_only")).tag(true)
                        Text(t("openrouter.picker.all")).tag(false)
                    }
                    .pickerStyle(.segmented)

                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 8, pinnedViews: []) {
                            if allowNone {
                                noneRow
                            }
                            if !recommended.isEmpty {
                                header(t("openrouter.picker.recommended"), systemImage: "bolt.fill")
                                ForEach(recommended) { row($0) }
                            }
                            header(t("openrouter.picker.all_models"), systemImage: "square.grid.2x2")
                            ForEach(others) { row($0) }
                            if filtered.isEmpty {
                                Text(t("openrouter.picker.no_results"))
                                    .font(.footnote).foregroundStyle(textMuted)
                                    .padding(.vertical, 8)
                            }
                            if !cleanQuery.isEmpty, cleanQuery.contains("/"),
                               !models.contains(where: { $0.id == cleanQuery }) {
                                Button { choose(cleanQuery) } label: {
                                    glassRow {
                                        Image(systemName: "plus.circle.fill").foregroundStyle(accentBlue)
                                        Text(String(format: t("openrouter.picker.use_query"), cleanQuery))
                                            .font(.subheadline.weight(.semibold)).foregroundStyle(textPrimary)
                                        Spacer()
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                            customRow
                        }
                        .padding(.bottom, 30)
                    }
                    .scrollDismissesKeyboard(.interactively)
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(t("common.done")) { dismiss() }
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(.ultraThinMaterial)
        .preferredColorScheme(.dark)
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(textMuted)
            TextField(t("openrouter.picker.search"), text: $query)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .foregroundStyle(textPrimary)
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(textMuted)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 14))
    }

    private func header(_ text: String, systemImage: String) -> some View {
        Label(text, systemImage: systemImage)
            .font(.caption.weight(.bold))
            .tracking(0.6)
            .foregroundStyle(textMuted)
            .padding(.top, 8)
    }

    private func glassRow<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 10) { content() }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 14))
    }

    private func choose(_ id: String) {
        onSelect(id)
        dismiss()
    }

    private var noneRow: some View {
        Button { choose("") } label: {
            glassRow {
                Image(systemName: "nosign").foregroundStyle(textMuted)
                Text(t("openrouter.none")).font(.subheadline.weight(.semibold)).foregroundStyle(textPrimary)
                Spacer()
                if selected.isEmpty { Image(systemName: "checkmark.circle.fill").foregroundStyle(accentGreen) }
            }
        }
        .buttonStyle(.plain)
    }

    private func row(_ model: OpenRouterModelInfo) -> some View {
        Button { choose(model.id) } label: {
            glassRow {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(model.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(textPrimary)
                            .lineLimit(1)
                        if model.supportsVision {
                            Label(t("openrouter.vision_badge"), systemImage: "eye.fill")
                                .labelStyle(.titleAndIcon)
                                .font(.system(size: 9, weight: .bold))
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(accentBlue.opacity(0.22), in: Capsule())
                                .foregroundStyle(accentBlue)
                        }
                    }
                    Text(model.id)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(textMuted)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                if let price = OpenRouterCatalog.priceText(model.pricingPromptPerMillion, freeText: t("openrouter.free")) {
                    Text(price)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(model.isFree ? accentGreen : textMuted)
                }
                if model.id == selected {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(accentGreen)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private var customRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { withAnimation(.snappy) { showCustom.toggle() } } label: {
                glassRow {
                    Image(systemName: "pencil.and.list.clipboard").foregroundStyle(accentBlue)
                    Text(t("openrouter.picker.custom")).font(.subheadline.weight(.semibold)).foregroundStyle(textPrimary)
                    Spacer()
                    Image(systemName: showCustom ? "chevron.up" : "chevron.down").font(.caption).foregroundStyle(textMuted)
                }
            }
            .buttonStyle(.plain)
            if showCustom {
                HStack(spacing: 8) {
                    TextField(t("openrouter.picker.custom_placeholder"), text: $customID)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.system(size: 13, design: .monospaced))
                        .foregroundStyle(textPrimary)
                        .padding(.horizontal, 12).padding(.vertical, 10)
                        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 12))
                    Button(t("common.use")) {
                        let id = customID.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !id.isEmpty { choose(id) }
                    }
                    .font(.caption.weight(.bold))
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(accentBlue, in: RoundedRectangle(cornerRadius: 10))
                    .foregroundStyle(.white)
                    .disabled(customID.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}

// MARK: - Hardware Keyboard Layout Picker Sheet (115 iOS-verified CLDR layouts)

struct KeyboardLayoutPickerSheet: View {
    let selectedID: String
    let t: (String) -> String
    let onSelect: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private let bgPage = Color(red: 0.035, green: 0.047, blue: 0.071)
    private let textPrimary = Color(red: 0.973, green: 0.980, blue: 0.988)
    private let textMuted = Color(red: 0.580, green: 0.639, blue: 0.722)
    private let accentBlue = Color(red: 0.231, green: 0.510, blue: 0.965)
    private let accentGreen = Color(red: 0.063, green: 0.725, blue: 0.506)

    private static let quickIDs = [
        TypingLayout.defaultID,
        "ar-t-k0-osx",
        "ar-t-k0-osx-qwerty",
        TypingLayout.screen.id,
    ]

    private var allChoices: [TypingLayout] {
        [TypingLayout.screen] + TypingLayout.layouts
    }

    private var filtered: [TypingLayout] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return allChoices }
        return allChoices.filter {
            $0.name.lowercased().contains(needle) || $0.id.lowercased().contains(needle)
        }
    }

    private var quickChoices: [TypingLayout] {
        guard query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        return Self.quickIDs.compactMap { id in
            allChoices.first(where: { $0.id == id })
        }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                bgPage.opacity(0.55).ignoresSafeArea()
                VStack(spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass").foregroundStyle(textMuted)
                        TextField(t("keyboard.search"), text: $query)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .foregroundStyle(textPrimary)
                        if !query.isEmpty {
                            Button { query = "" } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(textMuted)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                    .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 14))

                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            if !quickChoices.isEmpty {
                                Label(t("keyboard.recommended"), systemImage: "star.fill")
                                    .font(.caption.weight(.bold))
                                    .tracking(0.6)
                                    .foregroundStyle(textMuted)
                                    .padding(.top, 6)
                                ForEach(quickChoices) { layoutRow($0) }
                            }
                            Label(String(format: t("keyboard.all_layouts"), TypingLayout.layouts.count), systemImage: "keyboard")
                                .font(.caption.weight(.bold))
                                .tracking(0.6)
                                .foregroundStyle(textMuted)
                                .padding(.top, 8)
                            ForEach(filtered) { layoutRow($0) }
                        }
                        .padding(.bottom, 30)
                    }
                    .scrollDismissesKeyboard(.interactively)
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
            }
            .navigationTitle(t("keyboard.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(t("common.done")) { dismiss() }
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(.ultraThinMaterial)
        .preferredColorScheme(.dark)
    }

    private func layoutRow(_ layout: TypingLayout) -> some View {
        let isScreen = layout.id == TypingLayout.screen.id
        let title = isScreen ? t("keyboard.on_screen") : layout.name
        return Button {
            onSelect(layout.id)
            dismiss()
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(textPrimary)
                    Text(layout.id)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(textMuted)
                }
                Spacer(minLength: 6)
                if layout.id == selectedID {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(accentGreen)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
    }
}
