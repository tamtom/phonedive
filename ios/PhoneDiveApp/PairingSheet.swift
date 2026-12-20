import SwiftUI
import UIKit

/// Guided one-time iOS 27 on-device pairing & embedded tunnel setup sheet.
struct PairingSheet: View {
    @Bindable var agent: PhoneDiveAgent
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("1. Local Loopback Tunnel") {
                    HStack {
                        Text("Embedded Tunnel")
                        Spacer()
                        Text(String(describing: agent.controller.tunnel.status))
                            .foregroundStyle(.secondary)
                    }
                    Button("Start Tunnel") {
                        Task { await agent.controller.ensureTunnelUp() }
                    }
                    Button("Stop Tunnel", role: .destructive) {
                        Task { await agent.controller.stopTunnel() }
                    }
                }

                Section("2. One-Time iPhone Pairing") {
                    Text(agent.controller.statusMessage)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                    if let code = agent.controller.pairingCode {
                        VStack(spacing: 8) {
                            Text("PAIRING CODE")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.cyan)
                            Text(code)
                                .font(.system(size: 38, weight: .bold, design: .monospaced))
                                .tracking(6)
                            Text("Open Settings → Privacy & Security → Developer Mode → PhoneDive and enter this 6-digit code.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                    }

                    if agent.controller.pairing {
                        Button("Cancel Pairing", role: .destructive) {
                            agent.controller.cancelPairing()
                        }
                    } else {
                        Button("Start Pairing") {
                            agent.controller.startPairing()
                        }
                    }

                    Button("Open Developer Mode in Settings") {
                        if let url = URL(string: "App-prefs:Privacy&path=DEVELOPER_MODE") {
                            UIApplication.shared.open(url)
                        }
                    }
                }

                Section("3. Paired Devices (\(agent.controller.devices.count))") {
                    if agent.controller.devices.isEmpty {
                        Text("No paired iPhone yet.").foregroundStyle(.secondary)
                    } else {
                        ForEach(agent.controller.devices) { dev in
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(dev.name).font(.subheadline.weight(.semibold))
                                    Text("\(dev.productType) · \(String(describing: dev.reachability))")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Connect") {
                                    Task {
                                        if await agent.controller.connect(to: dev) {
                                            dismiss()
                                        }
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                            }
                        }
                        Button("Forget Saved Pairings", role: .destructive) {
                            Task { await agent.controller.forgetAllPairings() }
                        }
                    }
                }

                Section("4. Action Button & Siri") {
                    Text("Tip: Go to iPhone Settings → Action Button → Shortcut → select \"Start PhoneDive\" to summon PhoneDive from anywhere on your iPhone in 1 press!")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("iPhone Control Setup")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
