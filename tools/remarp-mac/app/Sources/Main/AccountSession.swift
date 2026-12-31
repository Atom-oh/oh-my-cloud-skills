import AppKit
import AuthenticationServices
import Foundation

protocol HTTPTransport {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

extension URLSession: HTTPTransport {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (body, response) = try await self.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (body, http)
    }
}

@MainActor
protocol WebAuthenticator {
    func authenticate(url: URL, callbackScheme: String) async throws -> URL
}

@MainActor
final class SystemWebAuthenticator: NSObject, WebAuthenticator, ASWebAuthenticationPresentationContextProviding {
    // The session is released as soon as it finishes unless something holds it.
    private var active: ASWebAuthenticationSession?

    func authenticate(url: URL, callbackScheme: String) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(url: url, callbackURLScheme: callbackScheme) { callback, error in
                if let callback {
                    continuation.resume(returning: callback)
                } else {
                    continuation.resume(throwing: error ?? URLError(.cancelled))
                }
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            active = session
            if !session.start() {
                active = nil
                continuation.resume(throwing: URLError(.cannotLoadFromNetwork))
            }
        }
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first ?? ASPresentationAnchor()
    }
}

enum AccountError: Error, Equatable {
    case notSignedIn
    case server(Int)
}

extension AccountError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .notSignedIn: return "로그인되어 있지 않습니다"
        case .server: return "플랫폼 서버가 요청을 처리하지 못했습니다"
        }
    }
}

@MainActor
final class AccountSession {
    enum State {
        case signedOut
        case signingIn
        case signedIn(IdClaims)
    }

    /// `unsaved`: signed in for this run only; the session store did not store the session.
    enum SignInResult { case done, unsaved }

    // The menu, library and publishing share one AccountSession for the app's lifetime.
    private var showedMemoryOnlyNotice = false
    func shouldNotifyMemoryOnly(_ result: SignInResult) -> Bool {
        guard result == .unsaved, !showedMemoryOnlyNotice else { return false }
        showedMemoryOnlyNotice = true
        return true
    }
    /// `notRevoked`: signed out on this Mac, but the platform was not told to end the session.
    enum SignOutResult { case revoked, notRevoked, nothingToRevoke }

    private(set) var state: State = .signedOut {
        didSet { onChange?(state) }
    }
    var onChange: ((State) -> Void)?

    let baseURL: URL
    private let transport: HTTPTransport
    private let web: WebAuthenticator
    private let store: SessionStoring
    private let defaults: UserDefaults
    private var config: PlatformConfig?
    var customerSettings: URL? { config?.customerSettings }
    private var currentIdToken: String?
    private var currentClaims: IdClaims?
    private var refreshTask: Task<String, Error>?
    private var refreshToken: String?
    private enum Item { case unknown, absent, present, unreadable }
    private var item: Item = .unknown
    // Bumped by signOut so a refresh already in flight cannot sign the user back in.
    private(set) var generation = 0

    private var host: String { baseURL.absoluteString }
    private var deadline: Date?
    private let now: () -> Date
    private var expired: Bool {
        guard let deadline else { return false }
        return deadline <= now()
    }

    init(baseURL: URL, transport: HTTPTransport, web: WebAuthenticator, store: SessionStoring,
         defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init) {
        self.baseURL = baseURL
        self.transport = transport
        self.web = web
        self.store = store
        self.defaults = defaults
        self.now = now
    }

    func restore() async {
        guard case .signedOut = state, storedToken() != nil else { return }
        _ = try? await refresh()
    }

    /// True while a session is held or a restorable session store item is known to exist, so sign-out can clear it.
    /// Answered from memory: menu validation must never touch the session store.
    var hasStoredSession: Bool { refreshToken != nil || (!stale && (item == .present || item == .unreadable)) }

    @discardableResult
    func signIn(interactive: Bool = false) async throws -> SignInResult {
        if case .signingIn = state { return .done }
        // With a refresh already in flight the sheet path below supersedes it, as before.
        if !interactive && refreshTask == nil {
            if storedToken() != nil {
                let started = generation
                do {
                    _ = try await refresh()
                    return .done
                } catch AccountError.notSignedIn {
                    // Rejected (item deleted) or signed out meanwhile; only the former falls through to the sheet.
                    guard started == generation, case .signedOut = state else { return .done }
                }
            }
        }
        let previous = state
        generation += 1
        refreshTask = nil
        let mine = generation
        state = .signingIn
        do {
            let config = try await loadConfig()
            guard mine == generation else { return .done }
            let request = AuthRequest()
            let callback: URL
            do {
                callback = try await web.authenticate(url: try request.authorizeURL(config), callbackScheme: "remarp")
            } catch {
                if Self.isCanceledLogin(error) {
                    if mine == generation { state = previous }
                    return .done
                }
                throw error
            }
            guard mine == generation else { return .done }
            let code = try parseCallback(callback, expectedState: request.state)
            let tokens = try await tokenRequest(config, [
                ("grant_type", "authorization_code"), ("client_id", config.clientId), ("code", code),
                ("redirect_uri", PlatformAuthURLs.callback), ("code_verifier", request.verifier),
            ])
            guard mine == generation else { return .done }
            guard let received = tokens.refreshToken, !received.isEmpty else { throw AuthError.malformed }
            let claims = try decodeIdClaims(tokens.idToken)
            refreshToken = received
            currentIdToken = tokens.idToken
            currentClaims = claims
            deadline = now().addingTimeInterval(30 * 86400)
            let saved = persist(received)
            state = .signedIn(claims)
            return saved ? .done : .unsaved
        } catch {
            if mine == generation { state = previous }
            throw error
        }
    }

    /// 로그인…: a session that the launch could not restore (no network, a server error) comes back
    /// without a password. Anything else opens the sign-in page, also while the platform still fails.
    @discardableResult
    func resumeOrSignIn() async throws -> SignInResult {
        let started = generation
        await restore()
        guard started == generation else { return .done }
        if case .signedIn = state { return .done }
        return try await signIn(interactive: true)
    }

    @discardableResult
    func signOut() async -> SignOutResult {
        generation += 1
        refreshTask = nil
        let mine = generation
        let refreshToken = storedToken()
        var result: SignOutResult = refreshToken == nil && item != .unreadable ? .nothingToRevoke : .notRevoked
        discardStored()
        forgetTokens()
        state = .signedOut
        guard let config = try? await loadConfig() else { return result }
        if let refreshToken, let url = try? config.endpoint("/oauth2/revoke") {
            let reply = try? await transport.send(formRequest(url, [("token", refreshToken), ("client_id", config.clientId)]))
            if reply?.1.statusCode == 200 { result = .revoked }
        }
        // Ends the hosted-UI cookie session so the next sign-in asks for credentials again.
        let query = "client_id=\(Self.formEncode(config.clientId))&logout_uri=\(Self.formEncode(PlatformAuthURLs.signOut))"
        if mine == generation, let url = try? config.endpoint("/logout", percentEncodedQuery: query) {
            _ = try? await web.authenticate(url: url, callbackScheme: "remarp")
        }
        return result
    }

    /// The current ID token, refreshed first when under five minutes remain.
    func idToken() async throws -> String {
        if !expired, let token = currentIdToken, let claims = currentClaims, claims.exp.timeIntervalSinceNow > 300 { return token }
        return try await refresh()
    }

    func me() async throws -> [String: Any] {
        var token = try await idToken()
        for attempt in 0..<2 {
            var request = URLRequest(url: baseURL.appendingPathComponent("api/v1/me"))
            request.timeoutInterval = 15
            request.setValue(sha256Hex(Data()), forHTTPHeaderField: "x-amz-content-sha256")
            request.setValue(token, forHTTPHeaderField: "X-Remarp-Token")
            let (data, response) = try await transport.send(request)
            if response.statusCode == 401 && attempt == 0 {
                token = try await refresh()
                continue
            }
            guard response.statusCode == 200 else { throw AccountError.server(response.statusCode) }
            guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw AuthError.malformed }
            return object
        }
        throw AccountError.server(401)
    }

    private static func isCanceledLogin(_ error: Error) -> Bool {
        let ns = error as NSError
        return ns.domain == ASWebAuthenticationSessionErrorDomain
            && ns.code == ASWebAuthenticationSessionError.Code.canceledLogin.rawValue
    }

    private func forgetTokens() {
        currentIdToken = nil
        currentClaims = nil
    }

    // If replacing or removing a file failed, never restore the previous account.
    private var stale: Bool {
        get { defaults.bool(forKey: "platformSessionStale." + host) }
        set { defaults.set(newValue, forKey: "platformSessionStale." + host) }
    }

    func expireIfNeeded() {
        guard expired else { return }
        discardStored()
        forgetTokens()
        state = .signedOut
    }

    private func storedToken() -> String? {
        expireIfNeeded()
        if let refreshToken { return refreshToken }
        guard !stale, item == .unknown else { return nil }
        switch store.load(host: host) {
        case .found(let saved):
            deadline = saved.deadline
            guard !expired else {
                discardStored()
                return nil
            }
            refreshToken = saved.token
            item = .present
        case .missing:
            item = .absent
        case .unavailable:
            item = .unreadable
        }
        return refreshToken
    }

    private func persist(_ token: String) -> Bool {
        do {
            guard let deadline else { return false }
            try store.save(SavedSession(token: token, deadline: deadline), host: host)
            item = .present
            stale = false
            return true
        } catch {
            stale = true
            return false
        }
    }

    private func discardStored() {
        refreshToken = nil
        deadline = nil
        stale = !store.delete(host: host)
        item = .absent
    }

    /// Concurrent callers share one refresh.
    func refresh() async throws -> String {
        if let running = refreshTask { return try await running.value }
        let started = generation
        let task = Task { try await self.performRefresh(started: started) }
        refreshTask = task
        defer { if generation == started { refreshTask = nil } }
        return try await task.value
    }

    private func performRefresh(started: Int) async throws -> String {
        guard started == generation else { throw AccountError.notSignedIn }
        // A refresh must not fight a sign-in in progress.
        if case .signingIn = state { throw AccountError.notSignedIn }
        guard let stored = storedToken() else {
            forgetTokens()
            state = .signedOut
            throw AccountError.notSignedIn
        }
        let config = try await loadConfig()
        guard started == generation else { throw AccountError.notSignedIn }
        expireIfNeeded()
        guard deadline != nil else { throw AccountError.notSignedIn }
        let tokens: TokenSet
        do {
            tokens = try await tokenRequest(config, [
                ("grant_type", "refresh_token"), ("client_id", config.clientId), ("refresh_token", stored),
            ])
        } catch RefreshRejected.invalidGrant {
            if started == generation {
                discardStored()
                forgetTokens()
                state = .signedOut
            }
            throw AccountError.notSignedIn
        }
        guard started == generation else { throw AccountError.notSignedIn }
        expireIfNeeded()
        guard deadline != nil else { throw AccountError.notSignedIn }
        let claims = try decodeIdClaims(tokens.idToken)
        if let currentClaims, currentClaims.sub != claims.sub {
            discardStored()
            forgetTokens()
            state = .signedOut
            throw AccountError.notSignedIn
        }
        if let rotated = tokens.refreshToken, rotated != stored {
            guard !rotated.isEmpty else { throw AuthError.malformed }
            refreshToken = rotated
            _ = persist(rotated)
        }
        currentIdToken = tokens.idToken
        currentClaims = claims
        state = .signedIn(claims)
        return tokens.idToken
    }

    private enum RefreshRejected: Error {
        case invalidGrant
    }

    private func tokenRequest(_ config: PlatformConfig, _ fields: [(String, String)]) async throws -> TokenSet {
        let (data, response) = try await transport.send(formRequest(try config.endpoint("/oauth2/token"), fields))
        guard response.statusCode == 200 else {
            if response.statusCode == 400, Self.errorCode(data) == "invalid_grant" { throw RefreshRejected.invalidGrant }
            throw AccountError.server(response.statusCode)
        }
        guard let tokens = try? JSONDecoder().decode(TokenSet.self, from: data) else { throw AuthError.malformed }
        return tokens
    }

    private static func errorCode(_ data: Data) -> String? {
        (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
    }

    private func loadConfig() async throws -> PlatformConfig {
        if let config { return config }
        var request = URLRequest(url: baseURL.appendingPathComponent("config.json"))
        request.timeoutInterval = 15
        let (data, response) = try await transport.send(request)
        guard response.statusCode == 200 else { throw AccountError.server(response.statusCode) }
        guard let loaded = try? JSONDecoder().decode(PlatformConfig.self, from: data), loaded.apiVersion == 1 else { throw AuthError.malformed }
        config = loaded
        return loaded
    }

    private static func formEncode(_ value: String) -> String {
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
    }

    private func formRequest(_ url: URL, _ fields: [(String, String)]) -> URLRequest {
        let body = fields.map { name, value in "\(name)=\(Self.formEncode(value))" }.joined(separator: "&")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(body.utf8)
        return request
    }
}
