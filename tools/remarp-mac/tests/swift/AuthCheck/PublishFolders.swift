// Public topic folders in the publish browser, against a synthetic platform API (fakes only).
// A topic folder classifies public decks. It never changes an address, an audience or a version.
import AppKit
import Foundation

@MainActor
func checkPublishFolders() async throws {
    let network = FakeTransport(), web = FakeWeb()
    let session = makeSession(network, web, FakeStore())
    let work = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let root = work.appendingPathComponent("public")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: work) }
    try Data("Example".utf8).write(to: root.appendingPathComponent("index.html"))
    let files = try AudienceFile.snapshot(root)

    // A customer and a topic folder deliberately share the name "claude". "common" is a reserved
    // deck path but a valid folder id: folder ids are not deck paths.
    var folderStatus = 200
    var workspaceCanPublish = true
    var folders: [[String: Any]] = [["id": "common", "name": "Common"], ["id": "claude", "name": "Claude"]]
    var decks: [String: [String: Any]] = [
        "intro": ["owned": true, "ownerSub": "u-1", "entry": "index.html", "slug": "intro", "title": "Intro", "headRev": 2, "editable": true],
        "agent": ["slug": "agent", "title": "Agent", "headRev": 3, "editable": true, "folderId": "claude", "folderRevision": 1],
        "vip": ["slug": "vip", "title": "VIP", "headRev": 1, "editable": true, "customer": "claude", "folderId": "claude"],
        "plain": ["owned": true, "ownerSub": "u-1", "entry": "index.html", "slug": "plain", "title": "Plain", "headRev": 1, "editable": true, "customer": "claude"]
    ]
    var readStatus = 200
    var objectPath = "index.html"
    var objectURL = "https://test.s3.amazonaws.com/example.html"
    var objectBytes = Data("Example".utf8)
    var moveStatus = 200
    var legacyRows = false
    var moveApplies = true
    var createFolderStatus = 201
    var createFolderCode: String?
    var createdFolder: [String: Any] = ["id": "topic-0123456789abcdef01234567", "name": "주제 폴더"]
    network.handler = platform { request in
        func json(_ status: Int, _ body: Any) throws -> (Int, Data) { (status, try JSONSerialization.data(withJSONObject: body)) }
        let path = request.url!.path
        if path == "/oauth2/token" { return (200, tokenResponse(exp: Date().timeIntervalSince1970 + 900, refresh: "fake")) }
        let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let method = request.httpMethod ?? "GET"
        switch (method, path) {
        case ("GET", "/api/v1/workspace"):
            // A server without folders never sends folder fields.
            let rows = decks.values.map { legacyRows ? $0.filter { $0.key != "folderId" && $0.key != "folderRevision" } : $0 }
            return try json(200, ["canPublish": workspaceCanPublish, "decks": rows.sorted { "\($0["slug"]!)" < "\($1["slug"]!)" }])
        case ("GET", "/api/v1/decks/plain/files"), ("GET", "/api/v1/decks/intro/files"):
            check(request.url?.query == (path.contains("/intro/") ? "rev=2" : "rev=1"), "the manifest is pinned to the detail revision")
            check(request.value(forHTTPHeaderField: "X-Remarp-Token") != nil, "files use the signed-in account")
            if readStatus != 200 { return (readStatus, Data()) }
            let file: [String: Any] = ["path": objectPath, "size": 7, "sha256": sha256Hex("Example"),
                                       "url": objectURL]
            return try json(200, ["rev": path.contains("/intro/") ? 2 : 1, "files": [file]])
        case ("GET", "/example.html"):
            check(request.value(forHTTPHeaderField: "X-Remarp-Token") == nil, "object downloads omit account headers")
            return (200, objectBytes)
        case ("GET", "/api/v1/customers"):
            return try json(200, ["customers": [["name": "claude"]]])
        case ("GET", "/api/v1/folders"):
            if folderStatus != 200 { return (folderStatus, Data()) }
            return try json(200, ["folders": folders])
        case ("POST", "/api/v1/folders"):
            if createFolderStatus >= 300 {
                return createFolderCode.map { try! json(createFolderStatus, ["error": $0, "code": $0]) } ?? (createFolderStatus, Data())
            }
            if let id = createdFolder["id"] as? String, !folders.contains(where: { $0["id"] as? String == id }) {
                folders.append(createdFolder)
            }
            return try json(createFolderStatus, createdFolder)
        case ("POST", "/api/v1/decks"):
            let slug = body?["slug"] as! String
            var row: [String: Any] = ["slug": slug, "title": body?["title"] ?? slug, "headRev": 0, "editable": true]
            row["customer"] = body?["customer"]
            row["folderId"] = body?["folderId"]
            decks[slug] = row
            return try json(201, row)
        default: break
        }
        let parts = path.split(separator: "/").map(String.init)
        guard parts.count >= 4, parts[0...2] == ["api", "v1", "decks"], var deck = decks[parts[3]] else { throw Unreachable() }
        switch (method, parts.dropFirst(4).first ?? "") {
        case ("GET", ""): return try json(200, deck)
        case ("POST", "uploads"): return try json(200, ["uploads": [[String: Any]]()])
        case ("POST", "versions"):
            let rev = (body?["baseRev"] as? Int ?? -1) + 1
            deck["headRev"] = rev
            decks[parts[3]] = deck
            return try json(201, ["rev": rev, "vid": "v\(rev)"])
        case ("PUT", "folder"):
            if moveStatus != 200 && moveStatus != 503 { return (moveStatus, Data()) }
            let revision = (deck["folderRevision"] as? Int ?? 0) + 1
            if moveApplies {
                deck["folderId"] = body?["folderId"] is NSNull ? nil : body?["folderId"]
                deck["folderRevision"] = revision
                decks[parts[3]] = deck
            }
            if moveStatus == 503 { return try json(503, ["error": "catalog_pending", "code": "catalog_pending"]) }
            return try json(200, ["slug": parts[3], "folderId": deck["folderId"] ?? NSNull(), "folderRevision": revision])
        default: throw Unreachable()
        }
    }
    approve(web)
    try await session.signIn()
    let publisher = try Publisher(session, transport: network, current: { true })
    let mine = try await publisher.ownedDecks()
    check(mine.map(\.slug) == ["intro", "plain"], "only published and owned decks are listed")
    check(mine.filter { $0.matchesLibrarySearch(" CLAUDE ") }.map(\.slug) == ["plain"]
          && mine.filter { $0.matchesLibrarySearch("공개") }.isEmpty
          && mine.filter { $0.matchesLibrarySearch("intro") }.map(\.slug) == ["intro"],
          "library search matches customer, title and address and excludes fixed audience text")
    for deck in mine {
        let download = try await publisher.download(deck, support: work)
        let requests = network.requests(to: "/example.html").count
        let again = try await publisher.download(deck, support: work)
        check(again.root == download.root && network.requests(to: "/example.html").count == requests,
              "an unchanged revision reuses verified bytes without another object GET")
        let edited = Data("Changed".utf8)
        try edited.write(to: download.entry)
        let fresh = try await publisher.download(deck, support: work)
        check(try fresh.root != download.root && Data(contentsOf: download.entry) == edited,
              "same-size local edits survive reopening a published revision")
        let manager = FileManager.default
        try manager.removeItem(at: fresh.entry)
        try manager.createSymbolicLink(at: fresh.entry, withDestinationURL: root.appendingPathComponent("index.html"))
        let safe = try await publisher.download(deck, support: work)
        check(try safe.root != fresh.root && Data(contentsOf: safe.entry) == Data("Example".utf8),
              "a linked file with matching bytes is never reused")
        let reused = try await publisher.download(deck, support: work)
        check(reused.root == safe.root, "the verified copy after an edit is reused")
        try manager.removeItem(at: safe.root)
        check(try Data(contentsOf: download.entry) == edited, "the original remains available for reload")
    }
    let originalPlain = decks["plain"]
    decks["plain"]?["ownerSub"] = "another-user"
    decks["plain"]?["editable"] = false
    decks["plain"]?["owned"] = false
    let readerTarget = try PublishTarget(slug: "plain", customer: "claude")
    let readerRoot = readerTarget.address(sessionBase)
    let readerItem = HomePublication(target: readerTarget, title: "Plain", root: readerRoot,
                                     viewer: readerRoot.appendingPathComponent("index.html"))
    let readerCopy = try await publisher.download(readerItem, support: work)
    check(try Data(contentsOf: readerCopy.entry) == objectBytes, "readers can open local copies without ownership or publishing rights")
    let transfers = network.requests(to: "/example.html").count
    for status in [403, 404] {
        readStatus = status
        do {
            _ = try await publisher.download(readerItem, support: work)
            check(false, "a cached copy still requires a current reader grant")
        } catch AccountError.server(let denied) {
            check(denied == status, "the server denial wins over cached files")
        }
    }
    readStatus = 200
    decks["plain"]?["entry"] = "moved.html"
    let stale = try? await publisher.download(readerItem, support: work)
    check(stale == nil && network.requests(to: "/example.html").count == transfers, "a moved catalog entry stops before object reads")
    try FileManager.default.removeItem(at: readerCopy.root)
    decks["plain"] = originalPlain
    let linkedSupport = work.appendingPathComponent("linked-support")
    try FileManager.default.createDirectory(at: linkedSupport, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: linkedSupport.appendingPathComponent("studio.reactive.presenter"),
                                               withDestinationURL: root)
    if let first = mine.first {
        let linked = try? await publisher.download(first, support: linkedSupport)
        check(linked == nil && !FileManager.default.fileExists(atPath: root.appendingPathComponent("Downloads").path),
              "a linked storage parent refuses downloads before any outside write")
    }
    let publicTarget = try PublishTarget(slug: "intro", customer: nil)
    let scopes = try [
        Publisher.downloadScope(server: sessionBase, subject: "u-1", target: publicTarget, revision: 2),
        Publisher.downloadScope(server: sessionBase, subject: "u-2", target: publicTarget, revision: 2),
        Publisher.downloadScope(server: sessionBase, subject: "u-1", target: publicTarget, revision: 3),
        Publisher.downloadScope(server: URL(string: "https://other.example.com")!, subject: "u-1", target: publicTarget, revision: 2),
        Publisher.downloadScope(server: sessionBase, subject: "u-1", target: PublishTarget(slug: "plain", customer: nil), revision: 2)
    ]
    check(Set(scopes).count == scopes.count, "downloads isolate account, platform, deck and revision")
    if let selected = mine.first(where: { $0.slug == "plain" }) {
        func refused(_ reason: String) async {
            if let unexpected = try? await publisher.download(selected, support: work) {
                try? FileManager.default.removeItem(at: unexpected.root)
                check(false, reason)
            }
        }
        let count = network.requests(to: "/example.html").count
        decks["plain"]?["ownerSub"] = "different"
        await refused("ownership change stops the download")
        decks["plain"]?["ownerSub"] = "u-1"
        decks["plain"]?["headRev"] = 2
        await refused("revision change stops the download")
        decks["plain"]?["headRev"] = 1
        for path in ["../index.html", "/index.html", "a//index.html", "a\\index.html", "a/./index.html"] {
            objectPath = path
            decks["plain"]?["entry"] = path
            await refused("invalid path \(path)")
        }
        objectPath = "index.html"
        decks["plain"]?["entry"] = objectPath
        objectURL = "https://unrelated.example.com/example.html"
        await refused("non-storage URL refused")
        check(network.requests(to: "/example.html").count == count, "invalid metadata sends no object request")
        objectURL = "https://test.s3.amazonaws.com/example.html"
        objectBytes = Data("Changed".utf8)
        await refused("same-length data with the wrong digest is rejected")
        check(network.requests(to: "/example.html").count == count + 1, "digest checked after object GET")
    }
    func bodies(_ path: String) -> [[String: Any]] {
        network.requests(to: path).compactMap { request in
            request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        }
    }
    func writes() -> Int { network.requests.filter { ($0.httpMethod ?? "GET") != "GET" && $0.url?.path.hasPrefix("/api/") == true }.count }
    let savedTopic = try PublishTarget(slug: "agent", customer: nil, folder: "claude")

    // Targets: folder ids belong to public decks only and never enter the address.
    check((try? PublishTarget(slug: "demo", customer: "claude", folder: "claude")) == nil, "a customer deck cannot be filed in a topic folder")
    check((try? PublishTarget(slug: "demo", customer: nil, folder: "Bad_Id")) == nil
          && (try? PublishTarget(slug: "demo", customer: nil, folder: String(repeating: "a", count: 61))) == nil,
          "folder ids outside the server format are refused")
    let filed = try PublishTarget(slug: "demo", customer: nil, folder: "common")
    check(filed.address(sessionBase).absoluteString == "https://platform.example.com/demo/"
          && filed.folderListing(sessionBase)?.absoluteString == "https://platform.example.com/?folder=common",
          "a filed deck keeps its public address and links its folder listing separately")
    check(try PublishTarget(slug: "demo", customer: "claude").folderListing(sessionBase) == nil, "a customer deck has no folder listing")
    let legacy = try JSONDecoder().decode(PublishTarget.self, from: Data(#"{"slug":"agent","customer":null}"#.utf8))
    check(legacy.folder == nil && legacy.customer == nil, "a target saved before topic folders still decodes")
    check(try JSONDecoder().decode(PublishTarget.self, from: JSONEncoder().encode(savedTopic)) == savedTopic, "a saved folder target round-trips")

    // An older server: GET /folders answers 404 and the feature stays hidden.
    folderStatus = 404
    legacyRows = true
    let old = try await publisher.directory()
    legacyRows = false
    check(old.folderLookup == .unsupported && old.folders.isEmpty, "404 hides topic folders")
    var hidden = PublishSelection()
    hidden.refresh(old, previous: savedTopic)
    check(hidden.folder == .all && hidden.selectionNotice != nil && (try? hidden.choice()) == nil,
          "a saved folder target on an older server returns to the root instead of publishing unfiled")
    hidden.navigate(.everyone)
    hidden.slug = "fresh"
    let oldChoice = try hidden.choice()
    check(hidden.title(.everyone) == PublishFolder.everyone.name && oldChoice.folderLabel == nil
          && !oldChoice.scope.contains(PublishChoice.unfiled) && oldChoice.target.folder == nil,
          "an older server keeps the previous public wording and never claims unfiled")
    check(hidden.decks.map(\.slug) == ["agent", "intro"] && hidden.moveDestinations.isEmpty,
          "an older server lists every public deck and offers no classification change")

    // Any other lookup failure: classification is unknown, never assumed.
    folderStatus = 500
    let failed = try await publisher.directory()
    check(failed.folderFailure != nil && !failed.foldersLoaded, "a failed folder lookup is reported")
    var unknown = PublishSelection()
    unknown.refresh(failed, previous: savedTopic)
    check(unknown.folder == .all && (try? unknown.choice()) == nil, "a failed lookup never restores or replaces a folder target")
    unknown.navigate(.everyone)
    unknown.slug = "fresh"
    let unknownChoice = try unknown.choice()
    check(unknownChoice.folderLabel == nil && PublishConfirmation.classification(unknownChoice, baseURL: sessionBase).isEmpty,
          "a failed lookup does not describe the classification")
    unknown.navigate(.topic("claude"))
    check(!unknown.canChooseDeck && (try? unknown.choice()) == nil, "a topic folder cannot be chosen while the lookup failed")

    // A server with folders.
    folderStatus = 200
    let listing = try await publisher.directory()
    check(listing.folders.map(\.id) == ["claude", "common"], "folders sorted by name")
    var browser = PublishSelection()
    browser.refresh(listing, previous: nil)
    browser.query = "CLA"
    check(browser.topicFolders.map(\.id) == ["claude"] && browser.customers == ["claude"], "search finds folders and customers separately")
    browser.navigate(.topic("claude"))
    check(browser.decks.map(\.slug) == ["agent"], "a topic folder lists only its public decks, never a customer's")
    browser.navigate(.customer("claude"))
    check(Set(browser.decks.map(\.slug)) == ["vip", "plain"] && browser.moveDestinations.isEmpty,
          "the customer folder of the same name keeps its decks and offers no move")
    browser.navigate(.everyone)
    check(browser.decks.map(\.slug) == ["intro"] && browser.title(.everyone) == PublishChoice.unfiled, "unfiled public decks")
    browser.navigate(.topic("claude"))
    browser.slug = "fresh"
    let topicChoice = try browser.choice()
    check(topicChoice.target == (try PublishTarget(slug: "fresh", customer: nil, folder: "claude"))
          && topicChoice.scope.contains("전체 공개") && topicChoice.scope.contains("폴더 Claude"),
          "a new deck in a topic folder states the public audience and the folder")
    browser.slug = "agent"
    check((try? browser.choice()) == nil, "an existing path is refused as a new deck")
    browser.slug = "vip"
    check((try? browser.choice()) == nil, "a customer path is refused in a topic folder")
    browser.navigate(.customer("claude"))
    browser.slug = "mine"
    check(try browser.choice().target.folder == nil, "a customer choice carries no folder")
    var restored = PublishSelection()
    restored.refresh(listing, previous: legacy)
    check(restored.folder == .topic("claude") && restored.update?.slug == "agent",
          "a target saved before folders follows the public deck into its folder")
    check(restored.moveDestinations == [.everyone, .topic("common")], "moves go to the other public folders only")
    var vanished = PublishSelection()
    vanished.refresh(listing, previous: try PublishTarget(slug: "agent", customer: nil, folder: "gone"))
    check(vanished.folder == .topic("claude"), "a saved existing deck follows its current folder")
    vanished = PublishSelection()
    vanished.refresh(listing, previous: try PublishTarget(slug: "never", customer: nil, folder: "gone"))
    check(vanished.folder == .all && vanished.selectionNotice != nil && (try? vanished.choice()) == nil,
          "a vanished folder returns to the root")
    check(writes() == 0, "browsing makes no writes")

    // Confirmation wording.
    let draft = try Deck(["id": "local", "generation": "one", "entry": root.appendingPathComponent("index.html").path,
                          "title": "Demo", "editable": true] as [String: Any])
    let alert = PublishConfirmation.confirmation(topicChoice, address: topicChoice.target.address(sessionBase), draft: draft,
                                                 count: files.count, retry: false, baseURL: sessionBase)
    check(alert.messageText.contains("전체 공개") && alert.informativeText.contains("폴더 Claude")
          && alert.informativeText.contains("?folder=claude") && alert.informativeText.contains("주소와 공개 범위"),
          "the confirmation names the public audience, the folder and its listing")
    let update = try restored.choice()
    check(PublishConfirmation.classification(update, baseURL: sessionBase).contains("바꾸지 않습니다"),
          "a republish states that the classification stays")
    check(PublishConfirmation.uncertainMessage(update.target, baseURL: sessionBase, scope: update.scope).contains("폴더 Claude"),
          "an uncertain outcome names the folder")

    // A typed public folder/deck path: one level, reuse by name or id, create only after confirmation.
    var path = PublishSelection()
    path.refresh(listing, previous: nil)
    path.navigate(.everyone)
    path.slug = "claude-code/ch2_bedrock"
    let fresh = try path.choice()
    let bedrockTarget = try PublishTarget(slug: "ch2-bedrock", customer: nil)
    check(fresh.newFolder == "claude-code" && fresh.target == bedrockTarget
          && fresh.typedDeck == "ch2_bedrock" && fresh.scope.contains("폴더 claude-code")
          && fresh.target.address(sessionBase).absoluteString == "https://platform.example.com/ch2-bedrock/",
          "claude-code is a new folder apart from Claude, and the deck part becomes a valid slug")
    let freshAlert = PublishConfirmation.confirmation(fresh, address: fresh.target.address(sessionBase), draft: draft,
                                                      count: files.count, retry: false, baseURL: sessionBase)
    check(freshAlert.messageText.contains("전체 공개") && freshAlert.informativeText.contains("새 주제 폴더 claude-code")
          && freshAlert.informativeText.contains("분류 경로 · 전체 공개 / claude-code / ch2-bedrock (새 폴더)")
          && freshAlert.informativeText.contains("ch2_bedrock → ch2-bedrock"),
          "the confirmation states the new folder, the classification path and the changed deck path")
    for (typed, id) in [(" CLAUDE /talk", "claude"), ("common/talk", "common"), ("Ｃｏｍｍｏｎ/talk", "common")] {
        path.slug = typed
        let reused = try path.choice()
        check(reused.newFolder == nil && reused.target.folder == id && reused.typedDeck == nil,
              "\(typed) reuses the folder that matches by name or id")
    }
    path.slug = "claude-code/한글 ABC #1!"
    let mixed = try path.choice()
    check(mixed.target.slug == "abc-1-6c582d49f14a7d29c4f953b6" && mixed.typedDeck == "한글 ABC #1!",
          "Unicode and punctuation use the same routing key as the web dashboard")
    // Outputs from reactive_presentation@94305b2d platform/lib/dashboard/deck-name.js.
    for (name, expected) in [("가나다", "deck-29205b39ec5e51163b59abe5"),
                             ("#", "deck-334359b90efed75da5f0ada1"),
                             ("\u{FEFF}abc\u{FEFF}", "abc"),
                             (" A _Test+?! ", "a-test-39dec0f5d2effa39860000a3"),
                             ("한국어", "deck-ea3252281bc3bcec5672d33e"),
                             ("Case", "case-15f86e24ed25aed154934fb1"), ("case", "case"),
                             ("?!", "deck-545f940d19fadff4ad456f91"), ("foo_bar", "foo-bar")] {
        path.slug = name.decomposedStringWithCanonicalMapping
        check(try path.choice().target.slug == expected, "dashboard-compatible standalone name: " + name)
    }
    for invalid in [".", "..", "a\\b", "a\nb", String(repeating: "가", count: 257)] {
        check((try? PublishSelection.deckSlug(invalid)) == nil, "invalid deck name refused")
    }
    let blocked = ["a/b/c", "/talk", "claude-code/", "claude-code/intro", "claude-code/vip", "claude-code/claude",
                   "전체/talk", "미분류/talk", "-bad/talk", "claude-code/login"]
    for typed in blocked {
        path.slug = typed
        check((try? path.choice()) == nil, "\(typed) is refused without falling back to another target")
    }
    var noClaudeFolder = listing
    noClaudeFolder.folderLookup = .loaded([PublishDirectory.Folder(id: "common", name: "Common")])
    var collision = PublishSelection()
    collision.refresh(noClaudeFolder, previous: nil)
    collision.navigate(.everyone)
    collision.slug = "Claude/talk"
    check((try? collision.choice()) == nil, "a new folder named like a customer is refused")
    for place in [PublishFolder.topic("claude"), .customer("claude")] {
        path.navigate(place)
        path.slug = "claude-code/talk"
        check((try? path.choice()) == nil, "a folder/deck path outside 전체 공개 is refused")
    }
    for lookup in [old, failed] {
        var plain = PublishSelection()
        plain.refresh(lookup, previous: nil)
        plain.navigate(.everyone)
        plain.slug = "claude-code/talk"
        check((try? plain.choice()) == nil, "a folder/deck path without a folder list never publishes at the root")
    }
    check(writes() == 0, "choosing a folder/deck path writes nothing")
    // The publish flow creates the folder only after confirmation, then files the new deck in it.
    let savedCreated = createdFolder
    createdFolder = ["id": "claude-code", "name": "claude-code"]
    let made = try await publisher.createFolder(fresh.newFolder!)
    check(try await publisher.createFolder(fresh.newFolder!).id == made.id
          && folders.filter({ $0["id"] as? String == "claude-code" }).count == 1,
          "creating the same folder again returns it without a duplicate")
    try await publisher.publish(files, title: "Bedrock", target: try PublishTarget(slug: fresh.target.slug, customer: nil, folder: made.id),
                                revision: nil, stateFile: work.appendingPathComponent("bedrock.json"))
    let bedrock = bodies("/api/v1/decks").last
    check(bedrock?["slug"] as? String == "ch2-bedrock" && bedrock?["folderId"] as? String == "claude-code"
          && bodies("/api/v1/decks/ch2-bedrock/versions").last?["baseRev"] as? Int == 0,
          "the new deck is created in the new folder and commits from revision 0")
    createdFolder = savedCreated
    var after = PublishSelection()
    after.refresh(try await publisher.directory(), previous: nil)
    after.navigate(.everyone)
    after.slug = "claude-code/ch2_bedrock"
    check((try? after.choice()) == nil, "retrying the same path after creation refuses to overwrite the deck")
    after.slug = "claude-code/ch3"
    check(try after.choice().newFolder == nil, "the created folder is reused afterwards")

    // Publishing: version commits never carry folder fields.
    let state = work.appendingPathComponent("state.json")
    try await publisher.publish(files, title: "Fresh", target: topicChoice.target, revision: nil, stateFile: state)
    let created = bodies("/api/v1/decks").last
    check(created?["folderId"] as? String == "claude" && created?.keys.contains("customer") == false,
          "a new public deck is created in the confirmed folder")
    let freshCommit = bodies("/api/v1/decks/fresh/versions").last
    check(freshCommit != nil && freshCommit?.keys.contains("folderId") == false && freshCommit?.keys.contains("folderRevision") == false,
          "the version commit of a new deck carries no folder fields")
    try await publisher.publish(files, title: "Agent", target: update.target, revision: 3,
                                stateFile: work.appendingPathComponent("agent.json"))
    let agentCommit = bodies("/api/v1/decks/agent/versions").last
    check(agentCommit != nil && agentCommit?.keys.contains("folderId") == false && agentCommit?.keys.contains("folderRevision") == false,
          "a republish keeps the classification by omitting both folder fields")
    let customerTarget = try PublishTarget(slug: "client", customer: "claude")
    try await publisher.publish(files, title: "Client", target: customerTarget, revision: nil,
                                stateFile: work.appendingPathComponent("client.json"))
    let customerCreate = bodies("/api/v1/decks").last
    let customerCommit = bodies("/api/v1/decks/client/versions").last
    check(customerCreate?["customer"] as? String == "claude" && customerCreate?.keys.contains("folderId") == false
          && customerCommit?.keys.contains("folderId") == false && customerCommit?.keys.contains("folderRevision") == false,
          "customer requests never carry folder fields")

    // A classification that changed after the choice stops before any upload.
    decks["agent"]?["folderId"] = "common"
    let uploadsBefore = network.requests(to: "/api/v1/decks/agent/uploads").count
    do {
        try await publisher.publish(files, title: "Agent", target: update.target, revision: 4,
                                    stateFile: work.appendingPathComponent("agent.json"))
        check(false, "a moved deck is not republished silently")
    } catch let error as CoreError {
        check(error.localizedDescription.contains("폴더 분류"), "a moved deck asks for a new choice")
    }
    check(network.requests(to: "/api/v1/decks/agent/uploads").count == uploadsBefore, "a moved deck uploads nothing")
    decks["plain"]?["folderId"] = "claude"
    do {
        try await publisher.publish(files, title: "Plain", target: try PublishTarget(slug: "plain", customer: "claude"), revision: 1,
                                    stateFile: work.appendingPathComponent("plain.json"))
        check(false, "a customer deck with a folder is refused")
    } catch is CoreError {}
    check(network.requests(to: "/api/v1/decks/plain/uploads").isEmpty, "a customer deck with a folder uploads nothing")

    // A folder that vanished, or a server that lost the feature, never yields an unfiled deck.
    let createsBefore = network.requests(to: "/api/v1/decks").count
    folders = [["id": "common", "name": "Common"]]
    do {
        try await publisher.publish(files, title: "Late", target: try PublishTarget(slug: "late", customer: nil, folder: "claude"),
                                    revision: nil, stateFile: work.appendingPathComponent("late.json"))
        check(false, "a vanished folder stops creation")
    } catch let error as CoreError {
        check(error.localizedDescription.contains("주제 폴더"), "a vanished folder is named as the cause")
    }
    folderStatus = 404
    do {
        try await publisher.publish(files, title: "Late", target: try PublishTarget(slug: "late", customer: nil, folder: "common"),
                                    revision: nil, stateFile: work.appendingPathComponent("late.json"))
        check(false, "a server without folders stops a filed creation")
    } catch is CoreError {}
    check(network.requests(to: "/api/v1/decks").count == createsBefore, "no deck is created without its folder")
    folderStatus = 200
    folders = [["id": "common", "name": "Common"], ["id": "claude", "name": "Claude"]]

    // Explicit classification changes.
    let intro = listing.decks.first { $0.slug == "intro" }!
    decks["intro"]?["folderRevision"] = NSNull()
    try await publisher.classify(intro, to: "claude")
    let moveIn = bodies("/api/v1/decks/intro/folder").last
    check(moveIn?["folderId"] as? String == "claude" && moveIn?["baseRev"] as? Int == 2 && moveIn?["folderRevision"] as? Int == 0,
          "a move sends the latest head and a null folder revision as 0")
    check(network.requests(to: "/api/v1/decks/intro/folder").last?.httpMethod == "PUT", "a move uses PUT")
    let agentNow = try await publisher.directory().decks.first { $0.slug == "agent" }!
    try await publisher.classify(agentNow, to: nil)
    let moveOut = bodies("/api/v1/decks/agent/folder").last
    check(moveOut?.keys.contains("folderId") == true && moveOut?["folderId"] is NSNull && moveOut?["folderRevision"] as? Int == 1,
          "moving to unfiled sends an explicit JSON null")
    let introNow = try await publisher.directory().decks.first { $0.slug == "intro" }!
    moveStatus = 409
    let putsBefore = network.requests(to: "/api/v1/decks/intro/folder").count
    do {
        try await publisher.classify(introNow, to: "common")
        check(false, "a move conflict is reported")
    } catch let error as CoreError {
        check(error.localizedDescription.contains("새로고침"), "a move conflict asks to reload and choose again")
    }
    check(network.requests(to: "/api/v1/decks/intro/folder").count == putsBefore + 1, "a move conflict is not retried")
    moveStatus = 503
    let delayed = try await publisher.classify(introNow, to: "common")
    check(delayed == .listingDelayed && network.requests(to: "/api/v1/decks/intro/folder").count == putsBefore + 2,
          "catalog_pending after a saved move reads the deck again and reports a late listing without resending")
    let introLate = try await publisher.directory().decks.first { $0.slug == "intro" }!
    moveApplies = false
    do {
        try await publisher.classify(introLate, to: "claude")
        check(false, "an unsaved move behind catalog_pending is reported")
    } catch let error as CoreError {
        check(error.localizedDescription.contains("새로고침"), "an unconfirmed move asks to check before moving again")
    }
    check(network.requests(to: "/api/v1/decks/intro/folder").count == putsBefore + 3, "an unconfirmed move is not resent")
    moveApplies = true
    decks["intro"]?["folderId"] = "claude"
    moveStatus = 200
    do {
        try await publisher.classify(introNow, to: "missing")
        check(false, "a move to an unknown folder is refused")
    } catch is CoreError {}
    check(network.requests(to: "/api/v1/decks/intro/folder").count == putsBefore + 3, "an unknown destination sends no move")
    decks["intro"]?["folderId"] = "common"
    do {
        try await publisher.classify(introNow, to: nil)
        check(false, "a stale move is refused")
    } catch is CoreError {}
    check(network.requests(to: "/api/v1/decks/intro/folder").count == putsBefore + 3, "a stale classification sends no move")
    let unchangedPuts = network.requests(to: "/api/v1/decks/intro/folder").count
    let current = try await publisher.directory().decks.first { $0.slug == "intro" }!
    check(try await publisher.classify(current, to: current.folderId) == .unchanged
          && network.requests(to: "/api/v1/decks/intro/folder").count == unchangedPuts,
          "a move to the current folder sends nothing and is not reported as a move")
    let vip = listing.decks.first { $0.slug == "vip" }!
    do {
        try await publisher.classify(vip, to: "claude")
        check(false, "a customer deck cannot be moved")
    } catch is CoreError {}
    check(network.requests(to: "/api/v1/decks/vip/folder").isEmpty && network.requests(to: "/api/v1/decks/vip").isEmpty,
          "a customer deck move sends nothing")

    // Folder creation: the server issues the id.
    let folder = try await publisher.createFolder("  주제 폴더 ")
    check(folder.id == "topic-0123456789abcdef01234567" && bodies("/api/v1/folders").last?["name"] as? String == "주제 폴더",
          "creation sends the trimmed name and keeps the server id")
    createFolderStatus = 200
    check(try await publisher.createFolder("주제 폴더").id == folder.id, "the same name again is the same folder")
    createFolderStatus = 409
    do {
        _ = try await publisher.createFolder("CLAUDE")
        check(false, "a conflicting name is reported")
    } catch let error as CoreError {
        check(error.localizedDescription.contains("기존 폴더"), "a name conflict points to the existing folder")
    }
    for (code, phrase) in [("folder_limit", "더 만들 수 없습니다"), ("folder_taken", "예약된 이름")] {
        createFolderCode = code
        do {
            _ = try await publisher.createFolder("Claude 2")
            check(false, "a \(code) conflict is reported")
        } catch let error as CoreError {
            check(error.localizedDescription.contains(phrase), "\(code) has its own explanation")
        }
    }
    createFolderCode = nil
    let attempts = network.requests(to: "/api/v1/folders").count
    for invalid in ["   ", String(repeating: "가", count: 61), "두\n줄", "-bad", "미분류", "a/b"] {
        do {
            _ = try await publisher.createFolder(invalid)
            check(false, "an invalid name is refused")
        } catch is CoreError {}
    }
    check(network.requests(to: "/api/v1/folders").count == attempts, "an invalid name sends nothing")
    createFolderStatus = 201
    createdFolder = ["id": "Not Valid", "name": "X"]
    check((try? await publisher.createFolder("X")) == nil, "a malformed folder id from the server is refused")

    // Home uses the same fake server, with only two owned rows. A customer and a public
    // topic share an id, and the customer row carries a misleading folderId.
    folders = [["id": "common", "name": "Common"], ["id": "claude", "name": "Claude"]]
    decks = decks.filter { ["intro", "plain"].contains($0.key) }
    decks["intro"]?["folderId"] = "common"
    decks["plain"]?["folderId"] = "claude"
    let home = HomeServerList()
    home.accountChanged(session.state)
    home.fetch = { try await publisher.ownedLibrary() }
    home.fetchFolders = { try await publisher.folderLookup(forHome: true) }
    workspaceCanPublish = false
    let priorFolderReads = network.requests(to: "/api/v1/folders").count
    await home.load()?.value
    check(home.decks.count == 2 && home.folderLookup == .unsupported
          && network.requests(to: "/api/v1/folders").count == priorFolderReads,
          "an account without publisher or admin access reads owned rows without a folder request")
    workspaceCanPublish = true
    network.pending = nil
    network.holdWhen = { $0.url?.path == "/api/v1/folders" }
    decks["intro"]?["title"] = "Updated Intro"
    let delayedRead = home.load()
    await waitUntil { network.pending != nil }
    check(home.phase == .loaded && home.decks.contains { $0.title == "Updated Intro" } && !home.canOrganize,
          "the current workspace is usable while folders are pending")
    network.holdWhen = nil
    network.pending?.resume()
    await delayedRead?.value
    let visible = home.homeRows(search: "", audience: .all, collapsed: [])
    check(visible.compactMap(\.deck).map(\.slug) == ["intro", "plain"]
          && visible.first { $0.group == .folder(.topic("claude")) }?.badge == "0개"
          && visible.first { $0.group == .folder(.customer("claude")) }?.badge == "1개",
          "Home counts owned decks by audience, including empty topics and a same-name customer")
    check(home.homeRows(search: "Common", audience: .all, collapsed: []).compactMap(\.deck).map(\.slug) == ["intro"]
          && home.homeRows(search: "", audience: .all, collapsed: [.everyone]).compactMap(\.deck).map(\.slug) == ["plain"],
          "folder search and disclosure keep the customer boundary")
    let source = home.decks.first { $0.slug == "intro" }!
    let customer = home.decks.first { $0.slug == "plain" }!
    let requestCount = network.requests.count
    for change in [HomeServerList.FolderChange.move(customer, .everyone), .move(source, .customer("claude")),
                   .move(source, .topic("common")), .move(source, .topic("missing"))] {
        check((try? await home.organize(change, epoch: home.epoch, session: session, transport: network)) == nil,
              "invalid Home destination or source rejected")
    }
    check(network.requests.count == requestCount, "rejected Home moves send nothing")
    for status in [404, 403, 500] {
        folderStatus = status
        await home.load()?.value
        if status == 403 { check(home.folderLookup == .unsupported, "folder access denied falls back quietly") }
        check(home.homeRows(search: "", audience: .all, collapsed: []).count == 2 && !home.canOrganize,
              "folder HTTP \(status) keeps the original list and disables writes")
    }
    folderStatus = 200
    await home.load()?.value
    createdFolder = ["id": "new-topic", "name": "New Topic"]
    _ = try await home.organize(.create("New Topic"), epoch: home.epoch, session: session, transport: network)
    await waitUntil { !home.refreshing }
    check(home.destinations(for: source).contains(.topic("new-topic")), "a new empty topic is available by server id")
    let originalEpoch = home.epoch
    network.holdWhen = { $0.httpMethod == "PUT" }
    network.pending = nil
    let moving = Task {
        try await home.organize(.move(source, .topic("new-topic")), epoch: originalEpoch, session: session, transport: network)
    }
    await waitUntil { network.pending != nil }
    network.holdWhen = nil
    let sent = network.requests.count
    check((try? await home.organize(.move(source, .everyone), epoch: originalEpoch, session: session, transport: network)) == nil
          && network.requests.count == sent, "a second move during a PUT sends nothing")
    network.pending?.resume()
    _ = try await moving.value
    await waitUntil { !home.refreshing }
    let movedRow = home.decks.first { $0.slug == "intro" }!
    check(movedRow.folderId == "new-topic" && movedRow.headRev == source.headRev && movedRow.customer == nil,
          "Home moves classification alone and reloads")
    let staleMove = try? await home.organize(.move(movedRow, .everyone), epoch: originalEpoch, session: session, transport: network)
    check(staleMove == nil, "a confirmation from an earlier read is stale")
    _ = try await home.organize(.move(movedRow, .everyone), epoch: home.epoch, session: session, transport: network)
    await waitUntil { !home.refreshing }
    check(home.decks.first { $0.slug == "intro" }?.folderId == nil, "Home moves back to unfiled")
    network.pending = nil
    network.holdWhen = { $0.url?.path == "/api/v1/folders" }
    let lateFolders = home.load()
    await waitUntil { network.pending != nil }
    home.accountChanged(.signedOut)
    network.holdWhen = nil
    network.pending?.resume()
    await lateFolders?.value
    check(home.decks.isEmpty && home.topics == nil && home.phase == .signedOut, "a late folder list cannot restore a signed-out account")
}
