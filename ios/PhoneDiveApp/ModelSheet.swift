import SwiftUI

extension AIProvider {
    /// The order in the model sheet: live voice first, then step-by-step assistants.
    static let sheetOrder: [AIProvider] = [
        .skydive, .geminiLive, .openaiRealtime, .chatgpt, .geminiFlash, .deepseek, .openrouter, .claude
    ]

    var icon: Image {
        switch self {
        case .skydive: Image(systemName: "cloud.fill")
        case .geminiLive, .geminiFlash: Image("ai.gemini")
        case .openaiRealtime, .chatgpt: Image("ai.openai")
        case .deepseek: Image("ai.deepseek")
        case .openrouter: Image("ai.openrouter")
        case .claude: Image("ai.claude")
        }
    }

    var railTitle: String {
        switch self {
        case .openaiRealtime: "Realtime"
        case .geminiFlash: "Gemini"
        case .claude: "Claude"
        default: displayName
        }
    }
}

extension PhoneDivePrefs {
    func isConnected(_ provider: AIProvider) -> Bool {
        switch provider {
        case .skydive: skydiveSignedIn
        case .geminiLive: !geminiKey.isEmpty
        case .openaiRealtime: !openaiKey.isEmpty
        default: hasCredentials(for: provider)
        }
    }

    /// The model ID that a provider uses. Skydive has no model choice, so its ID is empty.
    func model(of provider: AIProvider) -> String {
        switch provider {
        case .skydive: ""
        case .geminiLive: geminiLiveModel
        case .openaiRealtime: openaiRealtimeModel
        case .chatgpt: chatGptModel
        case .geminiFlash: geminiFlashModel
        case .deepseek: deepseekModel
        case .openrouter: openrouterModel
        case .claude: claudeModel
        }
    }

    func modelName(_ id: String, of provider: AIProvider) -> String {
        if id.isEmpty { return provider.displayName }
        switch provider {
        case .chatgpt:
            if let name = chatGptModels.first(where: { $0.id == id })?.name, !name.isEmpty { return name }
        case .openrouter:
            if let name = openrouterModels.first(where: { $0.id == id })?.name, !name.isEmpty {
                return name.components(separatedBy: ": ").last ?? name
            }
        default: break
        }
        return ModelNames.display(id, provider: provider.rawValue)
    }

    var activeModelName: String { modelName(model(of: provider), of: provider) }

    func activate(_ next: AIProvider) {
        provider = next
        // Live voice models have no push-to-talk mode.
        if next.isLive && micMode == .smart { micMode = .live }
    }

    func select(_ id: String, of next: AIProvider) {
        switch next {
        case .skydive: break
        case .geminiLive: geminiLiveModel = id
        case .openaiRealtime: openaiRealtimeModel = id
        case .chatgpt: chatGptModel = id
        case .geminiFlash: geminiFlashModel = id
        case .deepseek: deepseekModel = id
        case .openrouter: openrouterModel = id
        case .claude: claudeModel = id
        }
        activate(next)
    }
}

/// Picks the assistant: providers on the side, the models of one provider, and the reasoning level.
/// A provider with no account shows its sign-in here, so the choice never sends the user back to setup.
struct ModelSheet: View {
    @Bindable var agent: PhoneDiveAgent
    let onMoreSettings: () -> Void

    @State private var shown: AIProvider
    @State private var key = ""
    @State private var busy = false
    @State private var error = ""
    @State private var browsingOpenRouter = false
    @Environment(\.dismiss) private var dismiss

    init(agent: PhoneDiveAgent, onMoreSettings: @escaping () -> Void) {
        self.agent = agent
        self.onMoreSettings = onMoreSettings
        _shown = State(initialValue: agent.prefs.provider)
    }

    private func t(_ key: String) -> String { agent.loc(key) }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            rail
            Rectangle().fill(DivePalette.hairline).frame(width: 1)
            detail.padding(.leading, 14)
        }
        .padding(.leading, 10)
        .padding(.trailing, 16)
        .padding(.top, 26)
        .padding(.bottom, 8)
        .foregroundStyle(DivePalette.ink)
        .tint(DivePalette.skyBlue)
        .presentationDetents([.fraction(0.68), .large])
        .presentationDragIndicator(.visible)
        .presentationBackground {
            LinearGradient(colors: [DivePalette.skyCalmTop, .white], startPoint: .top, endPoint: .bottom)
        }
        .preferredColorScheme(.light)
        .sheet(isPresented: $browsingOpenRouter) {
            OpenRouterModelPickerSheet(
                title: t("openrouter.main_model"),
                models: agent.prefs.openrouterModels.isEmpty ? OpenRouterCatalog.presets : agent.prefs.openrouterModels,
                selected: agent.prefs.openrouterModel,
                allowNone: false,
                t: { agent.loc($0) },
                onSelect: { choose($0) }
            )
        }
    }

    private var rail: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 4) {
                ForEach(AIProvider.sheetOrder) { p in
                    let open = p == shown
                    let accent = open || p == agent.prefs.provider
                    Button {
                        shown = p
                        key = ""
                        error = ""
                    } label: {
                        VStack(spacing: 4) {
                            p.icon.resizable().scaledToFit().frame(width: 22, height: 22)
                                .foregroundStyle(accent ? DivePalette.skyDeep : DivePalette.detail)
                            Text(p.railTitle)
                                .font(.system(size: 10.5, weight: open ? .bold : .medium))
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                .foregroundStyle(open ? DivePalette.ink : DivePalette.detail)
                        }
                        .frame(width: 74, height: 56)
                        .background {
                            if open {
                                RoundedRectangle(cornerRadius: 18, style: .continuous).fill(.white)
                                    .stroke(DivePalette.skyBlue.opacity(0.35), lineWidth: 1)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(p.displayName)
                    .accessibilityAddTraits(open ? .isSelected : [])
                }
            }
        }
        .frame(width: 82)
        .sensoryFeedback(.selection, trigger: shown)
    }

    private var detail: some View {
        let connected = agent.prefs.isConnected(shown)
        return VStack(alignment: .leading, spacing: 0) {
            Text(shown.displayName).font(.title3.weight(.bold))
            Text(t("about.\(shown.rawValue)"))
                .font(.footnote)
                .foregroundStyle(DivePalette.detail)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)
                .padding(.bottom, 12)
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 4) {
                    if connected { models } else { connect }
                }
            }
            if connected { options }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Models

    @ViewBuilder private var models: some View {
        let prefs = agent.prefs
        let saved = prefs.model(of: shown)
        switch shown {
        case .skydive:
            if prefs.provider == .skydive {
                row("Skydive", id: "")
            } else {
                Button(String(format: t("sheet.use"), "Skydive")) { choose("") }
                    .buttonStyle(DiveButtonStyle(.primary))
            }
        case .openrouter:
            ForEach(OpenRouterPreset.allCases) { preset in
                row(t("openrouter.preset.\(preset.rawValue)"), note: ModelNames.display(preset.modelID, provider: "openrouter"), id: preset.modelID)
            }
            if OpenRouterPreset.matching(modelID: saved) == nil {
                row(prefs.modelName(saved, of: .openrouter), id: saved)
            }
            Button(t("sheet.all_models")) { browsingOpenRouter = true }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(DivePalette.skyDeep)
                .padding(.horizontal, 14)
                .frame(minHeight: 48)
        case .chatgpt:
            if !prefs.chatGptModels.contains(where: { $0.id == saved }) {
                row(prefs.modelName(saved, of: .chatgpt), id: saved)
            }
            ForEach(prefs.chatGptModels) { row($0.name, note: $0.description, id: $0.id) }
        default:
            let known = Self.known[shown] ?? []
            ForEach(known.contains(saved) ? known : known + [saved], id: \.self) { id in
                row(prefs.modelName(id, of: shown), id: id)
            }
        }
    }

    private static let known: [AIProvider: [String]] = [
        .geminiLive: ["gemini-4-live", "gemini-live-1"],
        .openaiRealtime: ["gpt-realtime-2.1", "gpt-realtime-2.1-mini", "gpt-realtime-2"],
        .deepseek: ["deepseek-flash", "deepseek-chat"],
        .claude: ["sonnet", "opus", "haiku"]
    ]

    private func row(_ name: String, note: String = "", id: String) -> some View {
        let selected = shown == agent.prefs.provider && id == agent.prefs.model(of: shown)
        return Button {
            if shown == .openrouter, agent.prefs.openrouterBackupModel.isEmpty,
               let preset = OpenRouterPreset.matching(modelID: id) {
                agent.prefs.openrouterBackupModel = preset.backupModelID
            }
            choose(id)
        } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(name).font(.subheadline.weight(selected ? .bold : .regular))
                    if !note.isEmpty {
                        Text(note).font(.caption).foregroundStyle(DivePalette.detail).lineLimit(2)
                    }
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                if selected {
                    Image(systemName: "checkmark").font(.subheadline.weight(.bold)).foregroundStyle(DivePalette.skyDeep)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 18, style: .continuous).fill(.white)
                        .stroke(DivePalette.skyBlue.opacity(0.4), lineWidth: 1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(1)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func choose(_ id: String) {
        agent.prefs.select(id, of: shown)
        agent.applySettingsIfActive()
        dismiss()
    }

    // MARK: Options

    private var options: some View {
        VStack(spacing: 0) {
            if let (now, choices) = reasoning {
                Menu {
                    ForEach(choices, id: \.id) { choice in
                        Toggle(choice.title, isOn: Binding(get: { choice.id == now }, set: { _ in
                            setReasoning(choice.id)
                            agent.applySettingsIfActive()
                        }))
                    }
                } label: {
                    optionRow(t("gpt.reasoning"), value: choices.first { $0.id == now }?.title ?? now, symbol: "chevron.up.chevron.down")
                }
                .menuOrder(.fixed)
                Rectangle().fill(DivePalette.hairline).frame(height: 1).padding(.horizontal, 14)
            }
            Button {
                agent.prefs.activate(shown)
                agent.applySettingsIfActive()
                onMoreSettings()
            } label: {
                optionRow(t("sheet.more_settings"), value: "", symbol: "chevron.forward")
            }
        }
        .buttonStyle(.plain)
        .background(.white, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(DivePalette.hairline, lineWidth: 1))
        .padding(.top, 8)
    }

    private func optionRow(_ title: String, value: String, symbol: String) -> some View {
        HStack(spacing: 6) {
            Text(title).foregroundStyle(DivePalette.ink)
            Spacer()
            Text(value).foregroundStyle(DivePalette.detail)
            Image(systemName: symbol).font(.caption.weight(.semibold)).foregroundStyle(DivePalette.detail)
        }
        .font(.subheadline)
        .padding(.horizontal, 14)
        .frame(minHeight: 48)
        .contentShape(Rectangle())
    }

    private var reasoning: (now: String, choices: [(id: String, title: String)])? {
        let prefs = agent.prefs
        switch shown {
        case .geminiLive:
            return (prefs.geminiLiveReasoning, ["MINIMAL", "LOW", "MEDIUM"].map { ($0, t("live.\($0)")) })
        case .chatgpt:
            let model = prefs.chatGptModel
            return (prefs.chatGptEffectiveEffort(model), prefs.chatGptAllowedEfforts(model).map { ($0, effortName($0)) })
        case .deepseek, .geminiFlash, .openrouter:
            return (prefs.thinkingMode.rawValue, ThinkingMode.allCases.map { ($0.rawValue, $0.title) })
        case .skydive, .openaiRealtime, .claude:
            return nil
        }
    }

    private func setReasoning(_ id: String) {
        switch shown {
        case .geminiLive: agent.prefs.geminiLiveReasoning = id
        case .chatgpt: agent.prefs.chatGptEfforts[agent.prefs.chatGptModel] = id
        default: if let mode = ThinkingMode(rawValue: id) { agent.prefs.thinkingMode = mode }
        }
    }

    private func effortName(_ e: String) -> String {
        let name = t("effort.\(e)")
        return name == "effort.\(e)" ? e.capitalized : name
    }

    // MARK: Connect

    @ViewBuilder private var connect: some View {
        switch shown {
        case .skydive, .chatgpt:
            Button(busy ? t("setup.opening") : t("sheet.sign_in")) { signIn() }
                .buttonStyle(DiveButtonStyle(.primary))
                .disabled(busy)
        case .claude:
            Button(t("sheet.more_settings")) {
                agent.prefs.activate(.claude)
                onMoreSettings()
            }
            .buttonStyle(DiveButtonStyle(.quiet))
        default:
            SecureField(t(keyHint), text: $key)
                .font(.subheadline)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(.horizontal, 14)
                .frame(minHeight: 48)
                .background(.white, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(DivePalette.ink.opacity(0.15), lineWidth: 1))
                .padding(1)
                .padding(.bottom, 6)
            Button(t("common.save")) { saveKey() }
                .buttonStyle(DiveButtonStyle(.primary))
                .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        if !error.isEmpty {
            Text(error).font(.caption).foregroundStyle(DivePalette.coralDeep).padding(.top, 6)
        }
    }

    private var keyHint: String {
        switch shown {
        case .openaiRealtime: "field.openai_key"
        case .openrouter: "field.openrouter_key"
        case .deepseek: "field.deepseek_key"
        default: "field.gemini_key"
        }
    }

    private func saveKey() {
        let value = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        switch shown {
        case .openaiRealtime: agent.prefs.openaiKey = value
        case .openrouter: agent.prefs.openrouterKey = value
        case .deepseek: agent.prefs.deepseekKey = value
        default: agent.prefs.geminiKey = value
        }
        key = ""
    }

    private func signIn() {
        let target = shown
        busy = true
        error = ""
        Task {
            do {
                if target == .skydive {
                    try await agent.skydiveAuth.signIn(newAccount: false)
                } else {
                    _ = try await agent.chatGptAuth.signIn(newAccount: false)
                }
            } catch {
                if shown == target { self.error = error.localizedDescription }
            }
            busy = false
        }
    }
}
