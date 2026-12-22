import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

private typealias Phase = PhoneDiveAttributes.ContentState.Phase
private typealias State = PhoneDiveAttributes.ContentState

// MARK: - Phase style

private extension Phase {
    func title(_ lang: String) -> String {
        L10n.t("phase.\(rawValue)", lang: lang)
    }

    var tint: Color {
        switch self {
        case .idle: return Color(red: 0.58, green: 0.64, blue: 0.72)
        case .listening: return Color(red: 0.20, green: 0.83, blue: 0.60)
        case .thinking: return Color(red: 0.65, green: 0.55, blue: 0.98)
        case .acting: return Color(red: 0.13, green: 0.83, blue: 0.93)
        case .waitingConfirm: return Color(red: 0.98, green: 0.75, blue: 0.14)
        case .answering: return Color(red: 0.38, green: 0.65, blue: 0.98)
        case .error: return Color(red: 0.97, green: 0.44, blue: 0.44)
        }
    }

    var colors: [Color] {
        switch self {
        case .listening: return [Color(red: 0.06, green: 0.73, blue: 0.51), Color(red: 0.02, green: 0.47, blue: 0.85)]
        case .thinking: return [Color(red: 0.23, green: 0.51, blue: 0.96), Color(red: 0.49, green: 0.23, blue: 0.93)]
        case .acting: return [Color(red: 0.02, green: 0.71, blue: 0.83), Color(red: 0.23, green: 0.51, blue: 0.96)]
        case .waitingConfirm: return [Color(red: 0.96, green: 0.62, blue: 0.04), Color(red: 0.94, green: 0.27, blue: 0.27)]
        case .answering: return [Color(red: 0.22, green: 0.74, blue: 0.97), Color(red: 0.39, green: 0.40, blue: 0.95)]
        case .error: return [Color(red: 0.94, green: 0.27, blue: 0.27), Color(red: 0.60, green: 0.11, blue: 0.11)]
        case .idle: return [Color(red: 0.28, green: 0.34, blue: 0.42), Color(red: 0.12, green: 0.16, blue: 0.23)]
        }
    }

    var symbol: String {
        switch self {
        case .listening: return "waveform"
        case .thinking: return "sparkles"
        case .acting: return "hand.tap.fill"
        case .waitingConfirm: return "exclamationmark.shield.fill"
        case .answering: return "text.bubble.fill"
        case .error: return "exclamationmark.triangle.fill"
        case .idle: return "mic.fill"
        }
    }

    /// Phases where a running timer helps the user see that PhoneDive works.
    var showsTimer: Bool { self == .thinking || self == .acting || self == .listening }
}

private extension State {
    /// The short word for the compact island.
    var compactWord: String {
        if phase == .acting && stepCount > 0 { return L10n.f("widget.step", lang: appLanguage, stepCount) }
        return phase.title(appLanguage)
    }

    /// The line under the title: the current step, or the status text.
    var subtitle: String {
        if phase == .acting, let step = stepText, !step.isEmpty { return step }
        if phase == .listening { return L10n.t("widget.speak_now", lang: appLanguage) }
        if phase == .idle && micActive { return L10n.t("widget.tap_talk", lang: appLanguage) }
        return statusText
    }
}

private extension View {
    /// Flips the layout to match the interface language chosen in the app.
    func layoutFor(_ state: State) -> some View {
        environment(\.layoutDirection, AppLanguage.from(code: state.appLanguage).isRTL ? .rightToLeft : .leftToRight)
    }
}

// MARK: - Parts

private struct Orb: View {
    let phase: Phase
    let size: CGFloat

    var body: some View {
        ZStack {
            Circle()
                .fill(LinearGradient(colors: phase.colors, startPoint: .topLeading, endPoint: .bottomTrailing))
            Circle()
                .stroke(phase.tint.opacity(0.55), lineWidth: max(1, size * 0.06))
            Image(systemName: phase.symbol)
                .font(.system(size: size * 0.46, weight: .semibold))
                .foregroundStyle(.white)
        }
        .frame(width: size, height: size)
    }
}

private struct Header: View {
    let state: State
    let orbSize: CGFloat

    var body: some View {
        HStack(spacing: 10) {
            Orb(phase: state.phase, size: orbSize)
            VStack(alignment: .leading, spacing: 1) {
                Text(state.phase.title(state.appLanguage))
                    .font(.headline)
                    .foregroundStyle(state.phase.tint)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .fixedSize(horizontal: true, vertical: false)
                HStack(spacing: 4) {
                    if state.phase.showsTimer {
                        Text(state.phaseSince, style: .timer)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.55))
                            .frame(maxWidth: 34, alignment: .leading)
                    }
                Text(state.subtitle)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.75))
                    .lineLimit(1)
                }
            }
        }
        .layoutFor(state)
    }
}

private struct CircleButton: View {
    let symbol: String
    let tint: Color
    let fill: Color
    let action: String

    var body: some View {
        Button(intent: PhoneDiveActivityButtonIntent(action: action)) {
            Image(systemName: symbol)
                .font(.subheadline.weight(.bold))
                .foregroundStyle(tint)
                .frame(width: 36, height: 36)
                .background(fill, in: Circle())
        }
        .buttonStyle(.plain)
    }
}

/// What the user said, the step, the reply and the action buttons.
private struct DetailPanel: View {
    let state: State
    let compact: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 6 : 8) {
            if let user = state.userText, !user.isEmpty {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "person.fill")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.5))
                    Text(user)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.85))
                        .lineLimit(compact ? 1 : 2)
                }
            }

            if let question = state.confirmQuestion, !question.isEmpty {
                Text(question)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                if let deadline = state.confirmDeadline, let duration = state.confirmDuration, duration > 0 {
                    let start = deadline.addingTimeInterval(-duration)
                    VStack(alignment: .leading, spacing: 4) {
                        ProgressView(timerInterval: start...deadline, countsDown: true) {
                            EmptyView()
                        } currentValueLabel: {
                            EmptyView()
                        }
                        .tint(.orange)
                        HStack(spacing: 4) {
                            Text(L10n.t("confirm.auto_proceed_short", lang: state.appLanguage))
                                .font(.caption2)
                                .foregroundStyle(.orange.opacity(0.9))
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Text(timerInterval: start...deadline, countsDown: true)
                                .font(.caption2.monospacedDigit().weight(.bold))
                                .foregroundStyle(.orange)
                        }
                    }
                }
                HStack(spacing: 8) {
                    confirmButton(state.confirmNoLabel ?? L10n.t("confirm.cancel", lang: state.appLanguage), color: .red, action: "confirm-no")
                    confirmButton(state.confirmYesLabel ?? L10n.t("confirm.proceed_now", lang: state.appLanguage), color: .green, action: "confirm-yes")
                }
            } else if let reply = state.detailText, !reply.isEmpty, state.phase != .listening {
                Text(reply)
                    .font(compact ? .caption : .subheadline)
                    .foregroundStyle(.white)
                    .lineLimit(compact ? 3 : 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(compact ? 8 : 10)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
            }

            if !compact {
            HStack(spacing: 8) {
                Button(intent: PhoneDiveListenIntent()) {
                    Label(state.micActive ? L10n.t("widget.mute", lang: state.appLanguage) : L10n.t("widget.talk", lang: state.appLanguage), systemImage: state.micActive ? "mic.slash.fill" : "mic.fill")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(state.micActive ? Color.white.opacity(0.12) : Color.green.opacity(0.8), in: Capsule())
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                Link(destination: PhoneDiveAttributes.replyURL) {
                    Label(L10n.t("widget.type", lang: state.appLanguage), systemImage: "keyboard")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(Color.white.opacity(0.12), in: Capsule())
                        .foregroundStyle(.white)
                }
            }
            }
        }
        .layoutFor(state)
    }

    private func confirmButton(_ label: String, color: Color, action: String) -> some View {
        Button(intent: PhoneDiveActivityButtonIntent(action: action)) {
            Text(label)
                .font(.caption.weight(.bold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(color.opacity(0.85), in: Capsule())
                .foregroundStyle(.white)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Widget Bundle (Dynamic Island Live Activity + Control Center / Lock Screen Control)

@main
struct PhoneDiveWidgetBundle: WidgetBundle {
    var body: some Widget {
        PhoneDiveActivityWidget()
        PhoneDiveControlWidget()
    }
}

struct PhoneDiveControlWidget: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "app.phonedive.control.start") {
            ControlWidgetButton(action: StartPhoneDiveControlIntent()) {
                Label("PhoneDive", systemImage: "waveform.circle.fill")
            }
        }
        .displayName(LocalizedStringResource("control.start.name", defaultValue: "Start PhoneDive"))
        .description(LocalizedStringResource("control.start.description", defaultValue: "Launch PhoneDive and start voice control in one tap."))
    }
}

struct PhoneDiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: PhoneDiveAttributes.self) { context in
            // Lock Screen and banner.
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Header(state: context.state, orbSize: 40)
                    Spacer(minLength: 6)
                    Text(context.state.providerLabel)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.white.opacity(0.12), in: Capsule())
                        .foregroundStyle(.white.opacity(0.8))
                    CircleButton(symbol: "xmark", tint: .white, fill: .red.opacity(0.75), action: "stop")
                }
                DetailPanel(state: context.state, compact: false)
            }
            .padding(16)
            .layoutFor(context.state)
            .activityBackgroundTint(Color(red: 0.05, green: 0.07, blue: 0.11))
            .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Header(state: context.state, orbSize: 38)
                        .padding(.leading, 4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    HStack(spacing: 6) {
                        Button(intent: PhoneDiveListenIntent()) {
                            Image(systemName: context.state.micActive ? "mic.slash.fill" : "mic.fill")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(.white)
                                .frame(width: 36, height: 36)
                                .background(context.state.micActive ? Color.white.opacity(0.15) : Color.green.opacity(0.8), in: Circle())
                        }
                        .buttonStyle(.plain)
                        Link(destination: PhoneDiveAttributes.replyURL) {
                            Image(systemName: "keyboard")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(.white)
                                .frame(width: 36, height: 36)
                                .background(Color.white.opacity(0.15), in: Circle())
                        }
                        CircleButton(symbol: "xmark", tint: .white, fill: .red.opacity(0.75), action: "stop")
                    }
                    .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    DetailPanel(state: context.state, compact: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 4)
                        .padding(.top, 2)
                }
            } compactLeading: {
                Orb(phase: context.state.phase, size: 22)
            } compactTrailing: {
                if context.state.phase == .waitingConfirm,
                   let deadline = context.state.confirmDeadline,
                   let duration = context.state.confirmDuration, duration > 0 {
                    let start = deadline.addingTimeInterval(-duration)
                    Text(timerInterval: start...deadline, countsDown: true)
                        .font(.caption2.monospacedDigit().weight(.bold))
                        .foregroundStyle(context.state.phase.tint)
                        .frame(maxWidth: 42)
                } else {
                    Text(context.state.compactWord)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(context.state.phase.tint)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .frame(maxWidth: 62)
                }
            } minimal: {
                Orb(phase: context.state.phase, size: 22)
            }
            .widgetURL(PhoneDiveAttributes.openURL)
            .keylineTint(context.state.phase.tint)
        }
    }
}
