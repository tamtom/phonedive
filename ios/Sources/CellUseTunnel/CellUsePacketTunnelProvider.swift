#if os(iOS)
import Foundation
@preconcurrency import NetworkExtension
import Darwin

/// Subclass in your app's packet-tunnel extension and select it as the principal class.
open class CellUsePacketTunnelProvider: NEPacketTunnelProvider, @unchecked Sendable {
    // All mutable provider state is confined to this queue. Generation checks
    // discard callbacks from a stopped/replaced packet flow.
    private let queue = DispatchQueue(label: "dev.celluse.packet-route")
    private var generation: UUID?
    private var route: LocalPacketRoute?
    private var lease: TunnelLease?
    private var pendingStart: StartCompletion?

    open override func startTunnel(options: [String: NSObject]?,
                                   completionHandler: @escaping (Error?) -> Void) {
        let completion = StartCompletion(completionHandler)
        queue.async {
            do {
                guard let tunnelProtocol = self.protocolConfiguration as? NETunnelProviderProtocol else {
                    throw TunnelError.invalidConfiguration
                }
                let configuration = try TunnelConfiguration(providerValues: tunnelProtocol.providerConfiguration)
                let id = UUID()
                self.generation = id
                self.route = LocalPacketRoute(configuration: configuration)
                self.pendingStart = completion
                self.lease = TunnelLease(from: .now)
                self.scheduleLeaseCheck(generation: id)
                let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: configuration.deviceAddress)
                let ipv4 = NEIPv4Settings(addresses: [configuration.interfaceAddress],
                                         subnetMasks: ["255.255.255.255"])
                ipv4.includedRoutes = [NEIPv4Route(destinationAddress: configuration.deviceAddress,
                                                  subnetMask: "255.255.255.255")]
                ipv4.excludedRoutes = [.default()]
                settings.ipv4Settings = ipv4
                settings.mtu = 1500
                // No DNS, IPv6 or default-route interception; no external server.
                self.setTunnelNetworkSettings(settings) { error in
                    self.queue.async {
                        guard self.generation == id else {
                            return
                        }
                        if let error {
                            self.fail(generation: id, error: error)
                            return
                        }
                        guard self.inTime(generation: id) else {
                            return
                        }
                        let start = self.pendingStart
                        self.pendingStart = nil
                        self.readPackets(generation: id)
                        start?.call(nil)
                    }
                }
            } catch {
                let start = self.reset() ?? completion
                start.call(error)
            }
        }
    }

    open override func handleAppMessage(_ messageData: Data,
                                        completionHandler: ((Data?) -> Void)? = nil) {
        let reply = completionHandler.map(DataCompletion.init)
        queue.async {
            if messageData == TunnelLease.renewMessage {
                let alive = self.generation != nil && (self.lease?.renew(at: .now) == true)
                reply?.call(alive ? TunnelLease.renewReply : TunnelLease.inactiveReply)
                return
            }
            reply?.call(nil)
        }
    }

    private func reset() -> StartCompletion? {
        let start = pendingStart
        pendingStart = nil
        generation = nil
        route = nil
        lease = nil
        return start
    }

    private func fail(generation id: UUID, error: Error) {
        guard generation == id else { return }
        if let start = reset() {
            start.call(error)
        } else {
            cancelTunnelWithError(error)
        }
    }

    private func scheduleLeaseCheck(generation id: UUID) {
        guard inTime(generation: id), let lease else { return }
        let wait = lease.remainingSeconds(at: .now) + 0.1
        queue.asyncAfter(wallDeadline: .now() + wait) { [weak self] in
            self?.scheduleLeaseCheck(generation: id)
        }
    }

    private func inTime(generation id: UUID) -> Bool {
        guard generation == id, let lease else { return false }
        guard !lease.isExpired(at: .now) else {
            fail(generation: id, error: TunnelError.leaseExpired)
            return false
        }
        return true
    }

    private func readPackets(generation id: UUID) {
        guard inTime(generation: id) else { return }
        packetFlow.readPackets { packets, families in
            self.queue.async {
                guard self.inTime(generation: id), let route = self.route else { return }
                var reflected: [Data] = []
                for (packet, family) in zip(packets, families) where family.int32Value == AF_INET {
                    if let output = route.reflect(packet) { reflected.append(output) }
                }
                if !reflected.isEmpty && !self.packetFlow.writePackets(
                    reflected, withProtocols: reflected.map { _ in NSNumber(value: AF_INET) }) {
                    self.fail(generation: id, error: TunnelError.packetWriteFailed)
                    return
                }
                self.readPackets(generation: id)
            }
        }
    }

    open override func stopTunnel(with reason: NEProviderStopReason,
                                  completionHandler: @escaping () -> Void) {
        let completion = StopCompletion(completionHandler)
        queue.async {
            let start = self.reset()
            start?.call(TunnelError.connectionStopped)
            completion.call()
        }
    }
}

// NetworkExtension's completion blocks predate Sendable annotations. Each is
// transferred to the serial provider queue and invoked exactly once there.
private final class StartCompletion: @unchecked Sendable {
    let call: (Error?) -> Void
    init(_ call: @escaping (Error?) -> Void) { self.call = call }
}
private final class StopCompletion: @unchecked Sendable {
    let call: () -> Void
    init(_ call: @escaping () -> Void) { self.call = call }
}
private final class DataCompletion: @unchecked Sendable {
    let call: (Data?) -> Void
    init(_ call: @escaping (Data?) -> Void) { self.call = call }
}
#endif
