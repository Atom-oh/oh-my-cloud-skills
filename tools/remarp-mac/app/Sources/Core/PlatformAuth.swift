import CryptoKit
import Foundation

enum AuthError: Error, Equatable {
    case denied(String)
    case stateMismatch
    case malformed
    case insecureBaseURL
}

extension AuthError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .denied: return "로그인이 거부되었습니다"
        case .stateMismatch, .malformed: return "로그인 응답이 올바르지 않습니다"
        case .insecureBaseURL: return "플랫폼 주소는 https여야 합니다"
        }
    }
}

/// The platform's `/config.json`; `authDomain` is the full Cognito hosted-UI host.
struct PlatformConfig: Decodable {
    let region: String
    let userPoolId: String
    let clientId: String
    let authDomain: String
    let apiVersion: Int
    var dashboardUrl: String?

    var customerSettings: URL? {
        guard let dashboardUrl, var parts = URLComponents(string: dashboardUrl),
              parts.scheme == "https", let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.path.isEmpty || parts.path == "/" else { return nil }
        parts.path = "/"
        parts.fragment = "customers"
        return parts.url
    }

    /// `authDomain` must be a bare DNS host; anything else could redirect sign-in to another host.
    var isValidAuthDomain: Bool {
        let labels = authDomain.split(separator: ".", omittingEmptySubsequences: false)
        guard !authDomain.isEmpty, authDomain.utf8.count <= 253 else { return false }
        return labels.allSatisfy { label in
            let bytes = Array(label.utf8)
            return (1...63).contains(bytes.count) && bytes.first != UInt8(ascii: "-") && bytes.last != UInt8(ascii: "-")
                && bytes.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x5A) || ($0 >= 0x61 && $0 <= 0x7A) || $0 == UInt8(ascii: "-") }
        }
    }

    /// `https://<authDomain><path>` for the hosted-UI endpoints; throws `.malformed` for a bad domain.
    func endpoint(_ path: String, percentEncodedQuery: String? = nil) throws -> URL {
        guard isValidAuthDomain else { throw AuthError.malformed }
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = authDomain
        parts.path = path
        parts.percentEncodedQuery = percentEncodedQuery
        guard let url = parts.url, url.host?.lowercased() == authDomain.lowercased() else { throw AuthError.malformed }
        return url
    }
}

enum PlatformAuthURLs {
    static let callback = "remarp://auth/callback"
    static let signOut = "remarp://auth/signout"
    static let scopes = "openid email profile"
}

enum PKCE {
    /// 32 random bytes as base64url: 43 characters, inside RFC 7636's 43-128.
    static func verifier() -> String { randomToken(bytes: 32) }

    static func challenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    static func randomToken(bytes count: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: count)
        guard SecRandomCopyBytes(kSecRandomDefault, count, &bytes) == errSecSuccess else {
            // Never fall back to a weak source for a security token.
            fatalError("SecRandomCopyBytes failed")
        }
        return base64URL(Data(bytes))
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

struct AuthRequest {
    let state: String
    let verifier: String

    init(state: String = PKCE.randomToken(bytes: 16), verifier: String = PKCE.verifier()) {
        self.state = state
        self.verifier = verifier
    }

    func authorizeURL(_ config: PlatformConfig) throws -> URL {
        let query: [(String, String)] = [
            ("response_type", "code"), ("prompt", "login"), ("client_id", config.clientId), ("redirect_uri", PlatformAuthURLs.callback),
            ("scope", PlatformAuthURLs.scopes), ("state", state),
            ("code_challenge", PKCE.challenge(for: verifier)), ("code_challenge_method", "S256"),
        ]
        // Unreserved only, so ":" and "/" in the redirect URI are encoded too.
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let text = query.map { name, value in
            "\(name)=\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")"
        }.joined(separator: "&")
        return try config.endpoint("/oauth2/authorize", percentEncodedQuery: text)
    }
}

/// Returns the authorization code; an `error` parameter or a wrong `state` is rejected before any exchange.
func parseCallback(_ url: URL, expectedState: String) throws -> String {
    guard url.scheme == "remarp", url.host == "auth", url.path == "/callback",
          let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { throw AuthError.malformed }
    func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
    if let error = value("error") { throw AuthError.denied(error) }
    guard value("state") == expectedState else { throw AuthError.stateMismatch }
    guard let code = value("code"), !code.isEmpty else { throw AuthError.malformed }
    return code
}

struct TokenSet: Decodable {
    let idToken: String
    let accessToken: String
    let refreshToken: String?
    let expiresIn: Int

    private enum CodingKeys: String, CodingKey {
        case idToken = "id_token", accessToken = "access_token", refreshToken = "refresh_token", expiresIn = "expires_in"
    }
}

struct IdClaims {
    let sub: String
    let name: String
    let email: String
    let groups: [String]
    let exp: Date
}

/// Reads the payload only; the API verifies the signature.
func decodeIdClaims(_ jwt: String) throws -> IdClaims {
    let segments = jwt.split(separator: ".", omittingEmptySubsequences: false)
    guard segments.count == 3 else { throw AuthError.malformed }
    var base64 = segments[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
    guard let data = Data(base64Encoded: base64),
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let sub = object["sub"] as? String, !sub.isEmpty else { throw AuthError.malformed }
    let email = object["email"] as? String ?? ""
    let exp = (object["exp"] as? NSNumber)?.doubleValue ?? 0
    return IdClaims(sub: sub, name: object["name"] as? String ?? email, email: email,
                    groups: object["cognito:groups"] as? [String] ?? [], exp: Date(timeIntervalSince1970: exp))
}
