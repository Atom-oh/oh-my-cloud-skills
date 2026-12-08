// Sign-in core: PKCE, authorize URL, callback parsing, ID-token claims and the base-URL setting.
// Run by scripts/auth-check.sh (no window, no network).
import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String) {
    print(ok ? "ok  " : "FAIL", what)
    if !ok { failures += 1 }
}
func throwsError(_ expected: AuthError, _ body: () throws -> Any) -> Bool {
    do { _ = try body(); return false } catch let error as AuthError { return error == expected } catch { return false }
}
func base64url(_ data: Data) -> String {
    data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
}

// PKCE (RFC 7636 appendix B vector)
check(PKCE.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk") == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM",
      "the S256 challenge matches the RFC 7636 vector")
let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
let v1 = PKCE.verifier(), v2 = PKCE.verifier()
check((43...128).contains(v1.count) && v1.unicodeScalars.allSatisfy { unreserved.contains($0) },
      "a verifier is 43-128 unreserved characters (\(v1.count))")
check(v1 != v2, "two verifiers differ")

// Authorize URL
let config = PlatformConfig(region: "ap-northeast-2", userPoolId: "ap-northeast-2_abc", clientId: "client123",
                            authDomain: "pfx.auth.ap-northeast-2.amazoncognito.com", apiVersion: 1)
let request = AuthRequest(state: "s1", verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
let authorize = try! request.authorizeURL(config)
let parts = URLComponents(url: authorize, resolvingAgainstBaseURL: false)
let items = Dictionary(uniqueKeysWithValues: (parts?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
check(parts?.scheme == "https" && parts?.host == config.authDomain && parts?.path == "/oauth2/authorize",
      "the authorize URL points at the Cognito hosted UI (\(authorize.host ?? "-")\(authorize.path))")
check(items == ["response_type": "code", "client_id": "client123", "redirect_uri": "remarp://auth/callback",
                "scope": "openid email profile", "state": "s1",
                "code_challenge": "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM", "code_challenge_method": "S256"]
      && parts?.queryItems?.count == 7, "the authorize query has exactly the seven parameters")
check(authorize.absoluteString.contains("redirect_uri=remarp%3A%2F%2Fauth%2Fcallback")
      && authorize.absoluteString.contains("scope=openid%20email%20profile"),
      "redirect_uri and scope are percent-encoded")
for bad in ["evil.com/x", "a@b.com", "host#x", "host?x", "", "https://host", "host:8080", "a..b", "-a.com", "a b.com", "é.com"] {
    let hostile = PlatformConfig(region: "r", userPoolId: "p", clientId: "c", authDomain: bad, apiVersion: 1)
    check(throwsError(.malformed) { try request.authorizeURL(hostile) } && throwsError(.malformed) { try hostile.endpoint("/oauth2/token") },
          "authDomain \"\(bad)\" is malformed")
}
check((try? config.endpoint("/oauth2/token"))?.absoluteString == "https://pfx.auth.ap-northeast-2.amazoncognito.com/oauth2/token",
      "endpoint builds a token URL on the validated host")
check(AuthRequest().state != AuthRequest().state && !AuthRequest().state.isEmpty, "a fresh request has a random state")

// Callback
func callback(_ query: String) -> URL { URL(string: "remarp://auth/callback" + query)! }
check((try? parseCallback(callback("?code=abc&state=s1"), expectedState: "s1")) == "abc", "a matching callback returns the code")
check(throwsError(.stateMismatch) { try parseCallback(callback("?code=abc&state=s2"), expectedState: "s1") },
      "a different state is rejected")
check(throwsError(.stateMismatch) { try parseCallback(callback("?code=abc"), expectedState: "s1") },
      "a missing state is rejected")
check(throwsError(.denied("access_denied")) { try parseCallback(callback("?error=access_denied&state=s1"), expectedState: "s1") },
      "error=access_denied is reported as denied")
check(throwsError(.denied("access_denied")) { try parseCallback(callback("?error=access_denied&code=abc&state=s1"), expectedState: "s1") },
      "an error wins over a code")
check(throwsError(.malformed) { try parseCallback(callback("?state=s1"), expectedState: "s1") }, "a missing code is malformed")
check(throwsError(.malformed) { try parseCallback(callback("?code=&state=s1"), expectedState: "s1") }, "an empty code is malformed")
check(throwsError(.malformed) { try parseCallback(URL(string: "remarp://auth/signout?code=abc&state=s1")!, expectedState: "s1") },
      "another remarp:// path is malformed")
check(throwsError(.malformed) { try parseCallback(URL(string: "https://example.com/callback?code=abc&state=s1")!, expectedState: "s1") },
      "another scheme is malformed")

// Tokens and claims
let tokenJSON = #"{"id_token":"i","access_token":"a","refresh_token":"r","expires_in":3600,"token_type":"Bearer"}"#
let tokens = try? JSONDecoder().decode(TokenSet.self, from: Data(tokenJSON.utf8))
check(tokens?.idToken == "i" && tokens?.accessToken == "a" && tokens?.refreshToken == "r" && tokens?.expiresIn == 3600,
      "a token response decodes from snake_case")
let refreshed = try? JSONDecoder().decode(TokenSet.self, from: Data(#"{"id_token":"i","access_token":"a","expires_in":60}"#.utf8))
check(refreshed != nil && refreshed?.refreshToken == nil, "a refresh response without a refresh token decodes")

func jwt(_ payload: [String: Any]) -> String {
    let header = base64url(Data(#"{"alg":"RS256","kid":"k"}"#.utf8))
    let body = base64url(try! JSONSerialization.data(withJSONObject: payload))
    return "\(header).\(body).c2ln"
}
let claims = try? decodeIdClaims(jwt(["sub": "u-1", "name": "Owner", "email": "owner@example.com",
                                      "cognito:groups": ["admins"], "exp": 1_900_000_000]))
check(claims?.sub == "u-1" && claims?.name == "Owner" && claims?.email == "owner@example.com", "claims carry sub, name and email")
check(claims?.groups == ["admins"] && claims?.exp == Date(timeIntervalSince1970: 1_900_000_000), "claims carry groups and exp")
let noGroups = try? decodeIdClaims(jwt(["sub": "u-2", "name": "N", "email": "owner@example.com", "exp": 1_900_000_000]))
check(noGroups?.groups == [], "no cognito:groups means no groups")
// Payload lengths of every padding residue (base64url drops the "=").
for pad in 0..<3 {
    let name = String(repeating: "x", count: 10 + pad)
    let token = jwt(["sub": "u", "name": name, "email": "owner@example.com", "exp": 1])
    check(!token.contains("=") && (try? decodeIdClaims(token))?.name == name, "an unpadded payload decodes (case \(pad))")
}
check(throwsError(.malformed) { try decodeIdClaims("only.two") }, "a token with two segments is malformed")
check(throwsError(.malformed) { try decodeIdClaims("a.!!!.c") }, "a payload that is not base64url is malformed")
check(throwsError(.malformed) { try decodeIdClaims("a.\(base64url(Data([0xff, 0xfe, 0xfd]))).c") }, "a non-UTF-8 payload is malformed")
check(throwsError(.malformed) { try decodeIdClaims("a.\(base64url(Data("[1]".utf8))).c") }, "a payload that is not an object is malformed")
check(throwsError(.malformed) { try decodeIdClaims(jwt(["name": "N", "exp": 1])) }, "a payload without sub is malformed")

// Base URL
let saved = UserDefaults.standard.object(forKey: "platformBaseURL")
UserDefaults.standard.removeObject(forKey: "platformBaseURL")
check(Settings.platformBaseURL.absoluteString == "https://presentation.atomai.click", "the default base URL is the platform")
let good = URL(string: "https://d111.cloudfront.net")!
check((try? Settings.setPlatformBaseURL(good)) != nil && Settings.platformBaseURL == good, "an https base URL is stored")
check(throwsError(.insecureBaseURL) { try Settings.setPlatformBaseURL(URL(string: "http://example.com")!) }
      && Settings.platformBaseURL == good, "http://example.com throws and keeps the old value")
check(throwsError(.insecureBaseURL) { try Settings.setPlatformBaseURL(URL(string: "ftp://example.com")!) }
      && throwsError(.insecureBaseURL) { try Settings.setPlatformBaseURL(URL(string: "http://localhost.evil.com")!) }
      && Settings.platformBaseURL == good, "other schemes and look-alike hosts throw")
check((try? Settings.setPlatformBaseURL(URL(string: "http://localhost:8080")!)) != nil
      && (try? Settings.setPlatformBaseURL(URL(string: "http://127.0.0.1:9000")!)) != nil
      && Settings.platformBaseURL.absoluteString == "http://127.0.0.1:9000", "http on localhost and 127.0.0.1 is allowed")
UserDefaults.standard.set("http://example.com", forKey: "platformBaseURL")
check(Settings.platformBaseURL.absoluteString == "https://presentation.atomai.click", "a stored non-https value is ignored on read")

if let saved { UserDefaults.standard.set(saved, forKey: "platformBaseURL") } else { UserDefaults.standard.removeObject(forKey: "platformBaseURL") }
print(failures == 0 ? "AuthCheck: all passed" : "AuthCheck: \(failures) failed")
exit(failures == 0 ? 0 : 1)
