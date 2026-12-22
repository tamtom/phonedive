import Darwin
import DeviceHubClient
import DeviceHubCore
import DeviceHubPersistence
import DeviceHubTransport
import Foundation
import ImageIO
import PhoneProbeCore

enum LoopbackDiscoveryError: Error, Equatable, Sendable {
    case proxyIntercept
    case localNetworkDenied
    case cellularOnly
    case noServiceFound(triedPorts: Int)
}

/// Direct local-loopback connector (`10.7.0.1:<discovered-port>`) that resolves this phone's
/// `_remotepairing._tcp` port dynamically (Bonjour `lo0` -> boot-cached port -> 49152 -> bounded
/// high-port TCP sweep) while keeping full cryptographic Pair Verify + TLS-PSK + CoreDevice RSD.
enum DirectLoopbackConnector {
    struct ConnectOutcome: Sendable {
        let session: DeviceSession
        let port: UInt16
        let swept: Bool
    }

    struct ProbeReport: Sendable {
        let interfacesSummary: String
        let routeStatus: String
        let discoveredPort: UInt16
        let tcpReachable: Bool
        let tcpErrno: Int32
        let tcpMs: Int
        let pairVerifyOK: Bool
        let pairVerifyDetail: String
        let pairVerifyMs: Int

        var summaryLine: String {
            "port=\(discoveredPort) ifaces=[\(interfacesSummary)] route=\(routeStatus) " +
            "tcp=\(tcpReachable ? "ok" : "err(\(tcpErrno):\(String(cString: strerror(tcpErrno))))")(\(tcpMs)ms) " +
            "pairVerify=\(pairVerifyOK ? "ok" : pairVerifyDetail)(\(pairVerifyMs)ms)"
        }
    }

    static func buildRequest(
        persistence: PairingPersistenceClient,
        route: ConnectionRoute,
        deviceID: DeviceID? = nil,
        port: UInt16 = LoopbackPortFinder.usual
    ) async throws -> (request: NativeRemoteSessionRequest, record: TargetPairingRecord) {
        let records = try await persistence.pairingRecords()
        let record: TargetPairingRecord?
        if let deviceID {
            record = records.first(where: { $0.deviceID == deviceID })
        } else {
            record = records.first
        }
        guard let target = record else {
            throw DeviceHubError.needsPairing
        }
        let identity = try await persistence.loadOrCreateControllerIdentity()
        let controller = try NativeControllerIdentity(
            identifier: identity.identifier.rawValue,
            udid: identity.udid.rawValue,
            longTermSecretKey: identity.longTermSecretKey.withUnsafeBytes { Data($0) },
            alternateIRK: identity.alternateIRK.withUnsafeBytes { Data($0) }
        )
        let completion: NativePairingCompletion = switch target.completion {
        case .committedAfterM6: .committed
        case .provisionalAfterVerifiedM5: .provisional
        }
        let peerIRK = target.peerAlternateIRK.withUnsafeBytes { Data($0) }
        let nativeTarget = try NativeTargetPairingRecord(
            deviceID: target.deviceID,
            accountIdentifier: target.accountIdentifier.rawValue,
            peerIdentifier: target.peerIdentifier.rawValue,
            peerPublicKey: target.peerPublicKey.withUnsafeBytes { Data($0) },
            peerAlternateIRK: peerIRK,
            displayName: target.displayName,
            productType: target.productType,
            completion: completion
        )
        let serviceID = UUID()
        let authTag = LoopbackAuthTag.compute(alternateIRK: peerIRK, serviceIdentifier: serviceID.uuidString)
        let endpoint = try NativeResolvedEndpoint(
            family: .ipv4,
            address: Data(route.peerBytes),
            scopeID: 0,
            port: route.port(advertised: port)
        )
        let service = try NativeRemoteService(
            endpoint: endpoint,
            identifier: serviceID,
            authTags: [authTag]
        )
        let request = NativeRemoteSessionRequest(
            generation: SessionGeneration(rawValue: UUID()),
            controller: controller,
            target: nativeTarget,
            service: service
        )
        return (request, target)
    }

    /// Connects directly to `route.peerHost:<port>` via `NativeSessionClient`.
    static func connect(
        nativeSessions: NativeSessionClient,
        persistence: PairingPersistenceClient,
        route: ConnectionRoute,
        deviceID: DeviceID? = nil,
        port: UInt16 = LoopbackPortFinder.usual
    ) async throws -> DeviceSession {
        guard nativeSessions.capabilities.contains(.requiredLiveControl) else {
            throw DeviceHubError.unsupportedProtocolVersion
        }
        let (request, record) = try await buildRequest(
            persistence: persistence,
            route: route,
            deviceID: deviceID,
            port: port
        )
        let nativeSession: NativeSession
        do {
            nativeSession = try await nativeSessions.makeRemoteSession(request)
        } catch {
            throw mapFailure(error)
        }
        let initialSummary = DeviceSummary(
            id: record.deviceID,
            name: record.displayName,
            productType: record.productType,
            operatingSystemVersion: record.operatingSystemVersion,
            pairingState: .paired,
            reachability: .reachable
        )
        let op = await DirectLoopbackSessionActor.make(
            nativeSession: nativeSession,
            generation: request.generation,
            initialDevice: initialSummary,
            persistence: persistence
        )
        do {
            try await op.start()
        } catch {
            await op.disconnect()
            throw error
        }
        return op.deviceSession
    }

    /// Finds the active `_remotepairing._tcp` port on this iPhone (Bonjour `lo0` -> cached boot port ->
    /// 49152 -> fast high-port TCP sweep) and opens a verified loopback session.
    static func connectDiscoveringPort(
        nativeSessions: NativeSessionClient,
        persistence: PairingPersistenceClient,
        route: ConnectionRoute,
        deviceID: DeviceID? = nil,
        hints: LoopbackPortFinder.Hints? = nil,
        allowSweep: Bool = true,
        onStatus: (@Sendable (String) -> Void)? = nil
    ) async throws -> ConnectOutcome {
        let resolvedHints: LoopbackPortFinder.Hints
        if let hints {
            resolvedHints = hints
        } else {
            resolvedHints = await LoopbackPortFinder.look(timeout: 1.2)
        }
        let candidates = LoopbackPortFinder.order(resolvedHints, remembered: LoopbackPortFinder.remembered())
        var tried = Set<UInt16>()
        var terminalError: Error?

        for port in candidates {
            tried.insert(port)
            let tcp = await Task.detached(priority: .userInitiated) {
                Self.probeTCP(host: route.peerHost, port: route.port(advertised: port), timeoutMs: 900)
            }.value
            guard tcp.ok else { continue }
            do {
                let session = try await connect(
                    nativeSessions: nativeSessions,
                    persistence: persistence,
                    route: route,
                    deviceID: deviceID,
                    port: port
                )
                LoopbackPortFinder.remember(port)
                return ConnectOutcome(session: session, port: port, swept: false)
            } catch let e as DeviceHubError where isDefinitiveDeviceError(e) {
                // We reached the real iOS pairing service on this port — don't sweep other ports!
                LoopbackPortFinder.remember(port)
                throw e
            } catch {
                terminalError = error
            }
        }

        if allowSweep {
            onStatus?(L10n.t("ctrl.sweeping_ports"))
            let sweep = await LoopbackPortFinder.sweepTCP(
                host: route.peerHost,
                skipping: tried,
                maxSeconds: 5.0
            )
            if sweep.proxyIntercept {
                throw LoopbackDiscoveryError.proxyIntercept
            }
            for port in sweep.openPorts {
                tried.insert(port)
                do {
                    let session = try await connect(
                        nativeSessions: nativeSessions,
                        persistence: persistence,
                        route: route,
                        deviceID: deviceID,
                        port: port
                    )
                    LoopbackPortFinder.remember(port)
                    return ConnectOutcome(session: session, port: port, swept: true)
                } catch let e as DeviceHubError where isDefinitiveDeviceError(e) {
                    LoopbackPortFinder.remember(port)
                    throw e
                } catch {
                    terminalError = error
                }
            }
        }

        if let terminalError { throw terminalError }
        if resolvedHints.denied { throw LoopbackDiscoveryError.localNetworkDenied }
        let net = await NetworkKind.current()
        if net == .cellular { throw LoopbackDiscoveryError.cellularOnly }
        throw LoopbackDiscoveryError.noServiceFound(triedPorts: tried.count)
    }

    private static func isDefinitiveDeviceError(_ error: DeviceHubError) -> Bool {
        switch error {
        case .developerModeDisabled,
             .developerImageUnavailable,
             .developerImageIncompatible,
             .peerAuthenticationFailed,
             .needsPairing:
            return true
        default:
            return false
        }
    }

    /// Runs an empirical diagnostic probe of active network interfaces, loopback route,
    /// dynamic port discovery, raw TCP, and cryptographic Pair Verify.
    static func probe(
        nativeSessions: NativeSessionClient,
        persistence: PairingPersistenceClient,
        route: ConnectionRoute,
        deviceID: DeviceID? = nil
    ) async -> ProbeReport {
        let ifaces = activeIPv4InterfacesSummary()
        let routeStatus = VPNRouteCheck.status(for: route).rawValue
        let hints = await LoopbackPortFinder.look(timeout: 1.2)
        let candidates = LoopbackPortFinder.order(hints, remembered: LoopbackPortFinder.remembered())
        var chosenPort = candidates.first ?? LoopbackPortFinder.usual

        let tcpStart = ContinuousClock.now
        var tcpResult: (ok: Bool, err: Int32) = (false, ECONNREFUSED)
        for p in candidates {
            let res = await Task.detached(priority: .userInitiated) {
                Self.probeTCP(host: route.peerHost, port: route.port(advertised: p), timeoutMs: 1200)
            }.value
            if res.ok {
                chosenPort = p
                tcpResult = res
                break
            }
            tcpResult = res
        }
        if !tcpResult.ok {
            let sweep = await LoopbackPortFinder.sweepTCP(host: route.peerHost, skipping: Set(candidates), maxSeconds: 4.0)
            if let open = sweep.openPorts.first {
                chosenPort = open
                tcpResult = (true, 0)
            }
        }
        let tcpMs = Int(tcpStart.duration(to: .now).components.seconds * 1000) +
            Int(tcpStart.duration(to: .now).components.attoseconds / 1_000_000_000_000_000)

        let pvStart = ContinuousClock.now
        var pvOK = false
        var pvDetail = "ok"
        do {
            let (request, _) = try await buildRequest(
                persistence: persistence,
                route: route,
                deviceID: deviceID,
                port: chosenPort
            )
            try await nativeSessions.verifyRemotePairing(request)
            pvOK = true
            LoopbackPortFinder.remember(chosenPort)
        } catch let failure as NativeSessionFailure {
            pvDetail = "\(failure.code)@\(failure.stage)"
        } catch {
            pvDetail = error.localizedDescription
        }
        let pvMs = Int(pvStart.duration(to: .now).components.seconds * 1000) +
            Int(pvStart.duration(to: .now).components.attoseconds / 1_000_000_000_000_000)

        return ProbeReport(
            interfacesSummary: ifaces,
            routeStatus: routeStatus,
            discoveredPort: chosenPort,
            tcpReachable: tcpResult.ok,
            tcpErrno: tcpResult.err,
            tcpMs: tcpMs,
            pairVerifyOK: pvOK,
            pairVerifyDetail: pvDetail,
            pairVerifyMs: pvMs
        )
    }

    private static func probeTCP(host: String, port: UInt16, timeoutMs: Int32) -> (ok: Bool, err: Int32) {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return (false, errno) }
        defer { close(fd) }

        let flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0 { _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK) }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        guard host.withCString({ inet_pton(AF_INET, $0, &addr.sin_addr) }) == 1 else {
            return (false, EINVAL)
        }

        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if rc == 0 { return (true, 0) }
        if errno != EINPROGRESS { return (false, errno) }

        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        let prc = poll(&pfd, 1, timeoutMs)
        if prc == 0 { return (false, ETIMEDOUT) }
        if prc < 0 { return (false, errno) }

        var soErr: Int32 = 0
        var len = socklen_t(MemoryLayout<Int32>.size)
        if getsockopt(fd, SOL_SOCKET, SO_ERROR, &soErr, &len) != 0 {
            return (false, errno)
        }
        return (soErr == 0, soErr)
    }

    static func activeIPv4InterfacesSummary() -> String {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let head = list else { return "none" }
        defer { freeifaddrs(head) }
        var items: [String] = []
        var cur: UnsafeMutablePointer<ifaddrs>? = head
        while let item = cur {
            defer { cur = item.pointee.ifa_next }
            let flags = Int32(item.pointee.ifa_flags)
            guard (flags & IFF_UP) != 0, (flags & IFF_RUNNING) != 0 else { continue }
            guard let addr = item.pointee.ifa_addr, Int32(addr.pointee.sa_family) == AF_INET else { continue }
            let name = String(cString: item.pointee.ifa_name)
            if name == "lo0" { continue }
            var sin = UnsafeRawPointer(addr).assumingMemoryBound(to: sockaddr_in.self).pointee
            var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            let ip = inet_ntop(AF_INET, &sin.sin_addr, &buf, socklen_t(INET_ADDRSTRLEN))
                .map { String(cString: $0) } ?? "?"
            items.append("\(name)=\(ip)")
        }
        return items.isEmpty ? "none" : items.joined(separator: ",")
    }

    static func mapFailure(_ failure: NativeSessionFailure) -> DeviceHubError {
        switch failure.code {
        case "bonjour_authentication_failed", "pair_verify_failed":
            return .peerAuthenticationFailed
        case "developer_mode_disabled":
            return .developerModeDisabled
        case "developer_image_unavailable":
            return .developerImageUnavailable
        case "developer_image_incompatible":
            return .developerImageIncompatible
        case "remote_pairing_connect_failed":
            return .deviceOffline
        case "screenshot_capture_failed", "screenshot_service_connect_failed", "screenshot_service_unavailable":
            return .decoderFailed
        default:
            return .secureConnectionFailed
        }
    }
}

private actor DirectLoopbackControl {
    private weak var op: DirectLoopbackSessionActor?
    func bind(_ op: DirectLoopbackSessionActor) { self.op = op }
    func send(_ command: DeviceCommand) async throws {
        guard let op else { throw DeviceHubError.connectionLost }
        try await op.send(command)
    }
    func disconnect() async { await op?.disconnect() }
}

private actor DirectLoopbackSessionActor {
    nonisolated let deviceSession: DeviceSession

    private let generation: SessionGeneration
    private let persistence: PairingPersistenceClient
    private let eventContinuation: AsyncThrowingStream<SessionUpdate, Error>.Continuation
    private let frameContinuation: AsyncStream<RemoteDisplayFrame>.Continuation
    private var nativeSession: NativeSession?
    private var summary: DeviceSummary
    private var displayGeometry: NativeDisplayGeometry?
    private var didEmitHIDReadiness = false
    private var processingTask: Task<Void, Never>?
    private var cleanedUp = false

    static func make(
        nativeSession: NativeSession,
        generation: SessionGeneration,
        initialDevice: DeviceSummary,
        persistence: PairingPersistenceClient
    ) async -> DirectLoopbackSessionActor {
        let eventPipe = AsyncThrowingStream<SessionUpdate, Error>.makeStream(bufferingPolicy: .bufferingOldest(64))
        let framePipe = AsyncStream<RemoteDisplayFrame>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let control = DirectLoopbackControl()
        let session = DeviceSession(
            id: DeviceSessionID(rawValue: generation.rawValue),
            device: initialDevice,
            events: eventPipe.stream,
            frames: framePipe.stream,
            command: { try await control.send($0) },
            disconnect: { await control.disconnect() }
        )
        let actor = DirectLoopbackSessionActor(
            nativeSession: nativeSession,
            generation: generation,
            initialDevice: initialDevice,
            persistence: persistence,
            eventContinuation: eventPipe.continuation,
            frameContinuation: framePipe.continuation,
            deviceSession: session
        )
        await control.bind(actor)
        return actor
    }

    private init(
        nativeSession: NativeSession,
        generation: SessionGeneration,
        initialDevice: DeviceSummary,
        persistence: PairingPersistenceClient,
        eventContinuation: AsyncThrowingStream<SessionUpdate, Error>.Continuation,
        frameContinuation: AsyncStream<RemoteDisplayFrame>.Continuation,
        deviceSession: DeviceSession
    ) {
        self.nativeSession = nativeSession
        self.generation = generation
        self.summary = initialDevice
        self.persistence = persistence
        self.eventContinuation = eventContinuation
        self.frameContinuation = frameContinuation
        self.deviceSession = deviceSession
    }

    func start() async throws {
        guard let nativeSession else { throw DeviceHubError.connectionLost }
        processingTask = Task { [weak self] in
            await self?.consume(nativeSession.events)
        }
        do {
            try await nativeSession.start()
        } catch {
            throw DirectLoopbackConnector.mapFailure(error)
        }
    }

    func send(_ command: DeviceCommand) async throws {
        guard let nativeSession else { throw DeviceHubError.connectionLost }
        if case .releaseAllInput = command {
            // always allowed
        } else if !didEmitHIDReadiness {
            throw DeviceHubError.deviceBusy
        }
        do {
            try await nativeSession.send(command)
        } catch {
            throw DirectLoopbackConnector.mapFailure(error)
        }
    }

    func disconnect() async {
        processingTask?.cancel()
        processingTask = nil
        await cleanup()
    }

    private func consume(_ events: AsyncThrowingStream<NativeSessionEvent, Error>) async {
        do {
            for try await event in events {
                try Task.checkCancellation()
                try await handle(event)
                if case .completed = event { break }
            }
            finishEvents(with: nil)
            await cleanup()
        } catch is CancellationError {
            await cleanup()
        } catch let error as DeviceHubError {
            finishEvents(with: error)
            await cleanup()
        } catch let failure as NativeSessionFailure {
            finishEvents(with: DirectLoopbackConnector.mapFailure(failure))
            await cleanup()
        } catch {
            finishEvents(with: .secureConnectionFailed)
            await cleanup()
        }
    }

    private func handle(_ event: NativeSessionEvent) async throws {
        switch event {
        case .started, .authenticated:
            break
        case let .phaseChanged(phase):
            if let mapped = mapPhase(phase) {
                emit(.phaseChanged(mapped))
            }
        case .inputReady:
            if !didEmitHIDReadiness {
                didEmitHIDReadiness = true
                emit(.hidReadinessChanged(.ready))
            }
        case let .displayGeometry(geometry):
            displayGeometry = geometry
        case let .pairRecordCommitted(requestID, peer):
            guard peer.deviceID == summary.id, let nativeSession else {
                throw DeviceHubError.peerAuthenticationFailed
            }
            do {
                let record = try await persistence.commitM6(peer.deviceID, Date())
                try await nativeSession.completePersistence(requestID, outcome: .succeeded)
                summary = DeviceSummary(
                    id: record.deviceID,
                    name: record.displayName,
                    productType: record.productType,
                    operatingSystemVersion: record.operatingSystemVersion,
                    pairingState: .paired,
                    reachability: .reachable
                )
                emit(.deviceInfoUpdated(summary))
            } catch let failure as NativeSessionFailure {
                throw DirectLoopbackConnector.mapFailure(failure)
            } catch {
                try? await nativeSession.completePersistence(requestID, outcome: .failed)
                throw DeviceHubError.corruptPairingRecord
            }
        case let .rsdReady(metadata):
            guard metadata.uniqueDeviceID == summary.id, metadata.productType == summary.productType else {
                throw DeviceHubError.peerAuthenticationFailed
            }
            if let osVer = metadata.operatingSystemVersion,
               let auth = try? AuthenticatedRSDMetadata(operatingSystemVersion: osVer),
               let record = try? await persistence.enrichFromAuthenticatedRSD(auth, summary.id) {
                summary = DeviceSummary(
                    id: record.deviceID,
                    name: record.displayName,
                    productType: record.productType,
                    operatingSystemVersion: record.operatingSystemVersion,
                    pairingState: .paired,
                    reachability: .reachable
                )
                emit(.deviceInfoUpdated(summary))
            }
        case let .screenshot(screenshot):
            let image = try decode(screenshot)
            let orientation: ScreenOrientation
            let nativePixels: PixelSize
            if let displayGeometry {
                orientation = displayGeometry.orientation
                nativePixels = displayGeometry.pixelSize
                guard screenshot.pixelSize == orientation.orientedSize(for: nativePixels) else { return }
            } else if screenshot.pixelSize.width > screenshot.pixelSize.height {
                orientation = .landscapeLeft
                nativePixels = PixelSize(width: screenshot.pixelSize.height, height: screenshot.pixelSize.width)
            } else {
                orientation = .portrait
                nativePixels = screenshot.pixelSize
            }
            let metadata = ScreenshotMetadata(
                generation: generation,
                receivedAt: Date(),
                pixelSize: nativePixels,
                orientation: orientation
            )
            frameContinuation.yield(RemoteDisplayFrame(metadata: .screenshot(metadata), image: image))
            emit(.screenshot(metadata))
        case let .failed(failure):
            throw failure
        case .cancelled:
            throw CancellationError()
        case .completed:
            break
        case .displayFirstFrame:
            emit(.displayReady)
        case .pairingCode, .pairingListenerReady, .pairRecordProvisional:
            throw DeviceHubError.secureConnectionFailed
        }
    }

    private func decode(_ screenshot: NativeScreenshot) throws -> CGImage {
        guard let source = CGImageSourceCreateWithData(screenshot.bytes as CFData, nil),
              CGImageSourceGetCount(source) == 1,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              image.width == screenshot.pixelSize.width,
              image.height == screenshot.pixelSize.height else {
            throw DeviceHubError.decoderFailed
        }
        return image
    }

    private func mapPhase(_ phase: NativeConnectionPhase) -> ConnectionPhase? {
        switch phase {
        case .idle: .locating
        case .verifyingPairing: .verifyingPairing
        case .openingTunnel: .openingTunnel
        case .discoveringServices: .discoveringServices
        case .capturingScreenshot: .capturingScreenshot
        case .preparingDevice: .preparingDeveloperServices
        case .openingInput, .startingDisplayStream, .waitingForVideoReceiver: .startingDisplay
        case .ready, .streaming: .ready
        case .awaitingPairingPeer, .bindingPairingListener, .pairing, .persistingPairRecord: nil
        }
    }

    private func emit(_ event: DeviceSessionEvent) {
        _ = eventContinuation.yield(SessionUpdate(generation: generation, event: event))
    }

    private func finishEvents(with error: DeviceHubError?) {
        _ = eventContinuation.yield(SessionUpdate(generation: generation, event: .ended(error)))
        if let error {
            eventContinuation.finish(throwing: error)
        } else {
            eventContinuation.finish()
        }
    }

    private func cleanup() async {
        guard !cleanedUp else { return }
        cleanedUp = true
        frameContinuation.finish()
        eventContinuation.finish()
        let session = nativeSession
        nativeSession = nil
        if let session {
            try? await session.cancel()
        }
    }
}
