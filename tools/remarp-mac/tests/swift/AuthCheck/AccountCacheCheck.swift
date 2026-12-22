// The signed-in account's private home lists on disk (HomeAccountCache), against the synthetic
// platform: a relaunch of the same account shows them once the session is restored, another
// account never sees them, signing out and a grant change remove them, and a refusal from the
// server removes that list. Fakes only; the cache lives in a temporary folder.
import AppKit
import AuthenticationServices
import Foundation

private func accountToken(_ sub: String, groups: [String]) -> Data {
    let object: [String: Any] = [
        "id_token": jwt(["sub": sub, "name": sub, "email": "owner@example.com", "cognito:groups": groups,
                         "exp": Date().timeIntervalSince1970 + 900]),
        "access_token": "access", "expires_in": 3600, "token_type": "Bearer", "refresh_token": "refresh-" + sub,
    ]
    return try! JSONSerialization.data(withJSONObject: object)
}

private func mode(_ url: URL) -> Int? {
    (try? FileManager.default.attributesOfItem(atPath: url.path))?[.posixPermissions] as? Int
}

/// Every file under `folder` is 0600 and every folder 0700, `folder` included.
private func ownerOnly(_ folder: URL) -> Bool {
    guard mode(folder) == 0o700, let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isDirectoryKey]) else { return false }
    var files = 0
    for case let url as URL in walker {
        let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
        guard mode(url) == (isFolder ? 0o700 : 0o600) else { return false }
        if !isFolder { files += 1 }
    }
    return files > 0
}

private func coverImage() -> NSImage {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 16, pixelsHigh: 9, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let image = NSImage(size: NSSize(width: 16, height: 9))
    image.addRepresentation(rep)
    return image
}

@MainActor
func checkHomeAccountCache() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("account-cache-" + UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let network = FakeTransport(), web = FakeWeb(), keychain = FakeStore()
    var sub = "u-1"
    var groups: [String] = []
    var tokenStatus = 200
    var workspaceStatus = 200
    var directoryStatus = 200
    var betaStatus = 200
    let drafts: [[String: Any]] = [
        ["slug": "plan", "title": "내 계획", "updatedAt": "2026-12-20T09:00:00Z", "revision": 3],
        ["slug": "memo", "title": "메모", "updatedAt": "2026-12-19T09:00:00Z", "revision": 1],
    ]
    network.handler = platform { request in
        switch request.url?.path ?? "" {
        case "/oauth2/token":
            guard tokenStatus == 200 else { return (tokenStatus, Data(#"{"error":"invalid_grant"}"#.utf8)) }
            return (200, accountToken(sub, groups: groups))
        case "/catalog.json": return (200, Data("[]".utf8))
        case "/api/v1/workspace":
            guard workspaceStatus == 200 else { return (workspaceStatus, Data()) }
            return (200, try JSONSerialization.data(withJSONObject: ["canPublish": true, "decks": [], "drafts": drafts]))
        case "/api/v1/customers":
            guard directoryStatus == 200 else { return (directoryStatus, Data()) }
            return (200, Data(#"{"customers":[{"name":"acme"},{"name":"beta"}]}"#.utf8))
        case "/api/v1/customers/acme/catalog":
            // A field the cache must not keep rides along with the row.
            return (200, Data(#"[{"slug":"brief","title":"고객 브리핑","entry":"index.html","updatedAt":"2026-12-06T00:00:00Z","owner":"secret-owner@example.com"}]"#.utf8))
        case "/api/v1/customers/beta/catalog":
            guard betaStatus == 200 else { return (betaStatus, Data()) }
            return (200, Data(#"[{"slug":"pitch","title":"베타 제안","entry":"index.html","updatedAt":"2026-12-07T00:00:00Z"}]"#.utf8))
        default: return (200, Data("{}".utf8))
        }
    }
    approve(web)

    /// One app launch: a session over the shared keychain and a list over the shared cache folder.
    @MainActor func launch() -> (AccountSession, HomeServerList) {
        let session = makeSession(network, web, keychain)
        let list = HomeServerList()
        list.accountCache = HomeAccountCache(base: sessionBase, root: root)
        list.fetch = { try await Publisher(session, transport: network, current: { true }).ownedLibrary() }
        // As the app wires it: the window skips a repeated signedOut, the cache does not.
        var shown = AccountSession.State.signedOut
        session.onChange = { [unowned session] state in
            if case .signedOut = shown, case .signedOut = state {} else { list.accountChanged(state) }
            shown = state
            list.accountCache?.sessionChanged(state, hasStoredSession: session.hasStoredSession)
        }
        return (session, list)
    }
    /// The gallery's catalog load: what the customer side learned goes to the account's store.
    @MainActor func browse(_ session: AccountSession, _ list: HomeServerList) async throws {
        let owner = list.account
        _ = try await Publisher(session, transport: network, current: { true }).browseCatalogs(
            allowCustomers: { await list.shouldRequestCustomerCatalog() },
            onCustomers: { event in if list.account == owner { list.store?.apply(event) } }) { _ in }
    }
    let accounts = HomeAccountCache(base: sessionBase, root: root)
    let acmeRow = try HomePublication.decode(Data(#"[{"slug":"brief","title":"고객 브리핑","entry":"index.html","updatedAt":"2026-12-06T00:00:00Z"}]"#.utf8),
                                             customer: "acme", base: sessionBase)[0]
    let betaRow = try HomePublication.decode(Data(#"[{"slug":"pitch","title":"베타 제안","entry":"index.html","updatedAt":"2026-12-07T00:00:00Z"}]"#.utf8),
                                             customer: "beta", base: sessionBase)[0]

    // First launch: nothing stored; the lists are kept once this account's own requests return.
    var (session, list) = launch()
    check(list.store == nil && accounts.accountCount == 0, "signed out, no account store is open")
    try await session.signIn()
    check(list.account == "u-1" && list.store != nil && list.drafts.isEmpty, "a first sign-in opens an empty store")
    await list.load()?.value
    try await browse(session, list)
    let stored = list.store
    check(stored?.drafts()?.map(\.slug) == ["plan", "memo"], "the 내 초안 list is stored after the workspace read")
    check(stored?.customerCatalogs().map(\.name) == ["acme", "beta"]
          && stored?.customerRows("acme")?.map(\.title) == ["고객 브리핑"], "customer catalogs are stored after the catalog read")
    let catalogFiles = (try? FileManager.default.contentsOfDirectory(atPath: stored!.folder.appendingPathComponent("customers").path)) ?? []
    // Each file holds the kept rows (base64 in JSON); read them back as the cache wrote them.
    let kept = catalogFiles.compactMap { name -> [[String: Any]]? in
        guard let data = try? Data(contentsOf: stored!.folder.appendingPathComponent("customers/" + name)),
              let file = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let encoded = file["rows"] as? String, let rows = Data(base64Encoded: encoded) else { return nil }
        return try? JSONSerialization.jsonObject(with: rows) as? [[String: Any]]
    }
    check(kept.count == 2 && kept.allSatisfy { $0.allSatisfy { Set($0.keys).isSubset(of: HomeAccountStore.catalogFields) } }
          && kept.flatMap { $0 }.contains { $0["slug"] as? String == "brief" },
          "a stored catalog keeps only the row fields the home reads")
    check(stored!.covers.store(HomeCover(image: coverImage(), author: nil), for: acmeRow)
          && stored!.covers.store(HomeCover(image: coverImage(), author: nil), for: betaRow) && stored!.covers.count == 2,
          "customer covers are stored in the account's folder")
    check(!stored!.covers.store(HomeCover(image: nil, author: nil, gated: true), for: acmeRow) && stored!.covers.cover(for: acmeRow) == nil,
          "a denied customer cover is removed, never stored")
    _ = stored!.covers.store(HomeCover(image: coverImage(), author: nil), for: acmeRow)
    var publicRow = HomePublication(target: try PublishTarget(slug: "open", customer: nil), title: "open",
                                    root: sessionBase, viewer: sessionBase.appendingPathComponent("open/index.html"))
    publicRow.updatedAt = "2026-12-01T00:00:00Z"
    check(HomeCoverCache.key(acmeRow) == nil && stored!.covers.key(for: publicRow) == nil && HomeCoverCache.key(publicRow) != nil,
          "the shared cache refuses customer rows and an account's cache refuses public rows")
    check(ownerOnly(root.appendingPathComponent("HomeAccounts")), "account folders are 0700 and their files 0600")
    check(!stored!.folder.path.contains("u-1") && stored!.folder == accounts.folder(for: "u-1"),
          "an account folder's name does not carry its sub")

    // A refused customer list goes; a transient failure keeps it.
    betaStatus = 503
    try await browse(session, list)
    check(list.store?.customerRows("beta")?.count == 1, "a transient customer failure keeps that customer's stored list")
    // The refusal applies when it arrives, although the customer listed before it has not answered.
    betaStatus = 403
    network.holdWhen = { $0.url?.path == "/api/v1/customers/acme/catalog" }
    let slowSession = session, slowList = list
    let slow = Task { @MainActor in try await browse(slowSession, slowList) }
    await waitUntil { network.pending != nil && slowList.store?.customerRows("beta") == nil }
    check(network.pending != nil && slowList.store?.customerRows("beta") == nil,
          "a 403 for one customer applies before an earlier, slower customer answers")
    network.holdWhen = nil
    network.pending?.resume()
    network.pending = nil
    try await slow.value
    check(list.store?.customerRows("beta") == nil && list.store?.covers.cover(for: betaRow) == nil
          && list.store?.customerRows("acme")?.count == 1 && list.store?.covers.cover(for: acmeRow)?.image != nil,
          "a 403 for one customer removes that customer's list and covers only")
    betaStatus = 200
    try await browse(session, list)

    // A launch that cannot reach the server shows nothing, and keeps the stored lists while the
    // stored session may still be restored; so does a sign-in cancelled in that state.
    tokenStatus = 503
    (session, list) = launch()
    await session.restore()
    check(list.store == nil && list.drafts.isEmpty && session.hasStoredSession && accounts.accountCount == 1,
          "a transient restore failure shows no private list and keeps the stored ones")
    web.respond = { _ in throw NSError(domain: ASWebAuthenticationSessionErrorDomain, code: ASWebAuthenticationSessionError.Code.canceledLogin.rawValue) }
    try await session.signIn(interactive: true)
    check(list.store == nil && accounts.accountCount == 1, "cancelling a sign-in that started signed out keeps a restorable account's lists")
    approve(web)
    tokenStatus = 200

    // A relaunch of the same account: nothing shows before the restore confirms the account,
    // then the stored lists show before any request of the new launch.
    (session, list) = launch()
    check(list.store == nil && list.drafts.isEmpty, "before the restore, a relaunch shows no private list")
    let workspaceReads = network.requests(to: "/api/v1/workspace").count
    await session.restore()
    check(list.account == "u-1" && list.drafts.map(\.slug) == ["plan", "memo"]
          && network.requests(to: "/api/v1/workspace").count == workspaceReads,
          "a relaunch of the same account shows its stored 내 초안 list before the workspace answers")
    check(list.store?.customerCatalogs().map(\.name) == ["acme", "beta"] && list.store?.covers.cover(for: acmeRow)?.image != nil,
          "a relaunch of the same account reads its stored customer catalogs and covers")

    // A grant change of the same account removes the customer entries and keeps the drafts.
    groups = ["admins"]
    _ = try await session.refresh()
    check(list.account == "u-1" && list.store?.customerCatalogs().isEmpty == true && list.store?.covers.count == 0
          && list.store?.drafts()?.count == 2 && list.drafts.count == 2,
          "a grant change removes the stored customer lists and covers, not the drafts")
    // As the window does after an account change: the workspace first, then the catalogs.
    await list.load()?.value
    try await browse(session, list)
    check(list.store?.customerCatalogs().count == 2, "the new grants' customer lists are stored again")
    // The same change made while the app was closed applies on the next open.
    let reopened = accounts.open("u-1", grants: ["admins", "editors"])
    check(reopened.customerCatalogs().isEmpty && reopened.drafts()?.count == 2, "stored grants that differ remove customer entries on open")
    _ = accounts.open("u-1", grants: ["admins"])
    try await browse(session, list)

    // Refusals of the account's own lists.
    directoryStatus = 403
    try await browse(session, list)
    check(list.store?.customerCatalogs().isEmpty == true, "a 403 for the customer directory removes every stored customer list")
    directoryStatus = 200
    try await browse(session, list)
    for status in [403, 401] {
        workspaceStatus = status
        await list.load()?.value
        check(list.store != nil && list.store?.drafts() == nil, "a \(status) for the workspace removes the stored 내 초안 list")
        workspaceStatus = 200
        await list.load()?.value
        check(list.store?.drafts()?.count == 2, "the workspace list is stored again after a \(status)")
    }

    // Another account on the same Mac never sees the first account's lists, and they leave the disk.
    let first = accounts.folder(for: "u-1")
    sub = "u-2"
    groups = []
    try await session.signIn(interactive: true)
    check(list.account == "u-2" && list.drafts.isEmpty && list.store?.customerCatalogs().isEmpty == true
          && list.store?.covers.cover(for: acmeRow) == nil, "another account starts without the first account's lists")
    check(!FileManager.default.fileExists(atPath: first.path) && accounts.accountCount == 1,
          "signing in as another account removes the first account's folder")
    await list.load()?.value
    check(list.store?.drafts()?.count == 2 && accounts.accountCount == 1, "the second account keeps its own lists")

    // Signing out removes every account of the base.
    _ = await session.signOut()
    check(list.store == nil && list.drafts.isEmpty && accounts.accountCount == 0
          && !FileManager.default.fileExists(atPath: accounts.directory.path), "signing out removes the stored private lists")

    // A relaunch after signing out: nothing to restore and nothing shown.
    (session, list) = launch()
    await session.restore()
    check(list.store == nil && list.drafts.isEmpty && accounts.accountCount == 0, "after a sign-out a relaunch shows no private list")

    // Losing the session after a launch that never reached the server removes the lists as well,
    // although the window already showed the signed-out state.
    for rejected in [false, true] {
        try await session.signIn(interactive: true)
        await list.load()?.value
        tokenStatus = 503
        (session, list) = launch()
        await session.restore()
        check(list.store == nil && accounts.accountCount == 1, "an offline launch keeps the stored private lists")
        if rejected {
            tokenStatus = 400
            _ = try? await session.refresh()
        } else {
            _ = await session.signOut()
        }
        check(accounts.accountCount == 0 && !session.hasStoredSession,
              rejected ? "a session rejected after an offline launch removes the stored private lists"
                       : "signing out after an offline launch removes the stored private lists")
        tokenStatus = 200
    }

    // A list that expired is not shown.
    let aged = accounts.open("u-3", grants: [])
    aged.saveDrafts([PublishDirectory.Draft(slug: "old", title: "오래된 초안", updatedAt: "2026-01-01T00:00:00Z", revision: 1)])
    aged.now = { Date().addingTimeInterval(31 * 86_400) }
    check(aged.drafts() == nil, "a stored list older than 30 days is not shown")
    accounts.removeAll()
}

/// 내 게시본 관리 across a relaunch: the account's own decks and folders show before the workspace
/// answers, follow a rename and a deletion, and leave with a refusal, a grant change or their age.
@MainActor
func checkStoredLibrary() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("account-library-" + UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    typealias Deck = PublishDirectory.Deck
    let accounts = HomeAccountCache(base: sessionBase, root: root)
    let intro = Deck(slug: "intro", customer: nil, title: "소개", headRev: 3, owned: true, editable: true, takenDown: nil,
                     folderId: "claude", folderRevision: 2)
    let plan = Deck(slug: "plan", customer: "acme", title: "고객 계획", headRev: 1, owned: true, editable: true, takenDown: nil)
    let folders = [try PublishDirectory.Folder.parse(["id": "claude", "name": "Claude"])]
    @MainActor func launch(groups: [String] = []) -> HomeServerList {
        let list = HomeServerList()
        list.accountCache = accounts
        list.accountChanged(.signedIn(IdClaims(sub: "u-1", name: "u-1", email: "", groups: groups, exp: Date().addingTimeInterval(3600))))
        return list
    }

    var list = launch()
    check(list.decks.isEmpty && list.store?.library() == nil, "a first launch has no stored published decks")
    list.fetch = { PublishDirectory(canPublish: true, decks: [intro, plan]) }
    list.fetchFolders = { .loaded(folders) }
    await list.load()?.value
    check(list.store?.library()?.decks == [intro, plan] && list.store?.library()?.folders == folders,
          "the published decks and folders are stored after the workspace read")
    check(ownerOnly(root.appendingPathComponent("HomeAccounts")), "the stored deck list is owner-only")

    // A relaunch while the server has not answered, then offline.
    list = launch()
    check(list.decks == [intro, plan] && list.topics == folders && list.phase == .idle && !list.canOrganize,
          "a relaunch shows the stored published decks and folders before the workspace answers")
    check(list.homeRows(search: "", audience: .all, collapsed: []).contains { $0.title == "Claude" }, "stored decks keep their topic folder")
    var answer: CheckedContinuation<PublishDirectory, Error>?
    list.fetch = { try await withCheckedThrowingContinuation { answer = $0 } }
    let first = list.load()
    await waitUntil { answer != nil }
    check(list.phase == .loading && list.refreshing && list.decks == [intro, plan] && !list.canOrganize, "the stored decks stay while the workspace loads")
    answer?.resume(throwing: URLError(.notConnectedToInternet))
    await first?.value
    if case .offline = list.phase {} else { check(false, "offline is reported over stored decks (\(list.phase))") }
    check(list.decks == [intro, plan] && list.store?.library()?.decks.count == 2, "an offline launch keeps the stored published decks")

    // A deletion reaches the stored list even if the read after it fails.
    list.fetch = { throw URLError(.notConnectedToInternet) }
    list.removeDeck = { _, _ in }
    try await list.delete(plan)
    check(list.store?.library()?.decks == [intro], "a deleted deck leaves the stored list at once")

    // A refusal removes the stored list, from the screen as well.
    for status in [401, 403] {
        list.store?.saveLibrary([intro, plan], folders: folders)
        list = launch()
        list.fetch = { throw AccountError.server(status) }
        await list.load()?.value
        check(list.decks.isEmpty && list.topics == nil && list.store?.library() == nil, "a \(status) for the workspace removes the stored published decks")
    }

    // The stored list belongs to one set of groups and expires.
    list.store?.saveLibrary([intro, plan], folders: nil)
    list = launch(groups: ["admins"])
    check(list.decks.isEmpty && list.store?.library() == nil, "a grant change removes the stored published decks")
    list.store?.saveLibrary([intro], folders: nil)
    list.store?.now = { Date().addingTimeInterval(31 * 86_400) }
    check(list.store?.library() == nil, "stored published decks older than 30 days are not shown")
}

/// The app's own wiring removes the stored lists: the real `bindAccount` and `restoreAccount`, with
/// the real window between the session and the list.
@MainActor
func checkAccountCacheHooks() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("account-hooks-" + UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let network = FakeTransport(), web = FakeWeb(), keychain = FakeStore()
    var tokenStatus = 200
    network.handler = platform { request in
        switch request.url?.path ?? "" {
        case "/oauth2/token":
            guard tokenStatus == 200 else { return (tokenStatus, Data(#"{"error":"invalid_grant"}"#.utf8)) }
            return (200, accountToken("u-1", groups: []))
        case "/catalog.json": return (200, Data("[]".utf8))
        case "/api/v1/workspace":
            return (200, Data(#"{"canPublish":false,"decks":[],"drafts":[{"slug":"plan","title":"내 계획","updatedAt":"2026-12-20T09:00:00Z","revision":3}]}"#.utf8))
        default: return (200, Data("{}".utf8))
        }
    }
    approve(web)
    let accounts = HomeAccountCache(base: sessionBase, root: root)
    /// The lists an earlier launch stored for this account, with or without its stored session.
    @MainActor func seed(session stored: Bool) {
        accounts.open("u-1", grants: []).saveDrafts([PublishDirectory.Draft(slug: "plan", title: "내 계획", updatedAt: "2026-12-20T09:00:00Z", revision: 3)])
        keychain.items = stored ? [sessionHost: "stored"] : [:]
    }
    @MainActor func launch() -> (main: MainWindowController, session: AccountSession, delegate: AppDelegate) {
        let session = makeSession(network, web, keychain)
        let main = MainWindowController(rememberLayout: false)
        let delegate = AppDelegate()
        delegate.attach(ImportController(main: main, downloadSupport: root.appendingPathComponent("support", isDirectory: true)))
        delegate.bindAccount(main, session: session, network: network)
        main.sidebar.gallery.render = { _ in HomeCover(image: nil, author: nil, retryable: true) }
        main.serverList.accountCache = HomeAccountCache(base: sessionBase, root: root)
        return (main, session, delegate)
    }

    // An ordinary sign-in and sign-out.
    var app = launch()
    try await app.session.signIn()
    await waitUntil { accounts.accountCount == 1 && app.main.serverList.store?.drafts()?.count == 1 }
    check(app.main.serverList.store?.drafts()?.count == 1, "the app stores the signed-in account's 내 초안 list")
    _ = await app.session.signOut()
    check(app.main.serverList.store == nil && accounts.accountCount == 0, "signing out in the app removes the stored private lists")

    // A launch that cannot reach the server, then a sign-out. The window sees signedOut twice.
    seed(session: true)
    tokenStatus = 503
    app = launch()
    await app.delegate.restoreAccount(app.session, accounts: accounts)
    check(app.main.serverList.store == nil && app.session.hasStoredSession && accounts.accountCount == 1, "an offline launch of the app keeps the stored private lists")
    _ = await app.session.signOut()
    check(accounts.accountCount == 0, "signing out in the app after an offline launch removes the stored private lists")

    // A restored session that the server later rejects.
    seed(session: true)
    tokenStatus = 200
    app = launch()
    await app.delegate.restoreAccount(app.session, accounts: accounts)
    check(app.main.serverList.account == "u-1" && app.main.serverList.store != nil && accounts.accountCount == 1, "the app's launch restore opens the stored private lists")
    tokenStatus = 400
    _ = try? await app.session.refresh()
    check(app.main.serverList.store == nil && accounts.accountCount == 0, "a rejected session in the app removes the stored private lists")

    // Lists on disk, but no session to restore: the session reports nothing, the launch settles it.
    seed(session: false)
    tokenStatus = 200
    app = launch()
    check(accounts.accountCount == 1, "the stored private lists are on disk before the launch restore")
    await app.delegate.restoreAccount(app.session, accounts: accounts)
    check(app.main.serverList.store == nil && accounts.accountCount == 0, "a launch with no session to restore removes the stored private lists")
    withExtendedLifetime(app.delegate) {}
}
