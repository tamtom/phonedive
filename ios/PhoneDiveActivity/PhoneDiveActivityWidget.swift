import ActivityKit
import SwiftUI
import WidgetKit

private struct PhoneDiveOrb: View {
    let phase: PhoneDiveAttributes.ContentState.Phase
    let size: CGFloat

    private var colors: [Color] {
        switch phase {
        case .listening: return [Color(red: 0.06, green: 0.73, blue: 0.51), Color(red: 0.02, green: 0.47, blue: 0.85)]
        case .thinking: return [Color(red: 0.23, green: 0.51, blue: 0.96), Color(red: 0.49, green: 0.23, blue: 0.93)]
        case .acting: return [Color(red: 0.02, green: 0.71, blue: 0.83), Color(red: 0.23, green: 0.51, blue: 0.96)]
        case .waitingConfirm: return [Color(red: 0.96, green: 0.62, blue: 0.04), Color(red: 0.94, green: 0.27, blue: 0.27)]
        case .answering: return [Color(red: 0.22, green: 0.74, blue: 0.97), Color(red: 0.39, green: 0.40, blue: 0.95)]
        case .error: return [Color(red: 0.94, green: 0.27, blue: 0.27), Color(red: 0.60, green: 0.11, blue: 0.11)]
        case .idle: return [Color(red: 0.28, green: 0.34, blue: 0.42), Color(red: 0.12, green: 0.16, blue: 0.23)]
        }
    }

    private var symbol: String {
        switch phase {
        case .listening: return "waveform"
        case .thinking: return "sparkles"
        case .acting: return "bolt.fill"
        case .waitingConfirm: return "exclamationmark.shield.fill"
        case .answering: return "text.bubble.fill"
        case .error: return "exclamationmark.triangle.fill"
        case .idle: return "mic.slash"
        }
    }

    var body: some View {
        ZStack {
            Circle()
                .fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: size, height: size)
            Image(systemName: symbol)
                .font(.system(size: size * 0.44, weight: .semibold))
                .foregroundStyle(.white)
        }
    }
}

@main
struct PhoneDiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: PhoneDiveAttributes.self) { context in
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    PhoneDiveOrb(phase: context.state.phase, size: 42)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text("PhoneDive")
                                .font(.headline)
                                .foregroundStyle(.white)
                            Text(context.state.providerLabel)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color.white.opacity(0.12), in: Capsule())
                                .foregroundStyle(.white.opacity(0.85))
                        }
                        Text(context.state.statusText)
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.75))
                            .lineLimit(1)
                    }
                    Spacer()
                    Link(destination: PhoneDiveAttributes.stopURL) {
                        Image(systemName: "stop.circle.fill")
                            .font(.title2)
                            .foregroundStyle(.red.opacity(0.9))
                    }
                }

                if let question = context.state.confirmQuestion, !question.isEmpty {
                    Text(question)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                    HStack(spacing: 10) {
                        Link(destination: PhoneDiveAttributes.confirmYesURL) {
                            Text(context.state.confirmYesLabel ?? "Yes")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                                .background(Color.green.opacity(0.85), in: RoundedRectangle(cornerRadius: 10))
                                .foregroundStyle(.white)
                        }
                        Link(destination: PhoneDiveAttributes.confirmNoURL) {
                            Text(context.state.confirmNoLabel ?? "No")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                                .background(Color.red.opacity(0.8), in: RoundedRectangle(cornerRadius: 10))
                                .foregroundStyle(.white)
                        }
                    }
                } else if let detail = context.state.detailText, !detail.isEmpty {
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.92))
                        .lineLimit(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(16)
            .activityBackgroundTint(Color(red: 0.05, green: 0.07, blue: 0.11))
            .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    PhoneDiveOrb(phase: context.state.phase, size: 36)
                        .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    HStack(spacing: 8) {
                        Link(destination: PhoneDiveAttributes.listenURL) {
                            Image(systemName: context.state.micActive ? "mic.fill" : "mic.slash.fill")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(context.state.micActive ? .green : .secondary)
                                .frame(width: 34, height: 34)
                                .background(Color.white.opacity(0.1), in: Circle())
                        }
                        Link(destination: PhoneDiveAttributes.stopURL) {
                            Image(systemName: "xmark")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.white)
                                .frame(width: 34, height: 34)
                                .background(Color.red.opacity(0.75), in: Circle())
                        }
                    }
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(spacing: 2) {
                        Text("PhoneDive")
                            .font(.subheadline.weight(.bold))
                        Text(context.state.statusText)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 8) {
                        if let question = context.state.confirmQuestion, !question.isEmpty {
                            Text(question)
                                .font(.caption.weight(.medium))
                                .lineLimit(2)
                            HStack(spacing: 8) {
                                Link(destination: PhoneDiveAttributes.confirmYesURL) {
                                    Text(context.state.confirmYesLabel ?? "Yes")
                                        .font(.caption.weight(.semibold))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 6)
                                        .background(Color.green.opacity(0.85), in: Capsule())
                                        .foregroundStyle(.white)
                                }
                                Link(destination: PhoneDiveAttributes.confirmNoURL) {
                                    Text(context.state.confirmNoLabel ?? "No")
                                        .font(.caption.weight(.semibold))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 6)
                                        .background(Color.red.opacity(0.8), in: Capsule())
                                        .foregroundStyle(.white)
                                }
                            }
                        } else if let detail = context.state.detailText, !detail.isEmpty {
                            Text(detail)
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.9))
                                .lineLimit(3)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.bottom, 4)
                }
            } compactLeading: {
                PhoneDiveOrb(phase: context.state.phase, size: 22)
            } compactTrailing: {
                if context.state.phase == .waitingConfirm {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(.orange)
                } else if context.state.micActive {
                    Image(systemName: "waveform")
                        .foregroundStyle(.cyan)
                } else {
                    Text(context.state.statusText.prefix(8))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            } minimal: {
                PhoneDiveOrb(phase: context.state.phase, size: 22)
            }
            .widgetURL(PhoneDiveAttributes.openURL)
        }
    }
}
