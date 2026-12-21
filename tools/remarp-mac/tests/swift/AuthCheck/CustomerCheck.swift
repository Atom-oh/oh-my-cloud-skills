import AppKit

@MainActor
func checkCustomers() async throws {
    let network = FakeTransport(), web = FakeWeb()
    let session = makeSession(network, web, FakeStore())
    let generated = UUID().uuidString
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    check(CustomerClipboard.copy(generated, to: board), "explicit password copy")
    CustomerClipboard.clear(board)
    check(board.string(forType: .string) == nil, "clear an unchanged copy")
    check(CustomerClipboard.copy(generated, to: board), "copy again")
    board.clearContents()
    board.setString("next", forType: .string)
    CustomerClipboard.clear(board)
    check(board.string(forType: .string) == "next", "preserve a subsequent copy")
    var admin = false
    var status = 200
    var code = ""
    var legacy = false
    var allowed = true
    var create = false
    var expectedInput: String?
    var stored = generated
    var includePassword = true
    var oldServer = false
    network.handler = platform { request in
        if request.url?.path == "/oauth2/token" {
            return (200, tokenResponse(exp: Date().timeIntervalSince1970 + 900,
                                       refresh: "fake", groups: admin ? ["admins"] : []))
        }
        check(request.value(forHTTPHeaderField: "X-Remarp-Token")?.isEmpty == false, "authenticated customer API")
        let response: [String: Any]
        switch request.url?.path {
        case "/api/v1/customers":
            if oldServer {
                return (200, Data(#"{"customers":[{"name":"legacy"},{"name":"legacy"},{"name":"bad/path"}]}"#.utf8))
            }
            response = ["canViewPasswords": allowed, "customers": [["name": "acme", "decks": 2, "password": "stored"],
                                      ["name": "old", "decks": 1, "password": "reset_required"],
                                      ["name": "unset", "decks": 0]]]
        case "/api/v1/customers/acme/password":
            if !allowed { return (403, Data(#"{"code":"password_view_denied"}"#.utf8)) }
            response = legacy ? ["customer": "acme", "status": "reset_required", "reason": "out_of_sync"]
                : ["customer": "acme", "status": "available", "password": stored, "updatedAt": "2026-01-01T00:00:00Z"]
        case "/api/v1/admin/customers/acme":
            let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]
            check(request.httpMethod == "PUT" && body?.count == (create ? 2 : 1), "customer write shape")
            check(create ? body?["create"] as? Bool == true : body?["create"] == nil, "create-only flag")
            var result: [String: Any] = ["customer": "acme", "created": create, "code": code,
                                         "warnings": ["logo_not_cleared", "catalog_not_published"]]
            if let expectedInput {
                guard let submitted = body?["password"] as? String else { throw Unreachable() }
                check(submitted.utf8.elementsEqual(expectedInput.utf8), "manual input preserved")
                if status == 200 { stored = submitted }
            } else {
                check(body?["generate"] as? Bool == true, "server generation requested")
                result["generated"] = true
                if includePassword { result["password"] = generated }
            }
            response = result
        default: throw Unreachable()
        }
        return (status, try JSONSerialization.data(withJSONObject: response))
    }
    approve(web)
    try await session.signIn()
    let reader = try Publisher(session, transport: network, current: { true })
    oldServer = true
    let old = try await reader.customerList()
    check(!old.supportsPasswords && old.customers.map(\.name) == ["legacy"] && old.customers.first?.decks == nil,
          "legacy name-only list uses dashboard and skips invalid or repeated paths")
    oldServer = false
    let listing = try await reader.customerList()
    check(listing.supportsPasswords, "password support detected")
    let rows = listing.customers
    check(rows.map(\.password) == ["stored", "reset_required", nil] && rows.first?.decks == 2, "three password states")
    check(Customer.issue("acme", in: rows) != nil && Customer.issue("ACME", in: rows)?.contains("/acme") == true &&
          Customer.issue("한글", in: rows) != nil && Customer.issue("admin", in: rows) != nil &&
          Customer.issue("a-1", in: rows) == nil, "path validation")
    var panel = CustomerPasswordPanel()
    let read = try await reader.customerPassword("acme")
    check(read.value == generated, "ordinary account reads server password")
    panel.show(read, generated: false, denied: false)
    panel.dismissIfRecoverable()
    check(panel.result == nil, "normal reads expire")
    panel.show(read, generated: false, denied: true)
    check(panel.result == nil, "denial suppresses reads")
    legacy = true
    check(try await reader.customerPassword("acme").value == nil, "out of sync requires reset")
    do {
        _ = try await reader.setPassword("acme", create: false, choice: .generate)
        check(false, "non-admin write rejected")
    } catch AccountError.server(403) {}
    allowed = false
    check(try await reader.customerList().canViewPasswords == false, "list exposes view denial")
    do {
        _ = try await reader.customerPassword("acme")
        check(false, "password denied")
    } catch AccountError.server(403) {
        check(reader.lastErrorCode == "password_view_denied", "permission changed after list")
    }
    allowed = true
    admin = true
    let manager = makeSession(network, web, FakeStore())
    try await manager.signIn()
    let writer = try Publisher(manager, transport: network, current: { true })
    legacy = false
    let seed = String(generated.prefix(6))
    let minimum = " " + seed + "e\u{301} "
    let maximum = String(repeating: generated, count: 4).prefix(128)
    check(CustomerPasswordChoice.issue(" " + seed + "x ") != nil, "trim before counting minimum")
    check(CustomerPasswordChoice.issue(minimum) == nil, "minimum counts Unicode scalars")
    check(CustomerPasswordChoice.issue(String(maximum) + " ") != nil, "maximum includes whitespace")
    for (adding, input) in [(true, minimum), (false, String(maximum))] {
        create = adding
        expectedInput = input
        let reply = try await writer.setPassword("acme", create: adding, choice: .manual(input))
        check(reply.value == nil && !reply.storageFailed && reply.warningText != nil, "manual save without echo")
        let fetched = try await reader.customerPassword("acme")
        check(fetched.value?.utf8.elementsEqual(input.utf8) == true, "read back saved password from server")
    }
    for reason in ["weak_password", "password_too_long"] {
        status = 400
        code = reason
        do {
            _ = try await writer.setPassword("acme", create: false, choice: .manual(String(maximum)))
            check(false, "reject invalid manual password")
        } catch AccountError.server(400) {
            check(writer.lastErrorCode == reason && CustomerPasswordChoice.message(for: writer.lastErrorCode) != nil,
                  "manual error message")
        }
    }
    status = 503
    code = "password_not_stored"
    let unstored = try await writer.setPassword("acme", create: false, choice: .manual(String(maximum)))
    check(unstored.storageFailed && unstored.value == nil, "manual partial success without echo")
    status = 200
    code = ""
    expectedInput = nil
    create = true
    check(try await writer.setPassword("acme", create: true, choice: .generate).value == generated, "generated on create")
    create = false
    allowed = false
    let denied = try await writer.customerList()
    let reset = try await writer.setPassword("acme", create: false, choice: .generate)
    panel.show(reset, generated: true, denied: denied.canViewPasswords == false)
    panel.denyViewing()
    panel.dismissIfRecoverable()
    check(panel.requiresConfirmation && !panel.visible && panel.result?.value == generated,
          "denied admin keeps masked generated value until acknowledged")
    check(reset.warningText?.contains("로고 삭제") == true && reset.warningText?.contains("목록 게시") == true,
          "write warnings are actionable")
    panel = CustomerPasswordPanel()
    status = 503
    code = "password_not_stored"
    let partial = try await writer.setPassword("acme", create: false, choice: .generate)
    check(partial.storageFailed && partial.value == generated, "partial write permits recovery")
    panel.show(partial, generated: true, denied: false)
    panel.dismissIfRecoverable()
    panel.denyViewing()
    check(panel.requiresConfirmation && panel.result?.storageFailed == true && partial.warningText != nil,
          "unrecoverable response survives dismissal and list denial")
    includePassword = false
    let missing = try await writer.setPassword("acme", create: false, choice: .generate)
    check(missing.storageFailed && missing.value == nil, "storage failure without generated value")
    for (http, reason) in [(400, "reserved"), (409, "customer_exists"), (409, "deck_route"), (409, "route_taken"), (403, "forbidden")] {
        status = http
        code = reason
        do {
            _ = try await writer.setPassword("acme", create: false, choice: .generate)
            check(false, "write failure rejected")
        } catch AccountError.server(let value) {
            check(value == http && writer.lastErrorCode == reason, "customer write error code")
        }
    }
}
