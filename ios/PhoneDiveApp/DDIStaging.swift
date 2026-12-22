import CryptoKit
import Foundation

/// Pre-VPN resumable Cryptex1 Developer Disk Image (Xcode 27C47, ~20.5 MB) downloader & cache.
///
/// Downloads and verifies all 5 pinned files BEFORE starting the local loopback VPN — so the user's
/// own VPN stays connected if GitHub is blocked — and supports HTTP `Range:` byte-resuming across
/// 3 mirrors (GitHub, cdn.jsdelivr.net, fastly.jsdelivr.net), matching `PallavAg/mobile-dive`.
enum DDIStaging {
    struct Asset: Sendable {
        let key: String
        let name: String
        let size: Int
        let sha256: String
    }

    static let folderName = "phonedive-ddi-27C47"

    static let manifest = Asset(
        key: "",
        name: "BuildManifest.plist",
        size: 804_097,
        sha256: "82dfaea6380c3c4e4c9f2d367b0f8524d3ccf3669ad5ce7d4a4f84b9daed61cb"
    )

    static let payloads: [Asset] = [
        Asset(key: "Cryptex1,CryptexInfoPlist", name: "Image.dmg.cryptex_info", size: 428,
              sha256: "d4cc2a0ac05e7df055e508a121188f046e0c811fb51df3196b47fa6d27631dfc"),
        Asset(key: "Cryptex1,GenericTrustCache", name: "Image.dmg.trustcache", size: 1_983,
              sha256: "d679b8aba65c3b38a0effb50c6e64865bcf83501bf614e212bd1343731b540ba"),
        Asset(key: "Cryptex1,GenericVolume", name: "Image.dmg.root_hash", size: 229,
              sha256: "757685da3dbc0d572682359ae9fb6ddcc53bf46f9af178359d55a03c6d40f500"),
        Asset(key: "Cryptex1,GenericDmg", name: "Image.dmg", size: 19_717_632,
              sha256: "e4b0de4bdf85edaacd01da60813e19aace08c727acb4ceb0e5309c7a3d2d8cea"),
    ]

    static let mirrors: [URL] = [
        URL(string: "https://raw.githubusercontent.com/doronz88/DeveloperDiskImage/69c05aa371c3b85178bd293eea030a4bfb40b847/PersonalizedImages/Xcode_iOS_DDI_Cryptex/")!,
        URL(string: "https://cdn.jsdelivr.net/gh/doronz88/DeveloperDiskImage@69c05aa371c3b85178bd293eea030a4bfb40b847/PersonalizedImages/Xcode_iOS_DDI_Cryptex/")!,
        URL(string: "https://fastly.jsdelivr.net/gh/doronz88/DeveloperDiskImage@69c05aa371c3b85178bd293eea030a4bfb40b847/PersonalizedImages/Xcode_iOS_DDI_Cryptex/")!,
    ]

    private static var cacheRoot: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
    }

    static func discard() {
        try? FileManager.default.removeItem(at: cacheRoot.appendingPathComponent(folderName, isDirectory: true))
        try? FileManager.default.removeItem(at: cacheRoot.appendingPathComponent(folderName + ".part"))
    }

    static func matches(_ data: Data, _ asset: Asset) -> Bool {
        data.count == asset.size
            && SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == asset.sha256
    }

    /// Downloads (or resumes) all 5 pinned DDI files into `Caches/phonedive-ddi-27C47/` and returns the verified directory.
    static func stage(progress: @escaping @Sendable (Int) -> Void) async throws -> URL {
        let files = [manifest] + payloads
        let totalBytes = files.reduce(0) { $0 + $1.size }
        let directory = cacheRoot.appendingPathComponent(folderName, isDirectory: true)
        let partFile = cacheRoot.appendingPathComponent(folderName + ".part")
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

        var doneBytes = 0
        progress(0)

        for asset in files {
            try Task.checkCancellation()
            let offset = doneBytes
            let target = directory.appendingPathComponent(asset.name)
            var body = (try? Data(contentsOf: target)) ?? Data()
            let alreadyValid = matches(body, asset)

            if !alreadyValid {
                try? fm.removeItem(at: target)
                var partial = asset.name == "Image.dmg" ? ((try? Data(contentsOf: partFile)) ?? Data()) : Data()
                if partial.count >= asset.size { partial = Data() }

                var fetched: Data? = nil
                for turn in 0..<(mirrors.count * 2) {
                    try Task.checkCancellation()
                    let mirror = mirrors[turn % mirrors.count]
                    let transfer = ResumableTransfer(limit: asset.size, resume: partial) { received in
                        let pct = min(99, (offset + received) * 100 / max(1, totalBytes))
                        progress(pct)
                    }
                    let req = makeRequest(asset: asset, mirror: mirror, offset: partial.count)
                    do {
                        let result = try await transfer.fetch(req)
                        if matches(result, asset) {
                            fetched = result
                            break
                        }
                        // Integrity mismatch on this mirror — restart clean on the next mirror.
                        partial = Data()
                    } catch {
                        if Task.isCancelled { throw CancellationError() }
                        let got = transfer.received
                        partial = got.count < asset.size ? got : Data()
                        if asset.name == "Image.dmg", !partial.isEmpty {
                            try? partial.write(to: partFile, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                        }
                    }
                    try? await Task.sleep(for: .milliseconds(350))
                }

                guard let finalData = fetched, matches(finalData, asset) else {
                    throw NSError(domain: "PhoneDive.DDIStaging", code: 1, userInfo: [
                        NSLocalizedDescriptionKey: "Failed to download verified \(asset.name)"
                    ])
                }
                body = finalData
                try body.write(to: target, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            }

            doneBytes += body.count
            progress(min(99, doneBytes * 100 / max(1, totalBytes)))
        }

        try? fm.removeItem(at: partFile)
        progress(100)
        return directory
    }

    private static func makeRequest(asset: Asset, mirror: URL, offset: Int) -> URLRequest {
        var req = URLRequest(url: mirror.appendingPathComponent(asset.name))
        if offset > 0 {
            req.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range")
        }
        req.setValue("PhoneDive/1", forHTTPHeaderField: "User-Agent")
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.timeoutInterval = 25
        return req
    }

    private final class ResumableTransfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let limit: Int
        private let resumed: Int
        private let onBytes: @Sendable (Int) -> Void
        private let lock = NSLock()
        private var body: Data
        private var accepted = false
        private var failed = false
        private var cancelled = false
        private var lastPercent = -1
        private var activeTask: URLSessionDataTask?
        private var continuation: CheckedContinuation<Data, Error>?

        var received: Data { lock.withLock { body } }

        init(limit: Int, resume: Data, onBytes: @escaping @Sendable (Int) -> Void) {
            self.limit = limit
            self.body = resume
            self.resumed = resume.count
            self.onBytes = onBytes
        }

        func fetch(_ request: URLRequest) async throws -> Data {
            try Task.checkCancellation()
            let config = URLSessionConfiguration.ephemeral
            config.httpCookieStorage = nil
            config.httpShouldSetCookies = false
            config.urlCredentialStorage = nil
            config.urlCache = nil
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            config.timeoutIntervalForRequest = 20
            config.timeoutIntervalForResource = 180
            let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
            defer { session.invalidateAndCancel() }

            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { cont in
                    let task = session.dataTask(with: request)
                    lock.withLock {
                        continuation = cont
                        activeTask = task
                        if cancelled { task.cancel() } else { task.resume() }
                    }
                }
            } onCancel: {
                self.lock.withLock {
                    self.cancelled = true
                    self.activeTask?.cancel()
                }
            }
        }

        func urlSession(
            _ session: URLSession,
            dataTask: URLSessionDataTask,
            didReceive response: URLResponse,
            completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
        ) {
            guard let http = response as? HTTPURLResponse,
                  [200, 206].contains(http.statusCode),
                  http.url?.scheme == "https" else {
                lock.withLock { failed = true }
                completionHandler(.cancel)
                return
            }
            let ok = lock.withLock { () -> Bool in
                if http.statusCode == 206 {
                    guard resumed > 0,
                          http.value(forHTTPHeaderField: "Content-Range")?.hasPrefix("bytes \(resumed)-") == true else {
                        failed = true
                        return false
                    }
                } else {
                    body.removeAll(keepingCapacity: true)
                }
                if http.expectedContentLength > Int64(limit - body.count) {
                    failed = true
                    return false
                }
                accepted = true
                return true
            }
            completionHandler(ok ? .allow : .cancel)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            let progressBytes: Int? = lock.withLock {
                guard accepted, !failed else { return nil }
                guard data.count <= limit - body.count else {
                    failed = true
                    dataTask.cancel()
                    return nil
                }
                body.append(data)
                let pct = body.count * 100 / max(1, limit)
                if pct > lastPercent {
                    lastPercent = pct
                    return body.count
                }
                return nil
            }
            if let bytes = progressBytes {
                onBytes(bytes)
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            let (cont, result): (CheckedContinuation<Data, Error>?, Result<Data, Error>) = lock.withLock {
                activeTask = nil
                let c = continuation
                continuation = nil
                if cancelled {
                    return (c, .failure(CancellationError()))
                }
                if failed || error != nil || !accepted {
                    return (c, .failure(error ?? URLError(.badServerResponse)))
                }
                return (c, .success(body))
            }
            cont?.resume(with: result)
        }
    }
}
