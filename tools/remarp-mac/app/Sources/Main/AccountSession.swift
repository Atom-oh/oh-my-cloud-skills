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

    /// `unsaved`: signed in for this run only; the Keychain did not store the session.
    enum SignInResult { case done, unsaved }
    /// `notRevoked`: signed out on this Mac, but the platform was not told to end the session.
    enum SignOutResult { case revoked, notRevoked, nothingToRevoke }

    private(set) var state: State = .signedOut {
        didSet { onChange?(state) }
    }
    var onChange: ((State) -> Void)?

    let baseURL: URL
    private let transport: HTTPTransport
    private let web: WebAuthenticator
    private let keychain: KeychainStoring
    private let defaults: UserDefaults
    private var config: PlatformConfig?
    var customerSettings: URL? { config?.customerSettings }
    private var currentIdToken: String?
    private var currentClaims: IdClaims?
    private var refreshTask: Task<String, Error>?
    /// The refresh token in use: read from the Keychain once, or received at sign-in or rotation. It is
    /// kept even when it could not be stored, so a refused Keychain write never loses the session.
    private var refreshToken: String?
    private enum Item { case unknown, absent, present, unreadable }
    /// What the Keychain holds for this host as far as this session knows, so it is read once, not per use.
    private var item: Item = .unknown
    // Bumped by signOut so a refresh already in flight cannot sign the user back in.
    private(set) var generation = 0

    private var host: String { baseURL.host ?? "" }

    init(baseURL: URL, transport: HTTPTransport, web: WebAuthenticator, keychain: KeychainStoring,
         defaults: UserDefaults = .standard) {
        self.baseURL = baseURL
        self.transport = transport
        self.web = web
        self.keychain = keychain
        self.defaults = defaults
    }

    /// Never alerts and never shows a Keychain dialog: a rejected token signs out, an unreachable network
    /// leaves the stored token for the next attempt, and an item this build may not read silently (or a
    /// locked keychain) stays untouched and signed out until the user signs in.
    func restore() async {
        guard storedToken(interactive: false) != nil else { return }
        _ = try? await refresh()
    }

    /// True while a session is held or a restorable Keychain item is known to exist, so sign-out can clear it.
    /// Answered from memory: menu validation must never touch the Keychain.
    var hasStoredSession: Bool { refreshToken != nil || (hold == nil && (item == .present || item == .unreadable)) }

    /// A refused dialog keeps the item as it is: the new session then stays in memory (`unsaved`), and the
    /// next explicit sign-in asks again.
    @discardableResult
    func signIn() async throws -> SignInResult {
        if case .signingIn = state { return .done }
        var asked = false
        // With a refresh already in flight the sheet path below supersedes it, as before.
        if refreshTask == nil {
            // The user asked to sign in: the one place a Keychain dialog may appear, for an item this
            // build could not read silently. A refused or locked item is left as it is.
            asked = refreshToken == nil && hold != .stale && item != .absent
            if storedToken(interactive: true) != nil {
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
            guard let received = tokens.refreshToken else { throw AuthError.malformed }
            let claims = try decodeIdClaims(tokens.idToken)
            refreshToken = received
            currentIdToken = tokens.idToken
            currentClaims = claims
            state = .signedIn(claims)
            // One sign-in asks at most once: after an interactive read, the new token is stored silently.
            return persist(received, interactive: !asked) ? .done : .unsaved
        } catch {
            if mine == generation { state = previous }
            throw error
        }
    }

    /// Always signs out on this Mac. A token that is not in memory is read once, possibly with a dialog, only
    /// to revoke it; after a refused dialog nothing is asked again and the item is left as it is. Removing the
    /// item never asks; one that stays is never restored.
    @discardableResult
    func signOut() async -> SignOutResult {
        generation += 1
        refreshTask = nil
        let refreshToken = self.refreshToken ?? (hold == nil ? storedToken(interactive: true) : nil)
        // Unread after a refusal: a session may still be live on the platform.
        var result: SignOutResult = refreshToken == nil && hold != .refused && item != .unreadable ? .nothingToRevoke : .notRevoked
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
        if let url = try? config.endpoint("/logout", percentEncodedQuery: query) {
            _ = try? await web.authenticate(url: url, callbackScheme: "remarp")
        }
        return result
    }

    /// The current ID token, refreshed first when under five minutes remain.
    func idToken() async throws -> String {
        if let token = currentIdToken, let claims = currentClaims, claims.exp.timeIntervalSinceNow > 300 { return token }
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

    /// Why the Keychain item must not be restored, kept across launches so a relaunch never returns to it.
    /// `stale`: it no longer holds the current session (sign-out or a rejected token could not remove it,
    /// or a newer token could not be stored); a later save may replace it. `refused`: the user refused
    /// access; it is never read silently, written or removed, and only an explicit sign-in asks again.
    private enum Hold: String { case stale, refused }
    private var hold: Hold? {
        get { defaults.string(forKey: "platformStoredSession." + host).flatMap { Hold(rawValue: $0) } }
        set {
            if let newValue { defaults.set(newValue.rawValue, forKey: "platformStoredSession." + host) }
            else { defaults.removeObject(forKey: "platformStoredSession." + host) }
        }
    }

    /// The refresh token from memory, else from one Keychain read. Silent reads that failed are not repeated.
    private func storedToken(interactive: Bool) -> String? {
        if let refreshToken { return refreshToken }
        if hold == .stale || item == .absent { return nil }
        if !interactive && (hold == .refused || item == .unreadable) { return nil }
        switch keychain.load(host: host, interactive: interactive) {
        case .found(let token):
            refreshToken = token
            item = .present
            hold = nil
            return token
        case .missing:
            item = .absent
            hold = nil
        case .unavailable:
            item = .unreadable
            // Denied or cancelled: the user's answer for this item until they sign in again.
            if interactive { hold = .refused }
        }
        return nil
    }

    /// True when stored. A token that is not stays in memory for this session; an item the user refused is
    /// never written, and any other old item is marked stale.
    private func persist(_ token: String, interactive: Bool) -> Bool {
        guard hold != .refused else { return false }
        do {
            try keychain.save(token, host: host, interactive: interactive)
            item = .present
            hold = nil
            return true
        } catch {
            if item != .absent { hold = .stale }
            return false
        }
    }

    /// Forgets the refresh token and removes its item without asking; one that cannot be removed silently
    /// is marked stale instead. An item the user refused is left as it is.
    private func discardStored() {
        refreshToken = nil
        if hold == .refused { return }
        guard item != .absent || hold == .stale else { return }
        if keychain.delete(host: host, interactive: false) {
            item = .absent
            hold = nil
        } else {
            hold = .stale
        }
    }

    /// Concurrent callers share one refresh.
    func refresh() async throws -> String {
        if let running = refreshTask { return try await running.value }
        let task = Task { try await self.performRefresh() }
        refreshTask = task
        defer { refreshTask = nil }
        return try await task.value
    }

    private func performRefresh() async throws -> String {
        let started = generation
        // A refresh must not fight a sign-in in progress.
        if case .signingIn = state { throw AccountError.notSignedIn }
        guard let stored = storedToken(interactive: false) else {
            forgetTokens()
            state = .signedOut
            throw AccountError.notSignedIn
        }
        let config = try await loadConfig()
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
        let claims = try decodeIdClaims(tokens.idToken)
        if let rotated = tokens.refreshToken, rotated != stored {
            refreshToken = rotated
            _ = persist(rotated, interactive: false)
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
