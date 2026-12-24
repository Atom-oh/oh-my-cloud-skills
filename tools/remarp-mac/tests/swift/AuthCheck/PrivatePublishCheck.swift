// 비공개로 게시 and 공개…, against a synthetic platform API (fakes only). A private deck is created
// private before any file is sent, stays private through later versions, and becomes public only
// through its own confirmed request. A server that would publish it instead receives no file.
import AppKit
import Foundation

@MainActor
func checkPrivatePublish() async throws {
    let network = FakeTransport(), web = FakeWeb()
    let session = makeSession(network, web, FakeStore())
    let work = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let root = work.appendingPathComponent("public")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: work) }
    let page = root.appendingPathComponent("index.html")
    try Data("One".utf8).write(to: page)
    var files = try AudienceFile.snapshot(root)

    // `supported` false is a server from before private decks: it ignores the field.
    var supported = true
    var decks: [String: [String: Any]] = [
        "live": ["slug": "live", "title": "Live", "headRev": 3, "editable": true, "owned": true, "ownerSub": "u-1"]
    ]
    // The statuses of the next releases, in order; `applies` changes the deck before a failing one.
    var releases: [(status: Int, code: String, applies: Bool)] = []
    var detailStatus = 200
    network.handler = platform { request in
        func json(_ status: Int, _ body: Any) throws -> (Int, Data) { (status, try JSONSerialization.data(withJSONObject: body)) }
        let path = request.url!.path, method = request.httpMethod ?? "GET"
        if path == "/oauth2/token" { return (200, tokenResponse(exp: Date().timeIntervalSince1970 + 900, refresh: "fake")) }
        let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        switch (method, path) {
        case ("GET", "/api/v1/workspace"):
            var reply: [String: Any] = ["canPublish": true, "decks": decks.values.sorted { "\($0["slug"]!)" < "\($1["slug"]!)" }]
            if supported { reply["unreleasedDecks"] = true }
            return try json(200, reply)
        case ("GET", "/api/v1/customers"): return try json(200, ["customers": [["name": "acme"]]])
        case ("GET", "/api/v1/folders"): return (404, Data())
        case ("POST", "/api/v1/decks"):
            let slug = body["slug"] as! String
            var row: [String: Any] = ["slug": slug, "title": body["title"]!, "headRev": 0, "editable": true, "owned": true, "ownerSub": "u-1"]
            row["customer"] = body["customer"]
            if supported { row["unreleased"] = body["unreleased"] }
            decks[slug] = row
            return try json(201, row)
        default: break
        }
        let parts = path.split(separator: "/").map(String.init)
        guard parts.count >= 4, parts[0...2] == ["api", "v1", "decks"], var deck = decks[parts[3]] else { return (404, Data()) }
        defer { decks[parts[3]] = deck }
        switch (method, parts.dropFirst(4).first ?? "") {
        case ("GET", ""): return try json(detailStatus, deck)
        case ("PATCH", ""):
            deck["title"] = body["title"]
            return try json(200, deck)
        case ("POST", "uploads"): return try json(200, ["uploads": [[String: Any]]()])
        case ("POST", "versions"):
            if body["unreleased"] != nil, deck["unreleased"] as? Bool != true { return try json(409, ["code": "released"]) }
            let rev = (body["baseRev"] as! Int) + 1
            deck["headRev"] = rev
            return try json(201, ["rev": rev, "vid": "v\(rev)"])
        case ("POST", "release"):
            let next: (status: Int, code: String, applies: Bool) = releases.isEmpty ? (200, "", true) : releases.removeFirst()
            // Without the field, as for a deck that was never private.
            if next.applies { deck["unreleased"] = nil }
            return next.status == 200 ? try json(200, deck) : try json(next.status, ["code": next.code])
        default: throw Unreachable()
        }
    }
    approve(web)
    try await session.signIn()
    let publisher = try Publisher(session, transport: network, current: { true })
    func bodies(_ path: String) -> [[String: Any]] {
        network.requests(to: "/api/v1/" + path).filter { $0.httpMethod == "POST" }.compactMap { request in
            request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        }
    }
    func message(_ work: () async throws -> Void) async -> String? {
        do { try await work(); return nil } catch { return (error as? LocalizedError)?.errorDescription ?? "\(error)" }
    }
    func state(_ name: String) -> URL { work.appendingPathComponent(name + ".json") }

    // The choice: offered for a new deck by a server that supports it, and never for a public deck.
    var listing = try await publisher.directory()
    var selection = PublishSelection()
    selection.refresh(listing, previous: nil)
    selection.navigate(.everyone)
    selection.slug = "secret"
    check(try selection.canKeepPrivate && !selection.choice().isPrivate, "publishing privately is a choice and not the default")
    selection.keepsPrivate = true
    let choice = try selection.choice()
    check(choice.isPrivate && choice.audience.hasPrefix("비공개") && choice.audience.contains(choice.scope),
          "the choice says it is private and names the audience it gets later")
    selection.selectRow(listing.decks.first { $0.slug == "live" })
    check(try !selection.choice().isPrivate && selection.privacyNote.contains("새 덱 경로"),
          "a public deck cannot take a private version, and the sheet points to a new address")
    supported = false
    var old = PublishSelection()
    old.refresh(try await publisher.directory(), previous: nil)
    old.navigate(.everyone)
    old.slug = "secret"
    old.keepsPrivate = true
    check(try !old.canKeepPrivate && !old.choice().isPrivate, "an older server never offers the choice")

    // A server that ignores the field would publish the deck: nothing is uploaded to it.
    let target = choice.target
    let refused = await message {
        try await publisher.publish(files, title: "Secret", target: target, revision: nil, isPrivate: true, stateFile: state("old"))
    }
    check(refused == Publisher.privateUnsupported && bodies("decks").last?["unreleased"] as? Bool == true
          && bodies("decks/secret/uploads").isEmpty && bodies("decks/secret/versions").isEmpty,
          "a deck the server did not create as private gets no file (\(refused ?? "-"))")
    decks["secret"] = nil
    supported = true

    // The confirmation never calls it public.
    let draft = try Deck(["id": "local", "generation": "one", "entry": page.path, "title": "Demo", "editable": true] as [String: Any])
    for chosen in [choice, PublishChoice(target: try PublishTarget(slug: "client", customer: "acme"), existing: nil)] {
        var chosen = chosen
        chosen.isPrivate = true
        let alert = PublishConfirmation.confirmation(chosen, address: chosen.target.address(sessionBase), draft: draft,
                                                     count: 1, retry: false, baseURL: sessionBase)
        let button = (alert.accessoryView as? PublishActions)?.publish.title ?? ""
        check(alert.messageText.hasPrefix("비공개") && button.contains("비공개 게시") && !button.contains("전체 공개")
              && alert.informativeText.contains("공개하기 전까지 열리지 않습니다") && alert.informativeText.contains("공개한 뒤 · " + chosen.target.scope),
              "the confirmation of a private publication says who can open it (\(alert.messageText), \(button))")
    }

    // Create, then a second version: both stay private.
    let first = try await publisher.publish(files, title: "Secret", target: target, revision: nil, isPrivate: true, stateFile: state("secret"))
    check(first == 1 && bodies("decks/secret/versions").last?["unreleased"] as? Bool == true, "the first version is sent as private")
    listing = try await publisher.directory()
    selection = PublishSelection()
    selection.refresh(listing, previous: target)
    let again = try selection.choice()
    check(again.revision == 1 && again.isPrivate, "a private deck stays private when it is published again")
    try Data("Two".utf8).write(to: page)
    files = try AudienceFile.snapshot(root)
    let second = try await publisher.publish(files, title: "Secret", target: target, revision: 1, isPrivate: again.isPrivate, stateFile: state("secret"))
    check(second == 2 && bodies("decks/secret/versions").last?["unreleased"] as? Bool == true, "the next version is sent as private")
    _ = try await publisher.publish(files, title: "Live", target: try PublishTarget(slug: "live", customer: nil), revision: 3, stateFile: state("live"))
    check(bodies("decks/live/versions").last?.keys.contains("unreleased") == false, "an ordinary version carries no private field")

    // Made public elsewhere after the choice: before the upload, and between the upload and the version.
    try Data("Three".utf8).write(to: page)
    files = try AudienceFile.snapshot(root)
    let sent = network.requests(to: "/api/v1/decks/secret/uploads").count
    decks["secret"]?["unreleased"] = false
    let early = await message {
        try await publisher.publish(files, title: "Secret", target: target, revision: 2, isPrivate: true, stateFile: state("secret"))
    }
    check(early == Publisher.privateReleased && network.requests(to: "/api/v1/decks/secret/uploads").count == sent,
          "a deck made public in the meantime gets no private version")
    decks["secret"]?["unreleased"] = true
    let answer = network.handler
    network.handler = { request in
        let reply = try answer(request)
        if request.url?.path.hasSuffix("/uploads") == true { decks["secret"]?["unreleased"] = false }
        return reply
    }
    let late = await message {
        try await publisher.publish(files, title: "Secret", target: target, revision: 2, isPrivate: true, stateFile: state("secret"))
    }
    network.handler = answer
    check(late == Publisher.privateReleased && decks["secret"]?["headRev"] as? Int == 2 && !publisher.outcomeUnknown,
          "a deck made public during the upload refuses the version (\(late ?? "-"))")
    decks["secret"]?["unreleased"] = true

    // The home: a private row, kept through a rename and the account's stored list, then made public.
    let list = HomeServerList()
    list.fetch = { try await Publisher(session, transport: network, current: { true }).ownedLibrary() }
    list.renameThrough(session, transport: network)
    list.releaseThrough(session, transport: network)
    list.accountChanged(session.state)
    await list.load()?.value
    func row() -> PublishDirectory.Deck? { list.decks.first { $0.slug == "secret" } }
    func badge(_ slug: String) -> String? {
        list.homeRows(search: "", audience: .all, collapsed: []).first { $0.deck?.slug == slug }?.badge
    }
    check(badge("secret") == "비공개" && badge("live") == "전체 공개", "the home marks only the private deck")
    let stored = try JSONDecoder().decode([PublishDirectory.Deck].self, from: JSONEncoder().encode(list.decks))
    check(stored == list.decks, "the stored list keeps the private mark")
    let renamed = try await list.rename(row()!, to: "Secret 2")
    check(renamed.deck.unreleased == true && badge("secret") == "비공개", "a rename keeps the private mark")
    await waitUntil { !list.refreshing }

    let shown = row()!
    let explanation = ServerDeckReleasePrompt.explanation(shown, address: target.address(sessionBase))
    check(explanation.contains("https://platform.example.com/secret/") && explanation.contains("누구나 열람")
          && explanation.contains("버전 · 2") && explanation.contains("다시 비공개로 바꿀 수 없습니다"),
          "the confirmation names the audience, the address and the version, and that it is final")
    let savedAnswer = Dialogs.answer
    Dialogs.answer = { _ in false }
    check(!ServerDeckReleasePrompt.confirm(shown, baseURL: sessionBase) && Dialogs.lastDeletion?.title == ServerDeckReleasePrompt.title(shown),
          "making a deck public uses the confirmation whose default is 취소")
    Dialogs.answer = savedAnswer

    func sends() -> Int { bodies("decks/secret/release").count }
    for (status, code, says) in [(409, "stale_base", "새 버전"), (403, "forbidden", "권한"), (403, "taken_down", "중단"), (404, "not_found", "찾을 수 없습니다")] {
        releases = [(status, code, false)]
        let count = sends()
        let text = await message { try await list.release(row()!) }
        await waitUntil { !list.refreshing }
        check(text?.contains(says) == true && sends() == count + 1 && badge("secret") == "비공개",
              "a release refused with \(status) \(code) is explained and not repeated (\(text ?? "-"))")
    }
    releases = [(500, "x", false), (500, "x", false)]
    var count = sends()
    let failed = await message { try await list.release(row()!) }
    await waitUntil { !list.refreshing }
    check(failed == Publisher.releaseUnconfirmed && sends() == count + 2 && badge("secret") == "비공개",
          "a release that failed twice is read back and still private")
    releases = [(503, "catalog_pending", true), (503, "catalog_pending", true)]
    let unsettled = await message { try await list.release(row()!) }
    await waitUntil { !list.refreshing }
    check(unsettled == Publisher.releaseUnsettled && badge("secret") == "전체 공개", "a public deck whose lists are late is reported as public")

    decks["secret"]?["unreleased"] = true
    await list.load()?.value
    releases = [(500, "route_unsettled", true), (409, "stale_base", false)]
    let raced = await message { try await list.release(row()!) }
    await waitUntil { !list.refreshing }
    check(raced == Publisher.releaseUnsettled, "a refused repeat never claims that the deck is still private")

    decks["secret"]?["unreleased"] = true
    await list.load()?.value
    releases = [(500, "x", true), (500, "x", false)]
    detailStatus = 500
    let unread = await message { try await list.release(row()!) }
    detailStatus = 200
    await waitUntil { !list.refreshing }
    check(unread == Publisher.releaseUnconfirmed, "a release that cannot be read back is reported as unconfirmed")

    decks["secret"]?["unreleased"] = true
    await list.load()?.value
    releases = [(500, "route_unsettled", true)]
    count = sends()
    var reloads = 0
    list.onReloadCatalog = { reloads += 1 }
    try await list.release(row()!)
    check(sends() == count + 2 && bodies("decks/secret/release").allSatisfy { $0.count == 1 && $0["baseRev"] as? Int == 2 },
          "a server failure is finished by repeating the same request with the confirmed version")
    check(badge("secret") == "전체 공개" && reloads == 1, "the row is public at once and the catalog is read again")
    await waitUntil { !list.refreshing }
    count = sends()
    let repeated = await message { try await publisher.release(row()!) }
    let stale = await message { try await list.release(shown) }
    check(repeated != nil && stale == HomeServerList.releaseStale && sends() == count, "a public deck and an outdated row send nothing")
}
