import Darwin
import dnssd
import Foundation
import Network

/// Dynamic port discovery for iOS `_remotepairing._tcp` on loopback (`lo0`),
/// plus a fast bounded high-port sweep if port 49152 is occupied by another listener.
enum LoopbackPortFinder {
    static let usual: UInt16 = 49152
    static let lockdown: UInt16 = 62078

    struct Advert: Equatable, Sendable {
        let port: UInt16
        let local: Bool
    }

    struct Hints: Equatable, Sendable {
        var adverts: [Advert] = []
        /// iOS refused Bonjour lookup because Local Network access is off.
        var denied = false
    }

    struct SweepResult: Equatable, Sendable {
        var openPorts: [UInt16] = []
        var tried = 0
        var elapsedMs = 0
        /// True when >48 high ports accepted TCP — indicates a proxy/VPN intercepting 10.7.0.1.
        var proxyIntercept = false
    }

    static func valid(_ port: UInt16) -> Bool {
        port >= usual && port != lockdown
    }

    /// Orders candidate ports from most certain to least certain:
    /// 1. Ports advertised on `lo0` (guaranteed to be this iPhone)
    /// 2. Last working port from this boot
    /// 3. Standard default 49152
    /// 4. Up to 6 non-loopback Bonjour adverts (in case `lo0` was filtered)
    static func order(_ hints: Hints, remembered: UInt16?) -> [UInt16] {
        let local = hints.adverts.filter(\.local).map(\.port)
        let others = hints.adverts.filter { !$0.local }.map(\.port)
        var seen = Set<UInt16>()
        var result: [UInt16] = []
        for port in local + [remembered, usual].compactMap({ $0 }) + others.prefix(6) {
            if valid(port), seen.insert(port).inserted {
                result.append(port)
            }
        }
        return result
    }

    // MARK: - Boot-scoped port cache

    private static let portKey = "phonedive.loopback.port"
    private static let bootKey = "phonedive.loopback.boot"

    static func bootTime() -> Int {
        var value = timeval()
        var size = MemoryLayout<timeval>.size
        return sysctlbyname("kern.boottime", &value, &size, nil, 0) == 0 ? Int(value.tv_sec) : 0
    }

    static func remember(_ port: UInt16, store: UserDefaults = .standard, boot: Int = bootTime()) {
        guard valid(port) else { return }
        store.set(Int(port), forKey: portKey)
        store.set(boot, forKey: bootKey)
    }

    static func remembered(store: UserDefaults = .standard, boot: Int = bootTime()) -> UInt16? {
        guard boot > 0, abs(store.integer(forKey: bootKey) - boot) < 30 else { return nil }
        let raw = store.integer(forKey: portKey)
        guard let port = UInt16(exactly: raw), valid(port) else { return nil }
        return port
    }

    static func clearRemembered(store: UserDefaults = .standard) {
        store.removeObject(forKey: portKey)
        store.removeObject(forKey: bootKey)
    }

    // MARK: - Bonjour lo0 lookup

    /// Reads `_remotepairing._tcp` service records on `local.` without opening any device connection.
    /// Finishes immediately as soon as a loopback (`lo0`) record resolves, or after `timeout` seconds.
    static func look(timeout: Double = 1.5) async -> Hints {
        await withCheckedContinuation { reply in
            let search = BonjourPortSearch { reply.resume(returning: $0) }
            search.start(timeout: timeout)
        }
    }

    // MARK: - Fast non-blocking high-port TCP sweep

    /// Scans `49152...65535` (skipping `62078` and `skipping`) against `host` in parallel batches of 64 sockets.
    /// Closed ports on loopback refuse in <0.2 ms, so the entire high-port range completes in ~1–3 seconds.
    static func sweepTCP(
        host: String = "10.7.0.1",
        skipping: Set<UInt16> = [],
        maxSeconds: Double = 6.0,
        maxOpenCandidates: Int = 16
    ) async -> SweepResult {
        await withCheckedContinuation { cont in
            Thread.detachNewThread {
                cont.resume(returning: runSweepSync(
                    host: host,
                    skipping: skipping,
                    maxSeconds: maxSeconds,
                    maxOpenCandidates: maxOpenCandidates
                ))
            }
        }
    }

    private static func runSweepSync(
        host: String,
        skipping: Set<UInt16>,
        maxSeconds: Double,
        maxOpenCandidates: Int
    ) -> SweepResult {
        var addr4 = in_addr()
        guard host.withCString({ inet_pton(AF_INET, $0, &addr4) }) == 1 else {
            return SweepResult()
        }

        let startNs = DispatchTime.now().uptimeNanoseconds
        let deadlineNs = startNs + UInt64(maxSeconds * 1_000_000_000)
        var ports: [UInt16] = []
        ports.reserveCapacity(Int(UInt16.max - usual) + 1)
        for p in usual...UInt16.max where p != lockdown && !skipping.contains(p) {
            ports.append(p)
        }

        let batchSize = 64
        let proxyThreshold = 48
        var openPorts: [UInt16] = []
        var tried = 0
        var proxyIntercept = false
        var idx = 0

        while idx < ports.count && DispatchTime.now().uptimeNanoseconds < deadlineNs {
            let end = min(idx + batchSize, ports.count)
            var pending: [(fd: Int32, port: UInt16)] = []
            pending.reserveCapacity(end - idx)

            for p in ports[idx..<end] {
                let fd = socket(AF_INET, SOCK_STREAM, 0)
                guard fd >= 0 else { continue }
                var noSig: Int32 = 1
                _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSig, socklen_t(MemoryLayout<Int32>.size))
                _ = fcntl(fd, F_SETFL, O_NONBLOCK)

                var sin = sockaddr_in()
                sin.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                sin.sin_family = sa_family_t(AF_INET)
                sin.sin_port = p.bigEndian
                sin.sin_addr = addr4

                let rc = withUnsafePointer(to: &sin) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
                tried += 1
                if rc == 0 {
                    openPorts.append(p)
                    close(fd)
                } else if errno == EINPROGRESS {
                    pending.append((fd, p))
                } else {
                    close(fd)
                }
            }
            idx = end

            if !pending.isEmpty {
                let batchDeadline = min(deadlineNs, DispatchTime.now().uptimeNanoseconds + 180_000_000)
                while !pending.isEmpty {
                    let now = DispatchTime.now().uptimeNanoseconds
                    if now >= batchDeadline { break }
                    let waitMs = max(1, Int32((batchDeadline - now) / 1_000_000))
                    var pfds = pending.map { pollfd(fd: $0.fd, events: Int16(POLLOUT), revents: 0) }
                    let prc = poll(&pfds, nfds_t(pfds.count), waitMs)
                    if prc <= 0 { break }
                    var stillPending: [(fd: Int32, port: UInt16)] = []
                    for (i, item) in pending.enumerated() {
                        if pfds[i].revents == 0 {
                            stillPending.append(item)
                            continue
                        }
                        var soErr: Int32 = 0
                        var len = socklen_t(MemoryLayout<Int32>.size)
                        if getsockopt(item.fd, SOL_SOCKET, SO_ERROR, &soErr, &len) == 0, soErr == 0 {
                            openPorts.append(item.port)
                        }
                        close(item.fd)
                    }
                    pending = stillPending
                }
                for item in pending { close(item.fd) }
            }

            if openPorts.count > proxyThreshold {
                proxyIntercept = true
                break
            }
            // Stop early once we have found plenty of live listeners, unless checking for proxy intercept
            if openPorts.count >= maxOpenCandidates && tried >= 512 {
                break
            }
        }

        let elapsedMs = Int((DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000)
        return SweepResult(
            openPorts: proxyIntercept ? [] : openPorts,
            tried: tried,
            elapsedMs: elapsedMs,
            proxyIntercept: proxyIntercept
        )
    }
}

private final class BonjourPortSearch: @unchecked Sendable {
    private let queue = DispatchQueue(label: "app.phonedive.portsearch")
    private let loopback = if_nametoindex("lo0")
    private var refs: [DNSServiceRef] = []
    private var hints = LoopbackPortFinder.Hints()
    private var reply: ((LoopbackPortFinder.Hints) -> Void)?
    private var retained: Unmanaged<BonjourPortSearch>?

    init(_ reply: @escaping (LoopbackPortFinder.Hints) -> Void) {
        self.reply = reply
    }

    func start(timeout: Double) {
        queue.async { [self] in
            let me = Unmanaged.passRetained(self)
            retained = me
            var ref: DNSServiceRef?
            let code = DNSServiceBrowse(
                &ref, 0, 0, "_remotepairing._tcp", "local.",
                { _, flags, interface, error, name, type, domain, context in
                    guard let context, let name, let type, let domain else { return }
                    let search = Unmanaged<BonjourPortSearch>.fromOpaque(context).takeUnretainedValue()
                    search.found(flags, interface, error, name, type, domain)
                },
                me.toOpaque()
            )
            guard code == kDNSServiceErr_NoError, let ref else {
                failed(code)
                finish()
                return
            }
            refs.append(ref)
            DNSServiceSetDispatchQueue(ref, queue)
            queue.asyncAfter(deadline: .now() + timeout) { [self] in
                finish()
            }
        }
    }

    private func failed(_ code: DNSServiceErrorType) {
        if code == kDNSServiceErr_PolicyDenied || code == kDNSServiceErr_NoAuth {
            hints.denied = true
        }
    }

    private func found(
        _ flags: DNSServiceFlags,
        _ interface: UInt32,
        _ error: DNSServiceErrorType,
        _ name: UnsafePointer<CChar>,
        _ type: UnsafePointer<CChar>,
        _ domain: UnsafePointer<CChar>
    ) {
        guard reply != nil else { return }
        guard error == kDNSServiceErr_NoError else {
            failed(error)
            if hints.denied { finish() }
            return
        }
        guard (flags & kDNSServiceFlagsAdd) != 0, refs.count < 24, let retained else { return }
        var ref: DNSServiceRef?
        let code = DNSServiceResolve(
            &ref, 0, interface, name, type, domain,
            { _, _, interface, error, _, _, port, _, _, context in
                guard let context, error == kDNSServiceErr_NoError else { return }
                Unmanaged<BonjourPortSearch>.fromOpaque(context)
                    .takeUnretainedValue()
                    .resolved(UInt16(bigEndian: port), interface)
            },
            retained.toOpaque()
        )
        guard code == kDNSServiceErr_NoError, let ref else {
            failed(code)
            return
        }
        refs.append(ref)
        DNSServiceSetDispatchQueue(ref, queue)
    }

    private func resolved(_ port: UInt16, _ interface: UInt32) {
        guard reply != nil, LoopbackPortFinder.valid(port) else { return }
        let advert = LoopbackPortFinder.Advert(port: port, local: interface == loopback)
        if !hints.adverts.contains(advert) {
            hints.adverts.append(advert)
        }
        if advert.local {
            finish()
        }
    }

    private func finish() {
        guard let done = reply else { return }
        reply = nil
        refs.forEach(DNSServiceRefDeallocate)
        refs.removeAll()
        done(hints)
        retained?.release()
        retained = nil
    }
}

/// Detects whether the user's own VPN (e.g. Clash Mi/mihomo, sing-box, Surge, Shadowrocket)
/// already reflects `10.7.0.1` back to this iPhone, so PhoneDive can share it instead of replacing it.
enum UserVPNLoopbackProbe {
    static let peer = "10.7.0.1"

    static func hasOtherVPN() -> Bool {
        tunnels().contains(where: isOtherVPN)
    }

    /// Excludes Apple's cellular CLAT (`192.0.0.0/24`) and PhoneDive's own tunnel interface (`10.7.0.2`).
    static func isOtherVPN(_ address: [UInt8]) -> Bool {
        address.count == 4 && Array(address.prefix(3)) != [192, 0, 0] && address != [10, 7, 0, 2]
    }

    private static func tunnels() -> [[UInt8]] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(first) }
        return sequence(first: first, next: { $0.pointee.ifa_next }).compactMap { item in
            let name = String(cString: item.pointee.ifa_name)
            guard ["utun", "ipsec", "ppp"].contains(where: name.hasPrefix),
                  (item.pointee.ifa_flags & UInt32(IFF_UP)) != 0,
                  let addr = item.pointee.ifa_addr,
                  addr.pointee.sa_family == sa_family_t(AF_INET) else { return nil }
            var ip = UnsafeRawPointer(addr).load(as: sockaddr_in.self).sin_addr
            return withUnsafeBytes(of: &ip) { Array($0) }
        }
    }

    /// Proves that `address` (`10.7.0.1`) returns packets to this phone by sending a 16-byte random
    /// nonce to our own ephemeral TCP listener through `address`.
    static func returns(to address: String = peer, timeoutMs: Int32 = 700) async -> Bool {
        await withCheckedContinuation { reply in
            Thread.detachNewThread {
                reply.resume(returning: checkSync(address, timeoutMs))
            }
        }
    }

    private static func checkSync(_ address: String, _ timeoutMs: Int32) -> Bool {
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        let client = socket(AF_INET, SOCK_STREAM, 0)
        defer {
            if listener >= 0 { close(listener) }
            if client >= 0 { close(client) }
        }
        guard listener >= 0, client >= 0 else { return false }
        for fd in [listener, client] {
            var on: Int32 = 1
            _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { return false }
        }
        var here = sockaddr_in()
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        here.sin_len = UInt8(size)
        here.sin_family = sa_family_t(AF_INET)
        guard withSockAddr(&here, { bind(listener, $0, size) }) == 0,
              listen(listener, 1) == 0,
              withSockAddr(&here, { getsockname(listener, $0, &size) }) == 0 else { return false }

        var there = here
        guard address.withCString({ inet_pton(AF_INET, $0, &there.sin_addr) }) == 1 else { return false }

        let began = DispatchTime.now().uptimeNanoseconds
        func left() -> Int32 {
            max(0, timeoutMs - Int32((DispatchTime.now().uptimeNanoseconds - began) / 1_000_000))
        }
        func ready(_ fd: Int32, _ events: Int32) -> Bool {
            var item = pollfd(fd: fd, events: Int16(events), revents: 0)
            return poll(&item, 1, left()) == 1 && (item.revents & Int16(events)) != 0
        }

        let rc = withSockAddr(&there) { connect(client, $0, size) }
        guard (rc == 0 || errno == EINPROGRESS), ready(client, POLLOUT) else { return false }

        var token = [UInt8](repeating: 0, count: 16)
        arc4random_buf(&token, token.count)
        guard send(client, token, token.count, 0) == token.count,
              ready(listener, POLLIN) else { return false }

        let accepted = accept(listener, nil, nil)
        guard accepted >= 0 else { return false }
        defer { close(accepted) }
        guard ready(accepted, POLLIN) else { return false }

        var answer = [UInt8](repeating: 0, count: token.count)
        return recv(accepted, &answer, answer.count, MSG_WAITALL) == answer.count && answer == token
    }

    private static func withSockAddr(
        _ address: inout sockaddr_in,
        _ body: (UnsafeMutablePointer<sockaddr>) -> Int32
    ) -> Int32 {
        withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1, body)
        }
    }
}

/// Checks whether iOS reports Developer Mode status via `sysctlbyname`.
/// Returns `nil` if iOS declines to report (never treat `nil` as disabled).
enum DeveloperModeProbe {
    static func enabled() -> Bool? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("security.mac.amfi.developer_mode_status", &value, &size, nil, 0) == 0 else {
            return nil
        }
        return value != 0
    }
}

/// Lightweight snapshot of the underlying network interfaces (independent of an active VPN).
enum NetworkKind: String, Sendable {
    case wifi, cellular, other, offline, unknown

    static func current(timeoutMs: Int = 350) async -> NetworkKind {
        async let hasWifi = hasInterface(.wifi, timeoutMs: timeoutMs)
        async let hasCell = hasInterface(.cellular, timeoutMs: timeoutMs)
        let (w, c) = await (hasWifi, hasCell)
        if w { return .wifi }
        if c { return .cellular }
        return .offline
    }

    private final class OnceResume: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        private let monitor: NWPathMonitor
        private let cont: CheckedContinuation<Bool, Never>

        init(monitor: NWPathMonitor, cont: CheckedContinuation<Bool, Never>) {
            self.monitor = monitor
            self.cont = cont
        }

        func finish(_ value: Bool) {
            lock.lock()
            let first = !done
            done = true
            lock.unlock()
            if first {
                monitor.cancel()
                cont.resume(returning: value)
            }
        }
    }

    private static func hasInterface(_ type: NWInterface.InterfaceType, timeoutMs: Int) async -> Bool {
        await withCheckedContinuation { cont in
            let monitor = NWPathMonitor(requiredInterfaceType: type)
            let box = OnceResume(monitor: monitor, cont: cont)
            monitor.pathUpdateHandler = { path in
                box.finish(path.status == .satisfied)
            }
            let queue = DispatchQueue(label: "app.phonedive.netprobe.\(type)")
            monitor.start(queue: queue)
            queue.asyncAfter(deadline: .now() + .milliseconds(timeoutMs)) {
                box.finish(false)
            }
        }
    }
}
