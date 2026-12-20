import AuthenticationServices
import CryptoKit
import Foundation
import Network
import Security
import UIKit

struct ChatGptModelInfo: Identifiable, Sendable, Codable, Hashable {
    let id: String
    let name: String
    /// The reasoning levels that the model accepts, in the order of the catalog.
    let efforts: [String]
    let defaultEffort: String?
    let description: String

    /// The reasoning levels of the Responses API, for a model that does not list its own.
    static let standardEfforts = ["low", "medium", "high"]
    /// Efficient model for visual understanding and computer use (OpenAI catalog, Dec 2026).
    static let defaultModel = "gpt-6.1-terra"
}

/// Official policy-compliant OpenAI Sign in with ChatGPT (SIWC) PKCE OAuth for iOS.
/// Uses `chatgpt.tokens.use.direct` against the public Responses API (`POST /v1/responses`), `store: false`.
@MainActor
final class ChatGptAuth: NSObject, ASWebAuthenticationPresentationContextProviding {
    private let prefs: PhoneDivePrefs
    private var activeSession: ASWebAuthenticationSession?

    private static let issuer = "https://auth.openai.com"
    private static let authorizeURL = "\(issuer)/api/accounts/authorize"
    private static let tokenURL = "\(issuer)/api/accounts/oauth/token"
    private static let revokeURL = "\(issuer)/api/accounts/oauth/revoke"
    private static let resource = "https://api.openai.com/v1"
    private static let planScope = "chatgpt.tokens.use.direct"
    private static let dynamicClient = "dynamic_agent_client"
    private static let callbackPath = "/auth/callback"

    init(prefs: PhoneDivePrefs) {
        self.prefs = prefs
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow) ?? ASPresentationAnchor()
    }

    func signIn(newAccount: Bool = false) async throws -> [ChatGptModelInfo] {
        let verifier = randomToken()
        let nonce = randomToken()
        let state = randomToken()
        let previousClient = newAccount ? nil : (prefs.chatGptPendingClient ?? prefs.chatGptClientId)
        let hostId = prefs.chatGptHostId

        let server = try LoopbackCallbackServer(path: Self.callbackPath)
        defer { server.stop() }
        let port = try await server.start()
        let callback = "http://127.0.0.1:\(port)\(Self.callbackPath)"

        var comps = URLComponents(string: Self.authorizeURL)!
        var items: [URLQueryItem] = [
            .init(name: "response_type", value: "code"),
            .init(name: "state", value: state),
            .init(name: "code_challenge", value: sha256Base64URL(verifier)),
            .init(name: "code_challenge_method", value: "S256"),
            .init(name: "redirect_uri", value: callback),
            .init(name: "nonce", value: nonce),
            .init(name: "scope", value: "openid profile email offline_access resource.invoke \(Self.planScope)"),
            .init(name: "client_id", value: previousClient ?? Self.dynamicClient),
            .init(name: "resource", value: Self.resource),
            .init(name: "ext_agent_host_id", value: hostId)
        ]
        if previousClient == nil {
            items.append(.init(name: "agent_name_hint", value: "PhoneDive"))
        }
        comps.queryItems = items
        guard let url = comps.url else { throw PlannerError("Could not build ChatGPT sign-in URL") }

        // Present Safari sheet while listening on 127.0.0.1
        let authSession = ASWebAuthenticationSession(url: url, callbackURLScheme: "phonedive") { _, _ in }
        authSession.presentationContextProvider = self
        authSession.prefersEphemeralWebBrowserSession = newAccount
        activeSession = authSession
        authSession.start()
        defer {
            authSession.cancel()
            activeSession = nil
        }

        let params = try await server.waitForCallback(expectedState: state, timeoutSeconds: 150)
        guard let code = params["code"], !code.isEmpty else {
            throw PlannerError("ChatGPT sign-in cancelled or missing authorization code")
        }
        let issuedClient = params["client_id"]
        guard let client = (issuedClient ?? previousClient), !client.isEmpty, client != Self.dynamicClient else {
            throw PlannerError("ChatGPT did not return an OAuth client ID")
        }
        if previousClient == nil { prefs.chatGptPendingClient = client }

        let tokenJson = try await postForm(url: Self.tokenURL, fields: [
            "grant_type": "authorization_code",
            "code": code,
            "code_verifier": verifier,
            "client_id": client,
            "redirect_uri": callback,
            "resource": Self.resource
        ])

        let scopes = (tokenJson["scope"] as? String ?? "").split(separator: " ").map(String.init)
        guard scopes.contains(Self.planScope) else {
            throw PlannerError("Plan token-sharing permission was not granted")
        }

        if let idToken = tokenJson["id_token"] as? String, !idToken.isEmpty {
            let subjectHash = try extractVerifiedSubject(jwt: idToken, expectedNonce: nonce)
            if prefs.chatGptClientId == client, let prev = prefs.chatGptSubjectHash, prev != subjectHash {
                throw PlannerError("Signed in with a different ChatGPT account — tap Switch Account")
            }
            prefs.chatGptSubjectHash = subjectHash
        }

        try saveTokens(json: tokenJson)
        prefs.chatGptPendingClient = nil
        prefs.chatGptClientId = client

        let models = (try? await fetchModels()) ?? []
        storeModels(models)
        return models
    }

    /// Fetches the model list again and stores it. Returns the new list.
    func refreshModels() async throws -> [ChatGptModelInfo] {
        let models = try await fetchModels()
        storeModels(models)
        return models
    }

    private func storeModels(_ models: [ChatGptModelInfo]) {
        guard !models.isEmpty else { return }
        prefs.chatGptModels = models
        prefs.chatGptModelsCache = models.map(\.id)
        if !models.contains(where: { $0.id == prefs.chatGptModel }) {
            prefs.chatGptModel = (models.first { $0.id == ChatGptModelInfo.defaultModel } ?? models[0]).id
        }
    }

    func bearerToken() async throws -> String {
        guard let current = prefs.chatGptAccessToken, !current.isEmpty,
              let client = prefs.chatGptClientId, !client.isEmpty else {
            throw PlannerError("Sign in with ChatGPT in PhoneDive first")
        }
        if Date().timeIntervalSince1970 + 45 < prefs.chatGptExpiresAt {
            return current
        }
        guard let refresh = prefs.chatGptRefreshToken, !refresh.isEmpty else {
            throw PlannerError("ChatGPT session expired — sign in again")
        }
        do {
            let json = try await postForm(url: Self.tokenURL, fields: [
                "grant_type": "refresh_token",
                "refresh_token": refresh,
                "client_id": client,
                "resource": Self.resource
            ])
            try saveTokens(json: json)
            guard let refreshed = prefs.chatGptAccessToken else {
                throw PlannerError("ChatGPT token missing after refresh")
            }
            return refreshed
        } catch {
            prefs.clearChatGptTokens()
            throw PlannerError("ChatGPT token refresh failed — sign in again")
        }
    }

    func fetchModels() async throws -> [ChatGptModelInfo] {
        let token = try await bearerToken()
        var req = URLRequest(url: URL(string: "\(Self.resource)/models")!)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw PlannerError("Models list failed")
        }
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        let arr = (obj["models"] as? [[String: Any]]) ?? (obj["data"] as? [[String: Any]]) ?? []
        var out: [(Int, ChatGptModelInfo)] = []
        var seen = Set<String>()
        for (index, m) in arr.enumerated() {
            if let vis = m["visibility"] as? String, vis != "list" { continue }
            let slug = (m["slug"] as? String) ?? ""
            let id = slug.isEmpty ? (m["id"] as? String ?? "") : slug
            guard !id.isEmpty else { continue }
            // A plain API catalog also lists image, audio and embedding models: keep only chat models.
            if slug.isEmpty, !(id.hasPrefix("gpt-") || id.range(of: #"^o\d"#, options: .regularExpression) != nil) { continue }
            guard seen.insert(id).inserted else { continue }
            let name = (m["display_name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? id
            let levels = (m["supported_reasoning_levels"] as? [Any]) ?? (m["supported_reasoning_efforts"] as? [Any]) ?? []
            let efforts: [String] = levels.compactMap { item in
                if let s = item as? String { return s.isEmpty ? nil : s }
                if let d = item as? [String: Any], let e = d["effort"] as? String, !e.isEmpty { return e }
                return nil
            }
            let def = (m["default_reasoning_level"] as? String) ?? (m["default_reasoning_effort"] as? String)
            let priority = (m["priority"] as? Int) ?? (1000 + index)
            out.append((priority, ChatGptModelInfo(
                id: id, name: name, efforts: efforts,
                defaultEffort: (def?.isEmpty ?? true) ? nil : def,
                description: (m["description"] as? String) ?? "")))
        }
        return out.sorted { $0.0 < $1.0 }.map(\.1)
    }

    func signOut() async {
        let refresh = prefs.chatGptRefreshToken
        let client = prefs.chatGptClientId
        prefs.clearChatGptTokens()
        if let refresh, !refresh.isEmpty, let client, !client.isEmpty {
            _ = try? await postForm(url: Self.revokeURL, fields: [
                "token": refresh,
                "token_type_hint": "refresh_token",
                "client_id": client
            ])
        }
    }

    private func saveTokens(json: [String: Any]) throws {
        guard let at = json["access_token"] as? String, !at.isEmpty else {
            throw PlannerError("Missing access_token from ChatGPT")
        }
        prefs.chatGptAccessToken = at
        if let rt = json["refresh_token"] as? String, !rt.isEmpty {
            prefs.chatGptRefreshToken = rt
        }
        let exp = (json["expires_in"] as? Double) ?? Double(json["expires_in"] as? Int ?? 3600)
        prefs.chatGptExpiresAt = Date().timeIntervalSince1970 + min(max(exp, 60), 86400)
    }

    private func postForm(url: String, fields: [String: String]) async throws -> [String: Any] {
        var req = URLRequest(url: URL(string: url)!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let body = fields.map { k, v in
            let ek = k.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? k
            let ev = v.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? v
            return "\(ek)=\(ev)"
        }.joined(separator: "&")
        req.httpBody = body.data(using: .utf8)

        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(code) else {
            let txt = String(data: data, encoding: .utf8)?.prefix(200) ?? ""
            throw PlannerError("Auth HTTP \(code): \(txt)")
        }
        if data.isEmpty { return [:] }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    private func extractVerifiedSubject(jwt: String, expectedNonce: String) throws -> String {
        let parts = jwt.split(separator: ".")
        guard parts.count == 3, let payloadData = base64URLDecode(String(parts[1])),
              let claims = try JSONSerialization.jsonObject(with: payloadData) as? [String: Any] else {
            throw PlannerError("Malformed id_token")
        }
        guard (claims["iss"] as? String) == Self.issuer,
              (claims["nonce"] as? String) == expectedNonce,
              let exp = claims["exp"] as? Double, exp > Date().timeIntervalSince1970,
              let sub = claims["sub"] as? String else {
            throw PlannerError("id_token claims validation failed")
        }
        return sha256Base64URL(sub)
    }

    private func randomToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return base64URLEncode(Data(bytes))
    }

    private func sha256Base64URL(_ s: String) -> String {
        let digest = SHA256.hash(data: Data(s.utf8))
        return base64URLEncode(Data(digest))
    }

    private func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private func base64URLDecode(_ str: String) -> Data? {
        var s = str.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s.append("=") }
        return Data(base64Encoded: s)
    }
}

/// Minimal local `127.0.0.1` HTTP callback listener for PKCE OAuth.
private final class LoopbackCallbackServer: @unchecked Sendable {
    private let path: String
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "app.phonedive.oauth")
    private var startContinuation: CheckedContinuation<UInt16, Error>?
    private var continuation: CheckedContinuation<[String: String], Error>?

    init(path: String) throws {
        self.path = path
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: params)
    }

    func start() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { cont in
            guard let listener else {
                cont.resume(throwing: PlannerError("Listener missing"))
                return
            }
            self.startContinuation = cont
            listener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    if let c = self.startContinuation, let port = listener.port?.rawValue {
                        self.startContinuation = nil
                        c.resume(returning: port)
                    }
                case .failed(let err):
                    if let c = self.startContinuation {
                        self.startContinuation = nil
                        c.resume(throwing: err)
                    }
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] conn in
                self?.handle(conn)
            }
            listener.start(queue: queue)
        }
    }

    func waitForCallback(expectedState: String, timeoutSeconds: Int) async throws -> [String: String] {
        try await withCheckedThrowingContinuation { cont in
            queue.async {
                self.continuation = cont
                self.queue.asyncAfter(deadline: .now() + .seconds(timeoutSeconds)) {
                    if let c = self.continuation {
                        self.continuation = nil
                        c.resume(throwing: PlannerError("Sign-in timed out"))
                    }
                }
            }
        }.filter { _ in true }.also { params in
            if params["state"] != expectedState || params["error"] != nil {
                throw PlannerError(params["error_description"] ?? params["error"] ?? "OAuth state mismatch")
            }
        }
    }

    private func handle(_ conn: NWConnection) {
        conn.start(queue: queue)
        conn.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, _, _ in
            guard let self, let data, let raw = String(data: data, encoding: .utf8) else {
                conn.cancel()
                return
            }
            let firstLine = raw.split(separator: "\r\n").first.map(String.init) ?? ""
            guard firstLine.hasPrefix("GET \(self.path)?") else {
                conn.cancel()
                return
            }
            let target = firstLine.dropFirst(4).split(separator: " ").first.map(String.init) ?? ""
            let comps = URLComponents(string: "http://127.0.0.1\(target)")
            var params: [String: String] = [:]
            for item in comps?.queryItems ?? [] {
                params[item.name] = item.value ?? ""
            }
            let html = "<html><body style='background:#090C12;color:#fff;font-family:-apple-system,sans-serif;text-align:center;padding:60px'><h2>PhoneDive connected!</h2><p>You can return to PhoneDive now.</p></body></html>"
            let resp = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nCache-Control: no-store\r\nConnection: close\r\nContent-Length: \(html.utf8.count)\r\n\r\n\(html)"
            conn.send(content: Data(resp.utf8), completion: .contentProcessed { _ in conn.cancel() })
            if let cont = self.continuation {
                self.continuation = nil
                cont.resume(returning: params)
            }
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }
}

private extension Dictionary {
    func also(_ block: (Self) throws -> Void) rethrows -> Self {
        try block(self)
        return self
    }
}
