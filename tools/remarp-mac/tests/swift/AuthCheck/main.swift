// Sign-in core (PKCE, authorize URL, callback, claims, base URL) and the account session (fakes only).
// Run by scripts/auth-check.sh with native UI fixtures, fake transport and fake session store.
import AppKit
import SwiftUI
import AuthenticationServices
import CryptoKit
import PDFKit
import Security
import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String) {
    print(ok ? "ok  " : "FAIL", what)
    if !ok { failures += 1 }
}
do { try checkAgentCLI() } catch { check(false, "CLI discovery failed: \(error)") }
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
check(items == ["response_type": "code", "prompt": "login", "client_id": "client123", "redirect_uri": "remarp://auth/callback",
                "scope": "openid email profile", "state": "s1",
                "code_challenge": "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM", "code_challenge_method": "S256"]
      && parts?.queryItems?.count == 8, "the hosted UI explicitly requests login")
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

// Account session, driven through fake transport / web authenticator / session store
final class FakeStore: SessionStoring {
    var items: [String: String] = [:]
    var guarded = false
    var deadline = Date.distantFuture
    var calls: [String] = []
    func load(host: String) -> SessionRead {
        calls.append("load")
        if guarded { return .unavailable }
        return items[host].map { SessionRead.found(SavedSession(token: $0, deadline: deadline)) } ?? .missing
    }
    func save(_ session: SavedSession, host: String) throws {
        calls.append("save")
        if guarded { throw Unreachable() }
        items[host] = session.token
        deadline = session.deadline
    }
    func delete(host: String) -> Bool {
        calls.append("delete")
        if guarded { return false }
        items[host] = nil
        return true
    }
}

struct Unreachable: Error {}

final class FakeTransport: HTTPTransport {
    var requests: [URLRequest] = []
    var handler: (URLRequest) throws -> (Int, Data) = { _ in throw Unreachable() }
    var holdWhen: ((URLRequest) -> Bool)?
    var pending: CheckedContinuation<Void, Never>?
    /// Nanoseconds to wait before answering, so concurrent requests overlap.
    var delay: ((URLRequest) -> UInt64)?
    private(set) var maxInFlight = 0
    private var inFlight = 0
    // Customer catalog requests overlap: their task-group children run on the main actor but
    // interleave at each await, so in-flight counts change between suspensions.
    private let lock = NSLock()
    private func locked<T>(_ work: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try work()
    }
    func resetFlight() { locked { maxInFlight = 0 } }
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        locked {
            requests.append(request)
            inFlight += 1
            maxInFlight = max(maxInFlight, inFlight)
        }
        defer { locked { inFlight -= 1 } }
        if holdWhen?(request) == true { await withCheckedContinuation { pending = $0 } }
        if let wait = locked({ delay?(request) }), wait > 0 { try await Task.sleep(nanoseconds: wait) }
        let (status, body) = try locked { try handler(request) }
        return (body, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
    func requests(to path: String) -> [URLRequest] { requests.filter { $0.url?.path == path } }
}

@MainActor
final class FakeWeb: WebAuthenticator {
    var calls: [(url: URL, scheme: String)] = []
    var respond: (URL) throws -> URL = { _ in throw Unreachable() }
    var holdNext = false
    var pending: CheckedContinuation<Void, Never>?
    func authenticate(url: URL, callbackScheme: String) async throws -> URL {
        calls.append((url, callbackScheme))
        if holdNext {
            holdNext = false
            await withCheckedContinuation { pending = $0 }
        }
        return try respond(url)
    }
}

func formFields(_ request: URLRequest) -> [String: String] {
    let text = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
    var fields: [String: String] = [:]
    for pair in text.split(separator: "&") {
        let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
        if kv.count == 2 { fields[String(kv[0])] = String(kv[1]).removingPercentEncoding ?? "" }
    }
    return fields
}

let platformConfigJSON = Data(#"{"region":"ap-northeast-2","userPoolId":"p","clientId":"client123","authDomain":"pfx.auth.ap-northeast-2.amazoncognito.com","apiVersion":1}"#.utf8)
let sessionBase = URL(string: "https://platform.example.com")!
let sessionHost = sessionBase.absoluteString

func tokenResponse(name: String = "Owner", exp: TimeInterval, refresh: String? = nil, groups: [String] = []) -> Data {
    var object: [String: Any] = ["id_token": jwt(["sub": "u-1", "name": name, "email": "owner@example.com", "exp": exp, "cognito:groups": groups]),
                                 "access_token": "access", "expires_in": 3600, "token_type": "Bearer"]
    if let refresh { object["refresh_token"] = refresh }
    return try! JSONSerialization.data(withJSONObject: object)
}
/// A preferences domain of its own, so a stale-item mark never leaks between checks; removed at exit.
var defaultSuites: [String] = []
func freshDefaults() -> UserDefaults {
    let name = "auth-check." + UUID().uuidString
    defaultSuites.append(name)
    return UserDefaults(suiteName: name)!
}

@MainActor
func makeSession(_ transport: FakeTransport, _ web: FakeWeb, _ store: FakeStore,
                 defaults: UserDefaults = freshDefaults()) -> AccountSession {
    AccountSession(baseURL: sessionBase, transport: transport, web: web, store: store, defaults: defaults)
}

/// Serves /config.json and delegates the rest.
func platform(_ rest: @escaping (URLRequest) throws -> (Int, Data)) -> (URLRequest) throws -> (Int, Data) {
    { request in request.url?.path == "/config.json" ? (200, platformConfigJSON) : try rest(request) }
}

@MainActor
func approve(_ web: FakeWeb, code: String = "CODE") {
    web.respond = { url in
        let state = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "state" }?.value ?? ""
        return URL(string: "remarp://auth/callback?code=\(code)&state=\(state)")!
    }
}

@MainActor
func waitUntil(_ condition: () -> Bool) async {
    for _ in 0..<500 where !condition() { try? await Task.sleep(nanoseconds: 10_000_000) }
}

@MainActor
func checkConfirmation(_ draft: Deck, targets: [PublishTarget]) throws {
    func buttonRect(_ button: NSButton) -> NSRect {
        // Button frames include exterior bezel/shadow insets. Compare the actual
        // alignment rectangles in the window's common coordinate space.
        let rect = button.alignmentRect(forFrame: button.frame)
        return button.superview?.convert(rect, to: nil) ?? .zero
    }
    func actionAboveCancel(_ cancel: NSRect, _ action: NSRect) -> Bool {
        !cancel.isEmpty && !action.isEmpty && action.minY >= cancel.maxY &&
            action.minX < cancel.maxX && cancel.minX < action.maxX
    }
    func checkAddress(_ actions: PublishActions, _ expected: String) {
        let field = actions.address
        guard let cell = field.cell as? NSTextFieldCell, let font = field.font else {
            check(false, "confirmation exposes address cell and font")
            return
        }
        let drawing = cell.drawingRect(forBounds: field.bounds)
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byCharWrapping
        let required = (expected as NSString).boundingRect(
            with: NSSize(width: drawing.width, height: 10_000),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font, .paragraphStyle: style]
        )
        check(field.stringValue == expected && drawing.height >= ceil(required.height)
              && actions.bounds.contains(field.frame) && !field.frame.intersects(actions.publish.frame),
              "full \(expected.count)-character address fits after wrapping (\(drawing.height) pt for \(ceil(required.height)) pt)")
        check(cell.accessibilityLabel() == "최종 게시 주소" && cell.accessibilityValue() as? String == expected,
              "AX address cell has label and complete \(expected.count)-character value")
    }
    let base = URL(string: "https://remarp.example.net")!
    for original in targets {
        for kind in ["remarp-html", "page", "html", "markdown"] {
            var sample = draft
            sample.kind = kind
            sample.editable = kind != "remarp-html"
            for mode in ["new", "update", "retry", "explicit"] {
                let target: PublishTarget
                if mode == "retry" || mode == "explicit" {
                    let segment = String(repeating: mode == "retry" ? "n" : "w", count: 63)
                    target = try PublishTarget(slug: segment, customer: original.customer.map { _ in segment })
                } else {
                    target = original
                }
                let address = target.address(base)
                let deck = PublishDirectory.Deck(slug: target.slug, customer: target.customer, title: "Existing",
                                                 headRev: 2, editable: true, takenDown: false)
                let choice = PublishChoice(target: target, existing: mode == "new" ? nil : deck)
                let alert = PublishConfirmation.confirmation(choice, address: address, draft: sample,
                                                             count: 2, retry: mode == "retry")
                guard let actions = alert.accessoryView as? PublishActions else {
                    check(false, "confirmation contains explicit publish control")
                    continue
                }
                let cancel = alert.buttons[0], publish = actions.publish
                let exposesNotes = kind != "markdown"
                check((alert.alertStyle == .critical) == exposesNotes &&
                      alert.messageText.contains("발표자 노트") == exposesNotes &&
                      alert.informativeText.hasPrefix("⚠️") == exposesNotes &&
                      alert.informativeText.contains("원본 HTML 스크립트") == exposesNotes &&
                      publish.title.contains("노트 노출") == exposesNotes,
                      "warning follows source type \(kind) even for editable HTML")
                let cancelRect = buttonRect(cancel)
                let publishRect = buttonRect(publish)
                check(actionAboveCancel(cancelRect, publishRect),
                      "button order and alignment after layout: \(cancelRect), \(publishRect)")
                check(alert.window.initialFirstResponder === cancel && publish.keyEquivalent.isEmpty,
                      "cancel has initial focus after layout")
                checkAddress(actions, address.absoluteString)
                // Send real key events through the app's modal loop. Bound the test if
                // a regression prevents Escape from dismissing an alert on the CI runner.
                let exercise = Timer(timeInterval: 0.1, repeats: false) { _ in
                    MainActor.assumeIsolated {
                        checkAddress(actions, address.absoluteString)
                        check(alert.window.initialFirstResponder === cancel && alert.window.firstResponder !== publish,
                              "modal entry cannot focus publish")
                        let first = buttonRect(cancel), second = buttonRect(publish)
                        check(actionAboveCancel(first, second),
                              "modal button order and alignment: \(first), \(second)")
                        if mode == "explicit" {
                            publish.performClick(nil)
                            return
                        }
                        for (code, text) in [(49, " "), (36, "\r"), (53, "\u{1b}")] {
                            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                         timestamp: ProcessInfo.processInfo.systemUptime,
                                                         windowNumber: alert.window.windowNumber, context: nil,
                                                         characters: text, charactersIgnoringModifiers: text,
                                                         isARepeat: false, keyCode: UInt16(code))!
                            NSApp.postEvent(event, atStart: false)
                        }
                    }
                }
                let timeout = Timer(timeInterval: 2, repeats: false) { _ in
                    MainActor.assumeIsolated { NSApp.abortModal() }
                }
                RunLoop.main.add(exercise, forMode: .modalPanel)
                RunLoop.main.add(timeout, forMode: .modalPanel)
                let response = PublishConfirmation.present(alert)
                timeout.invalidate()
                exercise.invalidate()
                if mode == "explicit" {
                    check(response == .alertSecondButtonReturn, "explicit button click confirms the simulated operation")
                } else {
                    check(response == .alertFirstButtonReturn, "Space and Return cannot publish, Escape cancels")
                }
            }
        }
    }
}

@MainActor
func checkPublishing() async throws {
    let network = FakeTransport(), web = FakeWeb()
    let session = makeSession(network, web, FakeStore())
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let root = folder.appendingPathComponent("public")
    try FileManager.default.createDirectory(at: root.appendingPathComponent("assets"), withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let state = folder.appendingPathComponent("state.json")
    let logo = Data("<svg>Example</svg>".utf8)
    try logo.write(to: root.appendingPathComponent("assets/logo.svg"))
    try Data("Example".utf8).write(to: root.appendingPathComponent("index.html"))
    try Data("Private".utf8).write(to: folder.appendingPathComponent("data.json"))
    let files = try AudienceFile.snapshot(root)
    try Data("Finder".utf8).write(to: root.appendingPathComponent("assets/.DS_Store"))
    check(try AudienceFile.snapshot(root).map(\.path) == files.map(\.path), "Finder metadata excluded from manifest")
    let hidden = root.appendingPathComponent("assets/.private")
    try Data().write(to: hidden)
    do {
        _ = try AudienceFile.snapshot(root)
        check(false, "hidden file refused")
    } catch let error as CoreError {
        check(error.localizedDescription.contains("숨김") && error.localizedDescription.contains("assets/.private"),
              "hidden file refusal explains the cause and location")
    }
    try FileManager.default.removeItem(at: hidden)
    check(files.map(\.path) == ["assets/logo.svg", "index.html"], "only audience files are uploaded")
    let customer = try PublishTarget(slug: "demo", customer: "example")
    let everyone = try PublishTarget(slug: "demo", customer: nil)
    let sampleDraft = try Deck(["id": "local", "generation": "one", "entry": root.appendingPathComponent("index.html").path,
                                "title": "Demo", "editable": false] as [String: Any])
    let confirmation = PublishConfirmation.confirmation(PublishChoice(target: everyone, existing: nil),
                                                       address: everyone.address(sessionBase), draft: sampleDraft,
                                                       count: files.count, retry: false)
    let action = (confirmation.accessoryView as? PublishActions)?.publish
    check(confirmation.messageText.contains("전체 공개") && action?.title.contains("전체 공개") == true
          && action?.title.contains("노트 노출") == true && confirmation.alertStyle == .critical
          && confirmation.informativeText.hasPrefix("⚠️") && confirmation.informativeText.contains("발표자 노트"),
          "audience in title and action, embedded notes warning first")
    try checkConfirmation(sampleDraft, targets: [everyone, customer])
    for target in [everyone, customer] {
        let message = PublishConfirmation.uncertainMessage(target, baseURL: sessionBase)
        check(message.contains(target.scope) && message.contains(target.address(sessionBase).absoluteString),
              "uncertain outcome identifies the exact audience and URL")
    }
    check(confirmation.buttons.first?.keyEquivalent == "\u{1b}" && action?.keyEquivalent == ""
          && confirmation.window.defaultButtonCell !== action?.cell,
          "Escape cancels and Return never defaults to publish")
    check(customer.address(sessionBase).absoluteString == "https://platform.example.com/example/demo/", "customer URL")
    check(everyone.address(sessionBase).absoluteString == "https://platform.example.com/demo/", "public URL")
    check((try? PublishTarget(slug: "../demo", customer: nil)) == nil, "unsafe target refused")
    for reserved in ["login", "api", "admin", "assets", "common", "architecture-diagrams"] {
        check((try? PublishTarget(slug: reserved, customer: nil)) == nil, "reserved target refused")
    }
    check((try? Publisher(session, transport: network, current: { true })) == nil, "signed out cannot upload")
    var canPublish = true, customerNames = [String]()
    var customerStatus = 200
    var uploadStatus = 200
    var head = 0, ids = [String](), created = false, expired = false
    network.handler = platform { request in
        func json(_ body: [String: Any]) throws -> (Int, Data) {
            (200, try JSONSerialization.data(withJSONObject: body))
        }
        let path = request.url!.path
        if path == "/oauth2/token" {
            if expired { return (400, Data(#"{"error":"invalid_grant"}"#.utf8)) }
            return (200, tokenResponse(exp: Date().timeIntervalSince1970 + 900, refresh: "fake"))
        }
        if path == "/oauth2/revoke" { return (200, Data()) }
        if path == "/blob" {
            check(request.value(forHTTPHeaderField: "X-Remarp-Token") == nil && request.httpBody == logo, "token-free logo PUT")
            return (uploadStatus, Data())
        }
        check(request.value(forHTTPHeaderField: "X-Remarp-Token") != nil, "authenticated API")
        check(request.value(forHTTPHeaderField: "x-amz-content-sha256") == sha256Hex(request.httpBody ?? Data()), "payload hash")
        if expired { return (401, Data()) }
        let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        switch path {
        case "/api/v1/workspace":
            let rows: [[String: Any]] = [
                ["slug": "demo", "customer": "example", "title": "Demo", "headRev": 3, "editable": true],
                ["slug": "offline", "customer": "example", "title": "Archived talk", "headRev": 5, "editable": true, "takenDown": true],
                ["slug": "reader", "customer": "example", "title": "Private", "headRev": 1, "editable": false],
                ["slug": "next", "customer": "example", "title": "Next deck", "headRev": 1, "editable": true],
                ["slug": "other", "customer": "second", "title": "Other", "headRev": 2, "editable": true],
                ["slug": "locked", "title": "Read only", "headRev": 4, "editable": false],
                ["slug": "unknown", "title": "Unknown", "headRev": 4],
                ["slug": "hidden", "title": "Hidden", "headRev": 5, "editable": true, "takenDown": true]
            ]
            return try json(["canPublish": canPublish, "decks": rows])
        case "/api/v1/customers":
            if customerStatus != 200 { return (customerStatus, Data()) }
            return try json(["customers": customerNames.map { ["name": $0] }])
        case "/api/v1/decks":
            check(body?["customer"] as? String == "example", "customer assigned on create")
            created = true
            fallthrough
        case "/api/v1/decks/demo":
            if !created { return (404, Data()) }
            return try json(["slug": "demo", "customer": "example", "headRev": head])
        case "/api/v1/decks/demo/uploads":
            let headers = ["x-amz-checksum-sha256": Data(SHA256.hash(data: logo)).base64EncodedString()]
            return try json(["uploads": [["sha256": sha256Hex(logo), "url": "https://storage.example/blob", "headers": headers]]])
        case "/api/v1/decks/demo/versions":
            ids.append(body?["requestId"] as? String ?? "")
            head = (body?["baseRev"] as? Int ?? -1) + 1
            if ids.count == 1 || ids.count == 4 { throw Unreachable() }
            if ids.count == 2 { return (500, Data()) }
            return try json(["rev": head, "vid": "v\(head)-example"])
        default: throw Unreachable()
        }
    }
    approve(web)
    try await session.signIn()
    let publisher = try Publisher(session, transport: network, current: { true })
    var settings = config
    settings.dashboardUrl = "https://dashboard.example.com"
    check(settings.customerSettings?.absoluteString == "https://dashboard.example.com/#customers", "dashboard origin")
    for invalid in ["http://dashboard.example.com", "https://user@example.com", "https://example.com/?x=1", "https://example.com/path"] {
        settings.dashboardUrl = invalid
        check(settings.customerSettings == nil, "unsafe dashboard rejected")
    }
    canPublish = false
    var browser = PublishSelection()
    browser.refresh(try await publisher.directory(), previous: nil)
    browser.navigate(.everyone)
    browser.slug = "fresh"
    check((try? browser.choice()) == nil && network.requests(to: "/api/v1/customers").isEmpty, "no publisher access")
    canPublish = true
    browser.refresh(try await publisher.directory(), previous: nil)
    check(browser.customers.isEmpty && browser.directory?.isAdmin == false, "empty non-admin listing")
    customerNames = ["second", "example", "../invalid"]
    let malformed = try await publisher.directory()
    check(malformed.customers.isEmpty && malformed.customerFailure != nil, "malformed directory fails closed for customers")
    customerNames = ["second", "example"]
    let listing = try await publisher.directory()
    for saved in [everyone, try PublishTarget(slug: "gone", customer: "example"), try PublishTarget(slug: "locked", customer: nil)] {
        var restored = PublishSelection()
        restored.refresh(listing, previous: saved)
        check(restored.folder == .all && restored.selectionNotice != nil && (try? restored.choice()) == nil,
              "unavailable saved target never becomes a new publication")
    }
    browser.refresh(listing, previous: nil)
    check(try browser.choice().target == PublishTarget(slug: "fresh", customer: nil), "refresh preserves folder and new slug")
    for deck in browser.decks {
        browser.update = deck
        check((try? browser.choice()) == nil, "locked or taken down deck refused")
    }
    browser.navigate(.all)
    browser.query = "EXA"
    check(browser.customers == ["example"] && (try? browser.choice()) == nil, "customer search and root cannot publish")
    browser.navigate(.customer("example"))
    check(browser.decks.map(\.slug) == ["demo", "offline", "reader", "next"], "exact folder only")
    let table = PublishDeckTable()
    let binding = Binding(get: { browser }, set: { browser = $0 })
    let listWindow = NSWindow(contentViewController: table)
    listWindow.setContentSize(NSSize(width: 540, height: 240))
    table.display(binding)
    listWindow.layoutIfNeeded()
    for row in browser.decks.indices {
        guard let cell = table.table.view(atColumn: 0, row: row, makeIfNecessary: true) as? PublishDeckCell else {
            check(false, "publish table provides a native cell")
            continue
        }
        cell.layoutSubtreeIfNeeded()
        let rowRect = table.table.rect(ofRow: row)
        for label in [cell.title, cell.slug, cell.status] {
            let rect = label.convert(label.bounds, to: table.table)
            check(rowRect.insetBy(dx: -1, dy: -1).contains(rect) && rect.width >= label.intrinsicContentSize.width,
                  "row \(row) contains its complete title, slug and status")
        }
    }
    func pressKey(_ code: UInt16, text: String? = nil, modifiers: NSEvent.ModifierFlags = []) {
        let key = text ?? (code == 125 ? "\u{f701}" : "\u{f700}")
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                                     windowNumber: listWindow.windowNumber, context: nil, characters: key,
                                     charactersIgnoringModifiers: key, isARepeat: false, keyCode: code)!
        table.table.keyDown(with: event)
    }
    pressKey(125)
    pressKey(125)
    check(table.table.selectedRow == 3 && browser.update?.slug == "next", "down arrow skips suspended and read-only rows")
    pressKey(126)
    check(table.table.selectedRow == 0 && browser.update?.slug == "demo", "up arrow returns to editable deck")
    pressKey(125, modifiers: .option)
    check(table.table.selectedRow == 3 && browser.update?.slug == "next", "Option-Down jumps to the last editable deck")
    pressKey(126, modifiers: .option)
    pressKey(0, text: "a")
    pressKey(35, text: "p")
    check(table.table.selectedRow == 0 && browser.update?.slug == "demo", "type selection preserves the active deck on blocked matches")
    for unavailable in [1, 2] {
        check(!table.table.canChoose(unavailable) &&
              table.tableView(table.table, typeSelectStringFor: nil, row: unavailable) == nil,
              "blocked row excluded from mouse and type selection")
        table.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        let rect = table.table.rect(ofRow: unavailable)
        let point = table.table.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
        let click = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0,
                                       windowNumber: listWindow.windowNumber, context: nil,
                                       eventNumber: 1, clickCount: 1, pressure: 1)!
        table.table.mouseDown(with: click)
        check(table.table.selectedRow == 0 && browser.update?.slug == "demo", "blocked click preserves the active deck")
        table.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        check(try browser.choice().target == customer && table.table.selectedRow == 0,
              "native table highlight and update target agree")
        table.table.selectRowIndexes(IndexSet(integer: unavailable), byExtendingSelection: false)
        check(table.table.selectedRowIndexes.isEmpty && browser.update == nil && (try? browser.choice()) == nil,
              "native unavailable selection clears highlight and blocks the previous target")
    }
    browser.slug = "proposed"
    table.table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
    check(browser.slug.isEmpty && (try? browser.choice()) == nil, "inactive row cannot arm a typed new target")
    table.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
    table.table.deselectAll(nil)
    check(browser.update == nil && (try? browser.choice()) == nil, "native deselection disarms update")
    // AppKit returns private NSTableRow proxies. Keep them opaque across the
    // Objective-C AX boundary instead of forcing a Swift [NSAccessibilityRow] cast.
    if let rows = table.table.value(forKey: "accessibilityRows") as? NSArray, rows.count == 4 {
        for unavailable in [1, 2] {
            table.table.setValue([rows[0]], forKey: "accessibilitySelectedRows")
            check(try browser.choice().target == customer && table.table.selectedRow == 0,
                  "AX selection sets the actual target")
            table.table.setValue([rows[unavailable]], forKey: "accessibilitySelectedRows")
            let selected = table.table.value(forKey: "accessibilitySelectedRows") as? NSArray
            check(table.table.selectedRowIndexes.isEmpty && selected?.count == 0
                  && browser.update == nil && (try? browser.choice()) == nil,
                  "AX selection of unavailable row disarms publishing and clears AXSelectedRows")
        }
    } else {
        check(false, "publish table exposes its accessibility rows")
    }
    listWindow.orderOut(nil)
    browser.slug = "other"
    do {
        _ = try browser.choice()
        check(false, "other customer slug cannot be created")
    } catch let error as CoreError {
        check(error.localizedDescription.contains("원래 폴더") && !error.localizedDescription.contains("second"),
              "cross-folder conflict offers recovery without naming another customer")
    }
    browser.slug = "customer-only"
    browser.navigate(.all)
    browser.navigate(.everyone)
    check(browser.slug.isEmpty && (try? browser.choice()) == nil, "customer slug never carries over to public")
    browser.navigate(.customer("example"))
    browser.update = browser.decks.first
    browser.refresh(listing, previous: nil)
    let choice = try browser.choice()
    check(choice.target == customer && choice.revision == 3, "refresh retains immutable update")
    let retryAlert = PublishConfirmation.confirmation(choice, address: customer.address(sessionBase),
                                                     draft: sampleDraft, count: files.count, retry: true)
    let retryAction = (retryAlert.accessoryView as? PublishActions)?.publish
    check(retryAlert.messageText.contains("고객 전용") && retryAction?.title.contains("고객 전용 재시도") == true
          && retryAction?.title.contains("노트 노출") == true
          && retryAlert.informativeText.contains("이미 반영"), "retry confirms audience and previous commit status")
    for code in [403, 500] {
        customerStatus = code
        let partial = try await publisher.directory()
        if code == 403 {
            check(partial.customerFailure?.contains("관리자") == true, "customer permission denial suggests asking an admin")
        }
        browser.refresh(partial, previous: nil)
        if code == 403 {
            do {
                _ = try browser.choice()
                check(false, "denied customer cannot be confirmed")
            } catch let error as CoreError {
                check(error.localizedDescription.contains("권한") && !error.localizedDescription.contains("새로고침"),
                      "403 validation explains access instead of retrying the lookup")
            }
            table.display(binding)
            table.table.selectRowIndexes(IndexSet(integer: 3), byExtendingSelection: false)
            check(!table.table.isEnabled && table.table.selectedRow == 0 && browser.update?.slug == "demo"
                  && browser.selectionNotice == nil && (try? browser.choice()) == nil,
                  "403 keeps the remembered deck disabled and prevents changing targets")
        }
        check(partial.customerFailure != nil && browser.folder == .customer("example") && (try? browser.choice()) == nil,
              "failed customer lookup preserves selection without making it public")
        var explicit = PublishSelection()
        explicit.refresh(partial, previous: nil)
        explicit.navigate(.everyone)
        explicit.slug = "fresh"
        check(try explicit.choice().target.customer == nil, "explicit public choice still uses workspace permission")
    }
    customerStatus = 200
    browser.refresh(try await publisher.directory(), previous: nil)
    check(try browser.choice().target == customer, "retry restores the selected customer deck")
    browser.navigate(.customer("second"))
    check(browser.update == nil && (try? browser.choice()) == nil, "changing customer clears update")
    browser.update = listing.decks.first
    check((try? browser.choice()) == nil, "stale cross-customer selection refused")
    customerNames = ["example"]
    browser.refresh(try await publisher.directory(), previous: nil)
    check(browser.folder == .all && browser.query == "EXA", "removed customer returns to root with search intact")
    check(network.requests(to: "/api/v1/decks").isEmpty, "browsing makes no writes")
    do {
        try await publisher.publish(files, title: "Demo", target: customer, revision: 0, stateFile: state)
        check(false, "missing update refused")
    } catch let error as CoreError {
        check(error.localizedDescription == Publisher.publishMissing, "a missing or deleted update asks for a new path")
    }
    check(!publisher.outcomeUnknown, "missing target is a definite failure")
    check(network.requests(to: "/api/v1/decks").isEmpty, "missing update never falls back to create")
    let preference = folder.appendingPathComponent("target.json")
    try JSONEncoder().encode(everyone).write(to: preference)
    let deleted = FakeTransport()
    let creator = try Publisher(session, transport: deleted, current: { true })
    for code in [400, 404] {
        deleted.handler = { _ in (code, Data()) }
        do {
            try await creator.publish(files, title: "Demo", target: customer, revision: nil,
                                      stateFile: state, preference: preference)
            check(false, "deleted customer stops creation")
        } catch let error as CoreError {
            check(error.localizedDescription.contains("고객 폴더"), "new deck failure identifies customer folder")
        }
        check(try JSONDecoder().decode(PublishTarget.self, from: Data(contentsOf: preference)) == everyone,
              "failed create leaves previous target intact")
    }
    let rejectedTargets: [(String, String)] = [
        (#"{"slug":"demo","customer":"example","headRev":0,"takenDown":true}"#, "중단"),
        (#"{"slug":"demo","customer":"another","headRev":0}"#, "공개 범위"),
        (#"{"slug":"demo","customer":"example","headRev":2}"#, "버전")
    ]
    for (response, reason) in rejectedTargets {
        deleted.handler = { _ in (200, Data(response.utf8)) }
        do {
            try await creator.publish(files, title: "Demo", target: customer, revision: 0, stateFile: state)
            check(false, "changed target stops update")
        } catch let error as CoreError {
            check(error.localizedDescription.contains(reason) && !error.localizedDescription.contains("another"),
                  "changed target identifies the cause without exposing another customer")
        }
    }
    uploadStatus = 403
    do {
        try await publisher.publish(files, title: "Demo", target: customer, revision: nil, stateFile: state, preference: preference)
        check(false, "upload rejection stops publishing")
    } catch let error as CoreError {
        check(error.localizedDescription.contains("업로드") && ids.isEmpty, "storage 403 is a retryable upload error")
    }
    uploadStatus = 200
    do {
        try await publisher.publish(files, title: "Demo", target: customer, revision: 0, stateFile: state, preference: preference)
        check(false, "lost response reported")
    } catch is Unreachable {}
    check(publisher.outcomeUnknown, "lost commit response requires same-target retry")
    check(try JSONDecoder().decode(PublishTarget.self, from: Data(contentsOf: preference)) == customer,
          "created target retained for commit retry")
    do {
        try await publisher.publish(files, title: "Demo", target: customer, revision: head, stateFile: state)
        check(false, "routing failure reported")
    } catch AccountError.server(500) {}
    check(publisher.outcomeUnknown, "failed replay leaves the result unconfirmed")
    try await publisher.publish(files, title: "Demo", target: customer, revision: head, stateFile: state)
    check(!publisher.outcomeUnknown && publisher.confirmedPriorRevision == 1, "successful replay confirms an existing revision")
    let commits = network.requests(to: "/api/v1/decks/demo/versions")
    check(ids.count == 3 && Set(ids).count == 1 && UUID(uuidString: ids[0]) != nil &&
          Set(commits.compactMap(\.httpBody)).count == 1, "lost response and 500 retry identical request bytes")
    try Data("Changed".utf8).write(to: root.appendingPathComponent("index.html"))
    let updated = try AudienceFile.snapshot(root)
    do {
        try await publisher.publish(updated, title: "Demo", target: customer, revision: head, stateFile: state)
        check(false, "second lost response reported")
    } catch is Unreachable {}
    try Data("Edited again".utf8).write(to: root.appendingPathComponent("index.html"))
    let latest = try AudienceFile.snapshot(root)
    let reopenedPublisher = try Publisher(session, transport: network, current: { true })
    try await reopenedPublisher.publish(latest, title: "Demo", target: customer, revision: head, stateFile: state)
    let retried = network.requests(to: "/api/v1/decks/demo/versions")
    check(ids.count == 6 && ids[3] == ids[4] && retried[3].httpBody == retried[4].httpBody &&
          ids[4] != ids[5] && head == 3, "edit after response loss replays saved request before committing a new UUID and base")
    do {
        try await publisher.publish(files, title: "Demo", target: everyone, revision: head, stateFile: state)
        check(false, "customer cannot become public")
    } catch is CoreError {}
    check(ids.count == 6, "no commit after mismatch")
    let publicState = folder.appendingPathComponent("public.json")
    let publicNetwork = FakeTransport()
    var publicHead = 0
    publicNetwork.handler = { request in
        switch request.url?.path {
        case "/api/v1/decks/demo":
            let detail: [String: Any] = ["slug": "demo", "headRev": publicHead, "customer": NSNull()]
            return (200, try JSONSerialization.data(withJSONObject: detail))
        case "/api/v1/decks/demo/uploads": return (200, Data(#"{"uploads":[]}"#.utf8))
        case "/api/v1/decks/demo/versions":
            let body = try JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any]
            if body?["requestId"] as? String == "conflicting-request" { return (409, Data()) }
            check(body?["baseRev"] as? Int == publicHead, "update uses the confirmed remote base")
            return (201, try JSONSerialization.data(withJSONObject: ["rev": publicHead + 1, "vid": "v-demo"]))
        default: throw Unreachable()
        }
    }
    let publicPublisher = try Publisher(session, transport: publicNetwork, current: { true })
    try await publicPublisher.publish(files, title: "Demo", target: everyone, revision: 0, stateFile: publicState)
    publicHead = 2
    do {
        try await publicPublisher.publish(updated, title: "Demo", target: everyone, revision: 1, stateFile: publicState)
        check(false, "another writer advanced the head")
    } catch is CoreError {}
    check(publicNetwork.requests(to: "/api/v1/decks/demo/versions").count == 1, "public upload and stale revision refusal")
    publicHead = 3
    try await publicPublisher.publish(files, title: "Demo", target: everyone, revision: 3, stateFile: publicState)
    check(publicNetwork.requests(to: "/api/v1/decks/demo/versions").count == 2,
          "confirmed newer version supersedes this Mac's cached hash")
    let pending = Publication(revision: 2, pendingID: "conflicting-request", pendingHash: "old", pendingFiles: [])
    for confirmed in [5, 1] {
        publicHead = confirmed
        try JSONEncoder().encode(pending).write(to: publicState)
        try await publicPublisher.publish(files, title: "Demo", target: everyone, revision: confirmed, stateFile: publicState)
        let saved = try JSONDecoder().decode(Publication.self, from: Data(contentsOf: publicState))
        check(saved.revision == confirmed + 1 && saved.pendingID == nil, "unrelated pending base superseded")
    }
    publicHead = 3
    try JSONEncoder().encode(pending).write(to: publicState)
    do {
        try await publicPublisher.publish(files, title: "Demo", target: everyone, revision: 3, stateFile: publicState)
        check(false, "replay conflict requires reconfirmation")
    } catch AccountError.server(409) {}
    try await publicPublisher.publish(files, title: "Demo", target: everyone, revision: 3, stateFile: publicState)
    let recovered = try JSONDecoder().decode(Publication.self, from: Data(contentsOf: publicState))
    check(recovered.revision == 4, "reconfirmation after a competing commit can progress")
    publicNetwork.holdWhen = { $0.url?.path == "/api/v1/decks/demo/versions" }
    for cancel in [true, false] {
        publicNetwork.pending = nil
        var currentDraft = true
        let inFlight = try Publisher(session, transport: publicNetwork, current: { currentDraft })
        let pendingState = folder.appendingPathComponent(UUID().uuidString)
        let commitTask = Task {
            try await inFlight.publish(files, title: "Demo", target: everyone, revision: publicHead, stateFile: pendingState)
        }
        await waitUntil { publicNetwork.pending != nil }
        if cancel { commitTask.cancel() } else { currentDraft = false }
        publicNetwork.pending?.resume()
        do {
            try await commitTask.value
            check(false, "interrupted commit remains unconfirmed")
        } catch {
            check(inFlight.outcomeUnknown && FileManager.default.fileExists(atPath: pendingState.path),
                  "cancellation or draft change during commit keeps retry state and uncertainty")
        }
    }
    let adminNetwork = FakeTransport(), adminWeb = FakeWeb()
    let admin = makeSession(adminNetwork, adminWeb, FakeStore())
    var added = false
    adminNetwork.handler = platform { request in
        switch request.url?.path {
        case "/oauth2/token": return (200, tokenResponse(exp: Date().timeIntervalSince1970 + 900, refresh: "fake", groups: ["admins"]))
        case "/api/v1/workspace": return (200, Data(#"{"canPublish":true,"decks":[]}"#.utf8))
        case "/api/v1/customers":
            return (200, Data((added ? #"{"customers":[{"name":"new-client"}]}"# : #"{"customers":[]}"#).utf8))
        default: throw Unreachable()
        }
    }
    approve(adminWeb)
    try await admin.signIn()
    let manager = try Publisher(admin, transport: adminNetwork, current: { true })
    var empty = PublishSelection()
    empty.refresh(try await manager.directory(), previous: nil)
    check(empty.directory?.isAdmin == true && empty.customers.isEmpty, "admin can manage an empty directory")
    empty.slug = "draft-name"
    added = true
    empty.refresh(try await manager.directory(), previous: nil)
    check(empty.customers == ["new-client"] && empty.slug == "draft-name", "return from management preserves draft")
    var valid = true
    let interrupted = try Publisher(session, transport: network, current: { valid })
    network.holdWhen = { $0.url?.path == "/blob" }
    let task = Task { try await interrupted.publish(files, title: "Demo", target: customer, revision: head, stateFile: state) }
    await waitUntil { network.pending != nil }
    valid = false
    network.pending?.resume()
    do { try await task.value; check(false, "stale upload stopped") }
    catch let error as CoreError {
        check(error.localizedDescription.contains("초안") && !interrupted.outcomeUnknown, "changed draft has a distinct error")
    }
    check(ids.count == 6, "changed draft during upload prevents a commit")
    network.pending = nil
    let leaving = Task { try await publisher.publish(files, title: "Demo", target: customer, revision: head, stateFile: state) }
    await waitUntil { network.pending != nil }
    await session.signOut()
    network.pending?.resume()
    do { try await leaving.value; check(false, "logout stopped the pending commit") } catch AccountError.notSignedIn {}
    try await session.signIn()
    let refreshed = try Publisher(session, transport: network, current: { true })
    network.holdWhen = nil
    expired = true
    do {
        try await refreshed.publish(files, title: "Demo", target: customer, revision: head, stateFile: state)
        check(false, "rejected refresh stopped publishing")
    } catch AccountError.notSignedIn {}
    check(ids.count == 6 && FileManager.default.fileExists(atPath: state.path), "logout and expiry preserve state without another commit")
    let document = PDFDocument()
    let image = NSImage(size: NSSize(width: 200, height: 120))
    image.lockFocus()
    NSColor.blue.setFill()
    NSBezierPath(rect: NSRect(origin: .zero, size: image.size)).fill()
    image.unlockFocus()
    if let page = PDFPage(image: image) { document.insert(page, at: 0) }
    let file = folder.appendingPathComponent("example.pdf")
    check(document.write(to: file), "synthetic PDF written")
    let pdf = try await DocumentImport.convert(file)
    check(pdf.editable && pdf.isDocumentHTML && !pdf.isPage && !pdf.isRemarpHTML && pdf.writesNotes && pdf.origin.isEmpty
          && pdf.slides.count == 1 && pdf.slides[0].body.contains("images/") && pdf.slides[0].file == "index.html",
          "PDF imports as an editable v1 page (document-html), not a Markdown draft")
    check(document.page(at: 0).map(DocumentImport.shownSize) == NSSize(width: 200, height: 120), "PDF page size is sent as shown")
    let store = LocalDeckStore()
    let edited = try await store.save(pdf, index: 0, body: pdf.slides[0].body + "<p>Edited</p>", notes: "Private",
                                      size: "", allSlides: false)
    let reopened = try await store.open(id: edited.id)
    let audience = try AudienceFile.snapshot(reopened.entry.deletingLastPathComponent())
    let html = try String(contentsOf: reopened.entry, encoding: .utf8)
    check(reopened.isDocumentHTML && reopened.slides[0].body.contains("Edited") && reopened.slides[0].notes == "Private" &&
          html.contains("Edited") && !html.contains("Private") && audience.contains(where: { $0.path.hasSuffix(".jpg") }),
          "offline PDF edit, save, reopen and audience image; notes stay out of the page")
    // A PDF with text: the extracted text is the slide's private documentText, never in the page.
    let texts = folder.appendingPathComponent("text.pdf")
    let drawn = NSMutableData()
    var box = CGRect(x: 0, y: 0, width: 400, height: 300)
    if let consumer = CGDataConsumer(data: drawn as CFMutableData), let context = CGContext(consumer: consumer, mediaBox: &box, nil) {
        context.beginPDFPage(nil)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        ("Quarterly revenue" as NSString).draw(at: NSPoint(x: 40, y: 150), withAttributes: [.font: NSFont.systemFont(ofSize: 24)])
        NSGraphicsContext.restoreGraphicsState()
        context.endPDFPage()
        context.closePDF()
    }
    try (drawn as Data).write(to: texts)
    let withText = try await DocumentImport.convert(texts)
    let shown = try String(contentsOf: withText.entry, encoding: .utf8)
    check(withText.isDocumentHTML && withText.slides[0].documentText.contains("Quarterly revenue") && !shown.contains("Quarterly"),
          "PDF text is kept privately as documentText and not drawn twice")
    // After a save and a reopen, what publishing would upload still lacks the text, and the notes keep none of it.
    let noted = try await store.open(id: try await store.save(withText, index: 0, body: withText.slides[0].body, notes: "Speaker",
                                                               size: "", allSlides: false).id)
    let published = try AudienceFile.snapshot(noted.entry.deletingLastPathComponent())
    check(noted.slides[0].documentText.contains("Quarterly revenue") && noted.slides[0].notes == "Speaker"
          && !published.contains(where: { String(decoding: $0.data, as: UTF8.self).contains("Quarterly") }),
          "saved PDF keeps documentText private: not in the published files or the notes")
    if let turned = PDFDocument(data: drawn as Data)?.page(at: 0) {
        turned.rotation = 90
        check(DocumentImport.shownSize(turned) == NSSize(width: 300, height: 400), "a turned PDF page is sent with its shown size")
    }
    // The explicit draft conversion still makes a Markdown draft.
    let draft = try Deck(await CoreBridge.call("rebuild", ["title": "Draft", "pages": [["lines": ["Title", "Body"], "images": [String]()]]]))
    check(!draft.isDocumentHTML && draft.kind.isEmpty && draft.slides[0].file == "draft.remarp.md", "draft conversion stays Markdown")
}

@MainActor
func runSessionChecks() async {
    let soon = Date().timeIntervalSince1970 + 240, later = Date().timeIntervalSince1970 + 600

    // Sign-in happy path
    do {
        let transport = FakeTransport(), web = FakeWeb(), store = FakeStore()
        approve(web)
        transport.handler = platform { _ in (200, tokenResponse(exp: later, refresh: "refresh-1")) }
        let session = makeSession(transport, web, store)
        var seen: [String] = []
        session.onChange = { state in
            switch state {
            case .signedOut: seen.append("out")
            case .signingIn: seen.append("in-progress")
            case .signedIn(let claims): seen.append("in:\(claims.name)")
            }
        }
        var threw = false
        do { try await session.signIn() } catch { threw = true }
        if case .signedIn(let claims) = session.state { check(claims.name == "Owner" && !threw, "sign-in ends signed in as the fixture user") }
        else { check(false, "sign-in ends signed in as the fixture user") }
        check(store.items == [sessionHost: "refresh-1"], "sign-in saves the refresh token under the base-URL host")
        check(seen == ["in-progress", "in:Owner"], "state changes are reported in order (\(seen))")
        check(web.calls.count == 1 && web.calls[0].scheme == "remarp" && web.calls[0].url.host == "pfx.auth.ap-northeast-2.amazoncognito.com",
              "the sheet opens the hosted UI with the remarp scheme")
        let exchange = transport.requests(to: "/oauth2/token")
        let fields = exchange.first.map(formFields) ?? [:]
        let authorizeItems = URLComponents(url: web.calls[0].url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let challenge = authorizeItems.first { $0.name == "code_challenge" }?.value
        check(exchange.count == 1 && exchange[0].httpMethod == "POST" && exchange[0].url?.host == "pfx.auth.ap-northeast-2.amazoncognito.com"
              && exchange[0].value(forHTTPHeaderField: "Content-Type") == "application/x-www-form-urlencoded"
              && exchange[0].value(forHTTPHeaderField: "Authorization") == nil, "the code exchange is a public-client form POST to the token endpoint")
        check(fields["grant_type"] == "authorization_code" && fields["client_id"] == "client123" && fields["code"] == "CODE"
              && fields["redirect_uri"] == "remarp://auth/callback" && fields.count == 5, "the code exchange carries exactly the five parameters")
        check(fields["code_verifier"].map { PKCE.challenge(for: $0) } == challenge, "the exchanged verifier matches the authorize challenge")
        check(transport.requests(to: "/config.json").count == 1, "config.json is fetched once")
    }

    // Cancelled sheet is silent
    do {
        let transport = FakeTransport(), web = FakeWeb(), store = FakeStore()
        transport.handler = platform { _ in (500, Data()) }
        web.respond = { _ in
            throw NSError(domain: ASWebAuthenticationSessionErrorDomain, code: ASWebAuthenticationSessionError.Code.canceledLogin.rawValue)
        }
        let session = makeSession(transport, web, store)
        var threw = false
        do { try await session.signIn() } catch { threw = true }
        var signedOut = false
        if case .signedOut = session.state { signedOut = true }
        check(!threw && signedOut, "canceledLogin returns normally and stays signed out")
        check(transport.requests(to: "/oauth2/token").isEmpty && store.items.isEmpty, "canceledLogin exchanges nothing and stores nothing")
    }

    // Denied and forged callbacks never reach the token endpoint
    do {
        let transport = FakeTransport(), web = FakeWeb(), store = FakeStore()
        transport.handler = platform { _ in (200, tokenResponse(exp: later, refresh: "r")) }
        let session = makeSession(transport, web, store)
        web.respond = { _ in URL(string: "remarp://auth/callback?error=access_denied")! }
        var denied = false
        do { try await session.signIn() } catch AuthError.denied("access_denied") { denied = true } catch {}
        web.respond = { _ in URL(string: "remarp://auth/callback?code=CODE&state=forged")! }
        var mismatch = false
        do { try await session.signIn() } catch AuthError.stateMismatch { mismatch = true } catch {}
        var signedOut = false
        if case .signedOut = session.state { signedOut = true }
        check(denied && mismatch && signedOut, "denied and forged-state callbacks throw and stay signed out")
        check(transport.requests(to: "/oauth2/token").isEmpty && store.items.isEmpty, "rejected callbacks never exchange a code")
    }

    // Restore
    do {
        let transport = FakeTransport(), web = FakeWeb(), store = FakeStore()
        store.items[sessionHost] = "stale"
        transport.handler = platform { _ in (400, Data(#"{"error":"invalid_grant"}"#.utf8)) }
        let session = makeSession(transport, web, store)
        await session.restore()
        await session.restore()
        var signedOut = false
        if case .signedOut = session.state { signedOut = true }
        check(signedOut && store.items.isEmpty, "invalid_grant on restore deletes the session store item and signs out")
        check(transport.requests(to: "/oauth2/token").count == 1, "a rejected token is not retried on the next restore")
        check(formFields(transport.requests(to: "/oauth2/token")[0])["grant_type"] == "refresh_token"
              && formFields(transport.requests(to: "/oauth2/token")[0])["refresh_token"] == "stale"
              && transport.requests(to: "/oauth2/token")[0].value(forHTTPHeaderField: "Authorization") == nil,
              "restore sends the stored refresh token without credentials")
    }
    do {
        let transport = FakeTransport(), web = FakeWeb(), store = FakeStore()
        store.items[sessionHost] = "refresh-1"
        let session = makeSession(transport, web, store)
        await session.restore()
        var signedOut = false
        if case .signedOut = session.state { signedOut = true }
        check(signedOut && store.items[sessionHost] == "refresh-1", "restore without a network stays signed out and keeps the session store item")
        transport.handler = platform { _ in (200, tokenResponse(exp: later)) }
        let token = try? await session.idToken()
        var signedIn = false
        if case .signedIn(let claims) = session.state { signedIn = claims.name == "Owner" }
        check(token != nil && signedIn && store.items[sessionHost] == "refresh-1", "the next idToken() retries the refresh and keeps the stored refresh token")
        let serverError = FakeTransport(), other = makeSession(serverError, web, store)
        serverError.handler = platform { _ in (500, Data()) }
        await other.restore()
        check(store.items[sessionHost] == "refresh-1", "a server error on restore keeps the session store item")
    }

    do {
        let transport = FakeTransport(), web = FakeWeb(), store = FakeStore()
        store.items[sessionHost] = "previous"
        approve(web)
        transport.handler = platform { _ in (200, tokenResponse(exp: later, refresh: "new")) }
        let session = makeSession(transport, web, store)
        try? await session.signIn(interactive: true)
        check(web.calls.count == 1 && store.calls == ["save"] && store.items[sessionHost] == "new",
              "an interactive signIn opens the browser without loading the previous account")
    }
    do {
        let transport = FakeTransport(), web = FakeWeb(), store = FakeStore()
        store.items[sessionHost] = "expired"
        store.deadline = Date.distantPast
        let session = makeSession(transport, web, store)
        await session.restore()
        check(store.items.isEmpty && transport.requests.isEmpty && web.calls.isEmpty,
              "expired sessions are removed before restore makes any request")
    }

    do {
        let transport = FakeTransport(), web = FakeWeb(), store = FakeStore()
        store.items[sessionHost] = "old"
        transport.holdWhen = { formFields($0)["grant_type"] == "refresh_token" }
        transport.handler = platform { _ in (200, tokenResponse(exp: later, refresh: "late")) }
        let session = makeSession(transport, web, store)
        let restoring = Task { @MainActor in await session.restore() }
        await waitUntil { transport.pending != nil }
        await session.signOut()
        transport.pending?.resume()
        await restoring.value
        check(!session.hasStoredSession && store.items.isEmpty && AccountMenu.signedInName(session.state) == nil,
              "a refresh finishing after logout cannot restore the previous account")
    }

    // 로그인… after a launch that could not reach the server
    for reachable in [true, false] {
        let transport = FakeTransport(), web = FakeWeb(), store = FakeStore()
        store.items[sessionHost] = "refresh-1"
        let session = makeSession(transport, web, store)
        await session.restore()
        approve(web)
        transport.handler = platform { request in
            if formFields(request)["grant_type"] == "refresh_token" {
                return reachable ? (200, tokenResponse(exp: later)) : (400, Data(#"{"error":"invalid_grant"}"#.utf8))
            }
            return (200, tokenResponse(exp: later, refresh: "refresh-2"))
        }
        try? await session.resumeOrSignIn()
        var signedIn = false
        if case .signedIn = session.state { signedIn = true }
        check(signedIn && web.calls.count == (reachable ? 0 : 1)
              && store.items[sessionHost] == (reachable ? "refresh-1" : "refresh-2"),
              reachable ? "로그인… restores a session kept through an offline launch without a password"
                        : "로그인… opens the sign-in page once the stored session is rejected")
    }
    do {
        let transport = FakeTransport(), web = FakeWeb(), store = FakeStore()
        approve(web)
        transport.handler = platform { _ in (200, tokenResponse(exp: later, refresh: "new")) }
        let session = makeSession(transport, web, store)
        try? await session.resumeOrSignIn()
        check(web.calls.count == 1 && transport.requests(to: "/oauth2/token").count == 1 && store.items[sessionHost] == "new",
              "로그인… without a stored session goes straight to the sign-in page")
    }

    // signIn retries the stored session first
    do {
        let transport = FakeTransport(), web = FakeWeb(), store = FakeStore()
        store.items[sessionHost] = "refresh-1"
        let session = makeSession(transport, web, store)
        await session.restore()
        check(session.hasStoredSession, "a stored refresh token is reported after a restore without network")
        transport.handler = platform { _ in (200, tokenResponse(exp: later)) }
        try? await session.signIn()
        var signedIn = false
        if case .signedIn(let claims) = session.state { signedIn = claims.name == "Owner" }
        check(signedIn && web.calls.isEmpty && store.items[sessionHost] == "refresh-1",
              "signIn after a failed restore refreshes the stored session without a sheet")
    }
    do {
        let transport = FakeTransport(), web = FakeWeb(), store = FakeStore()
        store.items[sessionHost] = "refresh-1"
        transport.handler = platform { _ in (503, Data()) }
        let session = makeSession(transport, web, store)
        var threw = false
        do { try await session.signIn() } catch { threw = true }
        var signedOut = false
        if case .signedOut = session.state { signedOut = true }
        check(threw && signedOut && web.calls.isEmpty && store.items[sessionHost] == "refresh-1" && session.hasStoredSession,
              "signIn with a 5xx refresh throws, opens no sheet and keeps the session store item")
    }
    do {
        let transport = FakeTransport(), web = FakeWeb(), store = FakeStore()
        store.items[sessionHost] = "stale"
        approve(web)
        transport.handler = platform { request in
            let fields = formFields(request)
            if fields["grant_type"] == "refresh_token" { return (400, Data(#"{"error":"invalid_grant"}"#.utf8)) }
            return (200, tokenResponse(exp: later, refresh: "refresh-2"))
        }
        let session = makeSession(transport, web, store)
        try? await session.signIn()
        var signedIn = false
        if case .signedIn = session.state { signedIn = true }
        check(signedIn && web.calls.count == 1 && store.items[sessionHost] == "refresh-2",
              "invalid_grant during signIn deletes the stale item and opens the sheet")
    }

    // idToken refresh window
    do {
        let transport = FakeTransport(), web = FakeWeb(), store = FakeStore()
        approve(web)
        transport.handler = platform { request in
            formFields(request)["grant_type"] == "authorization_code"
                ? (200, tokenResponse(exp: soon, refresh: "refresh-1")) : (200, tokenResponse(name: "Again", exp: later))
        }
        let session = makeSession(transport, web, store)
        try? await session.signIn()
        let refreshed = try? await session.idToken()
        var refreshedName = ""
        if case .signedIn(let claims) = session.state { refreshedName = claims.name }
        check(refreshed != nil && refreshedName == "Again", "an ID token 4 minutes from expiry is refreshed")
        check(transport.requests(to: "/oauth2/token").count == 2, "exactly one refresh request was sent")
        check(formFields(transport.requests(to: "/oauth2/token")[1])["grant_type"] == "refresh_token"
              && formFields(transport.requests(to: "/oauth2/token")[1])["refresh_token"] == "refresh-1"
              && transport.requests(to: "/oauth2/token")[1].value(forHTTPHeaderField: "Authorization") == nil,
              "the refresh sends the stored refresh token without credentials")
        check(store.items[sessionHost] == "refresh-1", "a refresh response without a refresh token keeps the stored one")
        _ = try? await session.idToken()
        check(transport.requests(to: "/oauth2/token").count == 2, "an ID token 10 minutes from expiry is not refreshed")
    }

    // One refresh for concurrent callers
    do {
        let transport = FakeTransport(), web = FakeWeb(), store = FakeStore()
        store.items[sessionHost] = "refresh-1"
        transport.handler = platform { _ in (200, tokenResponse(exp: later)) }
        let session = makeSession(transport, web, store)
        async let first = session.idToken()
        async let second = session.idToken()
        let tokens = try? await [first, second]
        check(tokens?.count == 2 && tokens?[0] == tokens?[1] && transport.requests(to: "/oauth2/token").count == 1,
              "two concurrent idToken() calls share one refresh")
        check(store.calls == ["load"], "the shared refresh reads the session store once, silently (\(store.calls))")
    }

    // me()
    do {
        let transport = FakeTransport(), web = FakeWeb(), store = FakeStore()
        store.items[sessionHost] = "refresh-1"
        var meCalls = 0
        transport.handler = platform { request in
            if request.url?.path == "/oauth2/token" { return (200, tokenResponse(exp: later)) }
            meCalls += 1
            return meCalls == 1 ? (401, Data())
                : (200, Data(#"{"sub":"u-1","name":"Owner","isAdmin":false,"owned":[],"editing":[]}"#.utf8))
        }
        let session = makeSession(transport, web, store)
        let profile = try? await session.me()
        let calls = transport.requests(to: "/api/v1/me")
        check(profile?["name"] as? String == "Owner" && calls.count == 2 && transport.requests(to: "/oauth2/token").count == 2,
              "me() refreshes once after a 401 and retries")
        check(calls.allSatisfy { ($0.value(forHTTPHeaderField: "X-Remarp-Token") ?? "").split(separator: ".").count == 3 }
              && calls.allSatisfy { $0.httpMethod == nil || $0.httpMethod == "GET" }, "me() sends the ID token in X-Remarp-Token")
        let alwaysDenied = FakeTransport(), denied = makeSession(alwaysDenied, web, store)
        alwaysDenied.handler = platform { request in request.url?.path == "/oauth2/token" ? (200, tokenResponse(exp: later)) : (401, Data()) }
        var failed = false
        do { _ = try await denied.me() } catch AccountError.server(401) { failed = true } catch {}
        check(failed && alwaysDenied.requests(to: "/api/v1/me").count == 2, "a second 401 fails after exactly one retry")
    }

    // Sign out
    do {
        let transport = FakeTransport(), web = FakeWeb(), store = FakeStore()
        approve(web)
        transport.handler = platform { request in
            if request.url?.path == "/oauth2/revoke" { throw Unreachable() }
            return (200, tokenResponse(exp: later, refresh: "refresh-1"))
        }
        let session = makeSession(transport, web, store)
        try? await session.signIn()
        let result = await session.signOut()
        var signedOut = false
        if case .signedOut = session.state { signedOut = true }
        let revoke = transport.requests(to: "/oauth2/revoke").first.map(formFields) ?? [:]
        check(signedOut && store.items.isEmpty, "signOut deletes the session store item even when revoke fails")
        check(result == .notRevoked, "a failed revoke is reported as not revoked")
        check(revoke["token"] == "refresh-1" && revoke["client_id"] == "client123" && revoke.count == 2, "signOut revokes the refresh token for the client")
        check(store.calls == ["load", "save", "delete"],
              "signOut revokes the token in memory and removes the item silently, without reading the session store (\(store.calls))")
        let afterwards = try? await session.idToken()
        check(afterwards == nil, "idToken() after signOut fails instead of refreshing")
        let logoutURL = "https://pfx.auth.ap-northeast-2.amazoncognito.com/logout?client_id=client123&logout_uri=remarp%3A%2F%2Fauth%2Fsignout"
        check(web.calls.count == 2 && web.calls[1].url.absoluteString == logoutURL && web.calls[1].scheme == "remarp",
              "signOut ends the hosted-UI session through the web authenticator with exactly the logout URL")
    }
    do {
        let transport = FakeTransport(), web = FakeWeb(), store = FakeStore()
        approve(web)
        transport.handler = platform { _ in (200, tokenResponse(exp: later, refresh: "refresh-1")) }
        let session = makeSession(transport, web, store)
        try? await session.signIn()
        web.respond = { _ in throw Unreachable() }
        await session.signOut()
        var signedOut = false
        if case .signedOut = session.state { signedOut = true }
        check(signedOut && store.items.isEmpty && web.calls.count == 2, "a failing logout page still leaves signOut signed out with the session store item gone")
    }

    // Sign-in ordering against stale refreshes
    do {
        let transport = FakeTransport(), web = FakeWeb(), store = FakeStore()
        store.items[sessionHost] = "stale"
        approve(web)
        transport.holdWhen = { formFields($0)["grant_type"] == "refresh_token" }
        transport.handler = platform { request in
            formFields(request)["grant_type"] == "refresh_token"
                ? (400, Data(#"{"error":"invalid_grant"}"#.utf8)) : (200, tokenResponse(exp: later, refresh: "fresh"))
        }
        let session = makeSession(transport, web, store)
        let restoring = Task { @MainActor in await session.restore() }
        await waitUntil { transport.pending != nil }
        try? await session.signIn()
        transport.pending?.resume()
        await restoring.value
        var signedIn = false
        if case .signedIn = session.state { signedIn = true }
        check(signedIn && store.items[sessionHost] == "fresh", "a stale invalid_grant after sign-in keeps the new session store item and stays signed in")
    }
    do {
        let transport = FakeTransport(), web = FakeWeb(), store = FakeStore()
        approve(web)
        web.holdNext = true
        transport.handler = platform { _ in (200, tokenResponse(exp: later, refresh: "fresh")) }
        let session = makeSession(transport, web, store)
        let signing = Task { @MainActor in try? await session.signIn() }
        await waitUntil { web.pending != nil }
        let duringToken = try? await session.idToken()
        try? await session.signIn()
        var stillSigningIn = false
        if case .signingIn = session.state { stillSigningIn = true }
        check(duringToken == nil && stillSigningIn, "idToken() during sign-in fails without leaving .signingIn")
        check(web.calls.count == 1, "a second signIn() during sign-in starts no second sheet")
        web.pending?.resume()
        await signing.value
        var signedIn = false
        if case .signedIn = session.state { signedIn = true }
        check(signedIn && store.items[sessionHost] == "fresh", "the first sign-in still completes")
    }
    do {
        let transport = FakeTransport(), web = FakeWeb(), store = FakeStore()
        approve(web)
        web.holdNext = true
        transport.handler = platform { _ in (200, tokenResponse(exp: later, refresh: "fresh")) }
        let session = makeSession(transport, web, store)
        let signing = Task { @MainActor in try? await session.signIn() }
        await waitUntil { web.pending != nil }
        await session.signOut()
        web.pending?.resume()
        await signing.value
        var signedOut = false
        if case .signedOut = session.state { signedOut = true }
        check(signedOut && store.items.isEmpty && transport.requests(to: "/oauth2/token").isEmpty,
              "signOut during sign-in wins: the finished sign-in is discarded")
    }

    // session store access without dialogs outside an explicit sign-in
    do {
        let transport = FakeTransport(), web = FakeWeb(), store = FakeStore()
        store.items[sessionHost] = "refresh-1"
        transport.handler = platform { _ in (200, tokenResponse(exp: soon)) }
        let session = makeSession(transport, web, store)
        await session.restore()
        for _ in 0..<5 { _ = session.hasStoredSession }
        _ = try? await session.idToken()
        _ = try? await session.refresh()
        var signedIn = false
        if case .signedIn = session.state { signedIn = true }
        check(signedIn && store.calls == ["load"] && transport.requests(to: "/oauth2/token").count == 3,
              "a restore reads the session store once, silently; menu checks and later refreshes reuse the token in memory (\(store.calls))")
    }
    do {
        let transport = FakeTransport(), web = FakeWeb(), store = FakeStore(), defaults = freshDefaults()
        approve(web)
        transport.handler = platform { _ in (200, tokenResponse(exp: later, refresh: "sample")) }
        let session = makeSession(transport, web, store, defaults: defaults)
        try? await session.signIn()
        let deadline = store.deadline
        check(abs(deadline.timeIntervalSinceNow - 30 * 86400) < 60, "a new session lasts at most 30 days")
        var clock = Date()
        let relaunched = AccountSession(baseURL: sessionBase, transport: transport, web: FakeWeb(),
                                        store: store, defaults: defaults, now: { clock })
        transport.handler = platform { _ in (200, tokenResponse(exp: later, refresh: "rotated")) }
        await relaunched.restore()
        check(relaunched.hasStoredSession && store.deadline == deadline && store.items[sessionHost] == "rotated",
              "relaunch and token rotation preserve the original deadline")
        clock = deadline
        let expired = try? await relaunched.idToken()
        check(expired == nil && store.items.isEmpty, "expiry clears even an unexpired ID token")
    }
    do {
        let transport = FakeTransport(), web = FakeWeb(), store = FakeStore()
        store.guarded = true
        approve(web)
        transport.handler = platform { _ in (200, tokenResponse(exp: later, refresh: "sample")) }
        let session = makeSession(transport, web, store)
        await session.restore()
        let result = try? await session.signIn()
        check(result == .unsaved && session.hasStoredSession && store.calls == ["load", "save"],
              "unavailable storage keeps a browser login in memory")
        check(!session.shouldNotifyMemoryOnly(.done) && session.shouldNotifyMemoryOnly(.unsaved)
              && !session.shouldNotifyMemoryOnly(.unsaved), "memory-only notice appears once per app session")
    }
    do {
        // The store locks during a session; signing out and in as another account.
        let transport = FakeTransport(), web = FakeWeb(), store = FakeStore(), defaults = freshDefaults()
        approve(web)
        var grants = 0, refreshes = 0
        transport.handler = platform { request in
            switch formFields(request)["grant_type"] {
            case "authorization_code":
                grants += 1
                return (200, tokenResponse(name: grants == 1 ? "First" : "Second", exp: soon, refresh: "account-\(grants)"))
            case "refresh_token":
                refreshes += 1
                return (200, tokenResponse(exp: soon, refresh: "rotated-\(refreshes)"))
            default:
                return (200, Data())
            }
        }
        let session = makeSession(transport, web, store, defaults: defaults)
        try? await session.signIn()
        store.guarded = true
        let token = try? await session.idToken()
        var signedIn = false
        if case .signedIn = session.state { signedIn = true }
        check(token != nil && signedIn, "a locked store during a session keeps it signed in without a dialog")
        await session.signOut()
        let afterwards = try? await session.idToken()
        var signedOut = false
        if case .signedOut = session.state { signedOut = true }
        check(signedOut && afterwards == nil && !session.hasStoredSession && store.items[sessionHost] != nil,
              "signOut clears memory and, when the item cannot be removed silently, signs out without a dialog")
        let relaunch = makeSession(FakeTransport(), FakeWeb(), store, defaults: defaults)
        await relaunch.restore()
        if case .signedOut = relaunch.state { signedOut = true } else { signedOut = false }
        check(signedOut && store.calls.filter { $0.hasPrefix("load") }.count == 1, "the signed-out item is never restored")
        store.guarded = false
        try? await session.signIn()
        var name = ""
        if case .signedIn(let claims) = session.state { name = claims.name }
        let stored = store.items[sessionHost] ?? ""
        check(name == "Second" && stored == "account-2",
              "signing in as another account replaces the item, once writable (\(stored), \(store.calls))")
        let next = makeSession(transport, FakeWeb(), store, defaults: defaults)
        store.guarded = false
        await next.restore()
        let sent = transport.requests(to: "/oauth2/token").last.map { formFields($0)["refresh_token"] ?? "" }
        check(sent == stored, "the next launch restores the new account, not the signed-out one")
    }
}


// Account menu: titles and order in the remarp menu, enable rules by state
var menuChecksDone = false
_ = NSApplication.shared
Task { @MainActor in
    let toolbar = MainToolbar()
    let identifiers = toolbar.toolbarDefaultItemIdentifiers(toolbar.toolbar)
    check(identifiers.contains(.myDecks) && identifiers.contains(.publishDeck),
          "the toolbar exposes the library and publishing")
    let bar = MainMenu.build()
    let fileTitles = bar.items.first { $0.title == "파일" }?.submenu?.items.map(\.title) ?? []
    check(fileTitles.contains("내 발표자료") && !fileTitles.contains("내 발표자료…") && fileTitles.contains("이름 변경…"),
          "파일 has 내 발표자료 (no chooser, so no ellipsis) and 이름 변경… (\(fileTitles))")
    let remarpMenu = bar.items.first?.submenu
    let titles = remarpMenu?.items.map(\.title) ?? []
    let afterSettings = titles.drop { $0 != "AI 설정…" }.prefix(5).map { $0 }
    check(afterSettings.prefix(4) == ["AI 설정…", "플랫폼에 로그인…", "고객 설정…", "로그아웃"],
          "customer settings is available between sign-in and sign-out")
    let identity = remarpMenu?.items.first { $0.action == #selector(DeckActions.accountInfo(_:)) }
    check(identity != nil && afterSettings.count == 5 && afterSettings[4] == identity?.title && identity?.isHidden == true,
          "the signed-in item follows 로그아웃 and starts hidden")
    let claims = IdClaims(sub: "u", name: "Owner", email: "o@example.com", groups: [], exp: Date())
    let signIn = #selector(DeckActions.signIn(_:)), signOut = #selector(DeckActions.signOut(_:))
    let info = #selector(DeckActions.accountInfo(_:))
    check(AccountMenu.isEnabled(signIn, state: .signedOut) && !AccountMenu.isEnabled(signOut, state: .signedOut),
          "signed out enables only sign-in")
    check(!AccountMenu.isEnabled(signIn, state: .signedIn(claims)) && AccountMenu.isEnabled(signOut, state: .signedIn(claims)),
          "signed in enables only sign-out")
    check(!AccountMenu.isEnabled(signIn, state: .signingIn) && !AccountMenu.isEnabled(signOut, state: .signingIn)
          && !AccountMenu.isEnabled(signOut, state: .signingIn, hasStoredSession: true),
          "signing in disables both")
    check(AccountMenu.isEnabled(signOut, state: .signedOut, hasStoredSession: true)
          && AccountMenu.isEnabled(signIn, state: .signedOut, hasStoredSession: true)
          && !AccountMenu.isEnabled(signOut, state: .signedOut, hasStoredSession: false),
          "sign-out is enabled when signed out only while a stored session can be cleared")
    check(AccountMenu.signedInTitle(name: "김민수", email: "a@b.c") == "김민수로 로그인됨"
          && AccountMenu.signedInTitle(name: "홍길동", email: "") == "홍길동으로 로그인됨"
          && AccountMenu.signedInTitle(name: "서울", email: "") == "서울로 로그인됨"
          && AccountMenu.signedInTitle(name: "Alex", email: "") == "Alex로 로그인됨"
          && AccountMenu.signedInTitle(name: "", email: "o@example.com") == "o@example.com로 로그인됨"
          && AccountMenu.signedInTitle(name: "", email: "") == "로그인됨",
          "the signed-in item picks 로 or 으로 by the name's last character")
    check(!AccountMenu.isEnabled(info, state: .signedIn(claims)), "the signed-in item is never enabled")
    check(AccountMenu.signedInName(.signedIn(claims)) == "Owner" && AccountMenu.signedInName(.signedOut) == nil
          && AccountMenu.signedInName(.signingIn) == nil, "the status name shows only when signed in")
    func korean(_ text: String?) -> Bool {
        text?.unicodeScalars.contains { (0xAC00...0xD7A3).contains($0.value) } == true
    }
    let authErrors: [AuthError] = [.denied("access_denied"), .stateMismatch, .malformed, .insecureBaseURL]
    let accountErrors: [AccountError] = [.notSignedIn, .server(500)]
    check(authErrors.allSatisfy { korean($0.errorDescription) } && accountErrors.allSatisfy { korean($0.errorDescription) },
          "every AuthError and AccountError case has a Korean description")
    check(!(AuthError.denied("secret-body").errorDescription ?? "").contains("secret-body"), "a denied error does not echo server text")
    check([AccountMenu.unsavedTitle, AccountMenu.unsavedMessage, AccountMenu.notRevokedTitle, AccountMenu.notRevokedMessage].allSatisfy(korean),
          "the unsaved sign-in and unrevoked sign-out notices are Korean")
    check(korean(AccountMenu.failureMessage(URLError(.notConnectedToInternet)))
          && korean(AccountMenu.failureMessage(NSError(domain: "x", code: 7)))
          && korean(AccountMenu.failureMessage(AuthError.malformed)),
          "the alert message is Korean for URLError, an arbitrary NSError and an AuthError")
    menuChecksDone = true
}

var sessionChecksDone = false
Task { @MainActor in
    await runSessionChecks()
    do { try await checkCustomers() } catch { check(false, "customer API contract failed (\(type(of: error)))") }
    do { try await checkPublishing() } catch { check(false, "publication failed \(error)") }
    do { try await checkPublishFolders() } catch { check(false, "topic folders failed \(error)") }
    do { try await checkPrivatePublish() } catch { check(false, "private publication failed \(error)") }
    do { try await checkWebDrafts() } catch { check(false, "web drafts failed \(error)") }
    do { try await checkCatalogEditor() } catch { check(false, "catalog editor failed \(error)") }
    do { try await checkCatalogTransfers() } catch { check(false, "catalog transfers failed \(error)") }
    checkHomeRecents()
    do { try await checkHomeServerList() } catch { check(false, "home server list failed \(error)") }
    do { try await checkHomeServerRename() } catch { check(false, "home server rename failed \(error)") }
    do { try await checkHomeServerDelete() } catch { check(false, "home server delete failed \(error)") }
    do { try await checkPublishQuality() } catch { check(false, "publish quality failed \(error)") }
    do { try await checkHomeAccountCache() } catch { check(false, "home account cache failed \(error)") }
    do { try await checkStoredLibrary() } catch { check(false, "stored published decks failed \(error)") }
    do { try await checkAccountCacheHooks() } catch { check(false, "account cache hooks failed \(error)") }
    sessionChecksDone = true
}
let sessionDeadline = Date().addingTimeInterval(150)
while !sessionChecksDone && Date() < sessionDeadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
check(sessionChecksDone, "the session checks finish before the timeout")
check(menuChecksDone, "the menu checks ran")

for name in defaultSuites { UserDefaults.standard.removePersistentDomain(forName: name) }
if let saved { UserDefaults.standard.set(saved, forKey: "platformBaseURL") } else { UserDefaults.standard.removeObject(forKey: "platformBaseURL") }
print(failures == 0 ? "AuthCheck: all passed" : "AuthCheck: \(failures) failed")
exit(failures == 0 ? 0 : 1)
