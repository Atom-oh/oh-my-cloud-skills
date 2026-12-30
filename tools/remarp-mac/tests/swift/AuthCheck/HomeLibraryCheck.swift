// The home: recent rows and the signed-in user's server decks, against a synthetic platform API
// (fakes only). A list belongs to one account; signing out or switching clears it at once and a
// reply to an earlier request is dropped.
import AppKit
import SwiftUI
import Foundation

private func homeToken(_ sub: String, life: TimeInterval = 900) -> Data {
    let object: [String: Any] = [
        "id_token": jwt(["sub": sub, "name": sub == "u-1" ? "Owner" : "Other", "email": "owner@example.com",
                         "exp": Date().timeIntervalSince1970 + life]),
        "access_token": "access", "expires_in": 3600, "token_type": "Bearer", "refresh_token": "refresh-" + sub,
    ]
    return try! JSONSerialization.data(withJSONObject: object)
}

@MainActor
func checkHomeRecents() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Seoul")!
    let items = [
        RecentItem(id: String(repeating: "a", count: 32), title: "작업본 하나", touched: now),
        RecentItem(id: "url:https://example.com/deck/", title: "🌐 웹 덱", touched: now.addingTimeInterval(-86_400)),
        RecentItem(id: String(repeating: "b", count: 32), title: "작업본 둘", touched: now.addingTimeInterval(-40 * 86_400)),
    ]
    let recents = HomeRecents(items)
    check(recents.rows(.all).count == 3 && recents.rows(.copies).map(\.title) == ["작업본 하나", "작업본 둘"]
          && recents.rows(.links).map(\.id) == ["url:https://example.com/deck/"],
          "the home splits recent rows into working copies and addresses")
    check(HomeRecents.title(items[1]) == "웹 덱" && HomeRecents.title(items[0]) == "작업본 하나",
          "an address row drops the menu's globe")
    check(HomeRecents.address(items[1]) == "https://example.com/deck/" && HomeRecents.address(items[0]) == nil,
          "only an address row has an address")
    check(HomeRecents.kind(items[0]) == "작업본" && HomeRecents.kind(items[1]) == "URL", "rows are labelled by kind")
    let named = RecentItem(id: String(repeating: "c", count: 32), title: "고객 발표", touched: now, sourceTitle: "deck.md",
                           origin: "/Users/me/Talks/deck.md")
    check(HomeRecents.copyDetail(named, when: "오늘 14:05") == "원본 deck.md · 오늘 14:05"
          && HomeRecents.copyDetail(items[0], when: "오늘 14:05") == "오늘 14:05",
          "a renamed copy's row names its original file; an unnamed one shows only the time")
    let page = RecentItem(id: String(repeating: "d", count: 32), title: "분기 보고", touched: now, sourceTitle: "분기 보고",
                          origin: "/Users/me/Site/index.html")
    check(HomeRecents.copyDetail(page, when: "오늘 14:05") == "오늘 14:05",
          "an unnamed page whose title is its <title> shows only the time, not its file")
    let today = HomeRecents.when(now, now: now, calendar: calendar)
    let yesterday = HomeRecents.when(items[1].touched, now: now, calendar: calendar)
    let earlier = HomeRecents.when(items[2].touched, now: now, calendar: calendar)
    check(today.hasPrefix("오늘 ") && yesterday.hasPrefix("어제 ") && earlier.contains("월") && earlier.contains("일"),
          "recent times read 오늘, 어제 or a date (\(today), \(yesterday), \(earlier))")
    check(HomeRecents.Filter.allCases.map(\.title) == ["모두", "작업본", "URL"]
          && HomeAudience.allCases.map(\.title) == ["모두", "전체 공개", "고객 전용", "비공개"],
          "the home's filters are in Korean")

    // Shortcuts keep hashes only and resolve against the catalog in hand.
    let catalog = try! HomePublication.decode(Data(#"[{"slug":"one","title":"One","entry":"index.html"},{"slug":"two","title":"Two","entry":"index.html"}]"#.utf8),
                                              customer: "acme", base: URL(string: "https://fixture.example.test/")!)
    let ids = catalog.map(HomeShortcuts.id)
    var shortcuts = HomeShortcuts()
    for id in ["a", "b", "c", "d", "e", ids[1], ids[0], ids[1]] { shortcuts.presented(id) }
    check(shortcuts.recent == [ids[1], ids[0], "e", "d", "c"], "recent presentations are newest first, without repeats, five at most")
    shortcuts.toggleFavorite(ids[1])
    check(shortcuts.rows(in: catalog).favorites == [catalog[1]] && shortcuts.rows(in: catalog).recent == [catalog[0]],
          "a favorite is not repeated under the recent ones")
    check(shortcuts.rows(in: []).favorites.isEmpty && shortcuts.rows(in: []).recent.isEmpty,
          "a shortcut shows nothing the catalog does not list")
    let defaults = freshDefaults()
    shortcuts.save(defaults, scope: "me")
    check(HomeShortcuts.load(defaults, scope: "me") == shortcuts && HomeShortcuts.load(defaults, scope: "other") == HomeShortcuts(),
          "shortcuts are kept for each account")
    check(!(defaults.stringArray(forKey: "galleryFavorites.me") ?? []).contains { $0.contains("acme") },
          "stored shortcuts hold no address or customer name")
    shortcuts.toggleFavorite(ids[1])
    check(shortcuts.favorites.isEmpty, "a second toggle removes the favorite")
}

@MainActor
func checkHomeServerList() async throws {
    try await checkCustomerGrantRefresh()
    let network = FakeTransport(), web = FakeWeb()
    let session = makeSession(network, web, FakeStore())
    var sub = "u-1"
    var customerStatus = 403
    var singleCustomer = false
    var workspace: [[String: Any]] = [
        ["owned": true, "slug": "intro", "title": "소개", "headRev": 2, "editable": true],
        ["owned": true, "slug": "plan", "title": "고객 계획", "headRev": 1, "editable": true, "customer": "acme"],
        ["owned": false, "slug": "other", "title": "남의 덱", "headRev": 1, "editable": true],
        ["owned": true, "slug": "gone", "title": "중단", "headRev": 1, "editable": true, "takenDown": true],
        ["owned": true, "slug": "draft", "title": "빈 덱", "headRev": 0, "editable": true],
    ]
    network.handler = platform { request in
        switch request.url?.path ?? "" {
        case "/oauth2/token": return (200, homeToken(sub))
        case "/catalog.json":
            check(request.value(forHTTPHeaderField: "X-Remarp-Token") == nil, "public catalog gets no account token")
            return (200, Data(#"[{"slug":"shared","title":"Read only","entry":"part/첫 장.html"},{"slug":"bad","title":"Bad","entry":"../outside.html"},{"slug":"gone","title":"Gone","entry":"index.html","takenDown":true}]"#.utf8))
        case "/api/v1/customers":
            if singleCustomer && customerStatus == 200 { return (200, Data(#"{"customers":[{"name":"acme"}]}"#.utf8)) }
            return customerStatus == 200 ? (200, Data(#"{"customers":[{"name":"acme"},{"name":"other"}]}"#.utf8)) : (customerStatus, Data())
        case "/api/v1/customers/acme/catalog":
            check(request.value(forHTTPHeaderField: "X-Remarp-Token") != nil, "customer catalog requires the API token")
            return (200, Data(#"[{"slug":"shared","title":"Private","entry":"index.html"},{"slug":"mismatch","title":"Mismatch","entry":"index.html","customer":"other"}]"#.utf8))
        case "/api/v1/customers/other/catalog": return (403, Data())
        case "/api/v1/workspace":
            return (200, try JSONSerialization.data(withJSONObject: ["canPublish": true, "decks": workspace]))
        default: return (200, Data("{}".utf8))
        }
    }
    approve(web)
    let list = HomeServerList()
    var changes = 0
    list.onChange = { changes += 1 }
    list.fetch = { try await Publisher(session, transport: network, current: { true }).ownedLibrary() }
    session.onChange = { state in list.accountChanged(state) }

    // Signed out: nothing to show and nothing is asked.
    check(list.phase == .signedOut && list.load() == nil && network.requests(to: "/api/v1/workspace").isEmpty,
          "signed out, the home asks the platform for nothing")

    try await session.signIn()
    check(list.account == "u-1" && list.phase == .idle, "signing in gives the list to that account")
    // A library request that the window overtook says so, not that a publish stopped.
    let overtaken = try Publisher(session, transport: network, stale: ImportController.libraryChanged, current: { false })
    do {
        _ = try await overtaken.ownedDecks()
        check(false, "an overtaken library request stops")
    } catch {
        check(error.localizedDescription == ImportController.libraryChanged && !error.localizedDescription.contains("게시를 멈췄습니다"),
              "an overtaken library request names the library, not publishing (\(error.localizedDescription))")
    }
    await list.load()?.value
    check(list.phase == .loaded && list.decks.map(\.slug) == ["plan", "intro"],
          "the list holds the user's own available decks, public and customer-only (\(list.decks.map(\.slug)))")
    check(list.rows(search: "", audience: .customer).map(\.slug) == ["plan"]
          && list.rows(search: "", audience: .everyone).map(\.slug) == ["intro"]
          && list.rows(search: "acme", audience: .all).map(\.slug) == ["plan"]
          && list.rows(search: "없는 이름", audience: .all).isEmpty,
          "the audience filter and the search narrow the rows")
    check(HomeAudience.label(list.decks[0]) == "고객 전용 · acme" && HomeAudience.label(list.decks[1]) == "전체 공개",
          "rows name their audience")

    let viewer = try Publisher(session, transport: network, current: { true })
    var visible: [HomePublication] = []
    let publicOnly = try await viewer.browseCatalogs { visible += $0 }
    check(publicOnly && visible.map(\.title) == ["Read only"] && visible.first?.viewer.path == "/shared/part/첫 장.html"
          && network.requests(to: "/api/v1/customers/acme/catalog").isEmpty,
          "a viewer gets the public catalog even without customer access, including non-workspace rows")
    customerStatus = 503
    visible = []
    let partial = try await viewer.browseCatalogs { visible += $0 }
    check(!partial && visible.map(\.title) == ["Read only"], "an unavailable customer directory leaves a partial public catalog")
    customerStatus = 200
    visible = []
    let complete = try await viewer.browseCatalogs { visible += $0 }
    check(!complete && visible.map(\.title) == ["Read only", "Private"]
          && visible.last?.viewer.path == "/acme/shared/index.html" && list.decks.count == 2,
          "partial access keeps public and customer viewer paths distinct and management owner-only")

    // Customer catalogs overlap, at most four at a time, and still arrive in directory order even
    // when the first customer answers last.
    let names = (1...6).map { "c\($0)" }
    let serial = network.handler
    network.handler = { request in
        let path = request.url?.path ?? ""
        if path == "/api/v1/customers" {
            return (200, try JSONSerialization.data(withJSONObject: ["customers": names.map { ["name": $0] }]))
        }
        if let name = names.first(where: { path == "/api/v1/customers/\($0)/catalog" }) {
            return (200, Data(#"[{"slug":"deck","title":"\#(name)","entry":"index.html"}]"#.utf8))
        }
        return try serial(request)
    }
    network.delay = { request in
        let path = request.url?.path ?? ""
        guard let index = names.firstIndex(where: { path == "/api/v1/customers/\($0)/catalog" }) else { return 0 }
        return UInt64(names.count - index) * 60_000_000
    }
    network.resetFlight()
    visible = []
    var batches: [[String]] = []
    let parallel = try await viewer.browseCatalogs { batch in
        visible += batch
        batches.append(batch.map(\.title))
    }
    check(parallel && visible.map(\.title) == ["Read only"] + names && batches.count == 7,
          "concurrent customer catalogs keep the directory order (\(batches))")
    check(network.maxInFlight == Publisher.customerCatalogConcurrency,
          "customer catalogs overlap up to the concurrency limit (\(network.maxInFlight))")
    network.handler = serial
    network.delay = nil

    // A token refresh reports the same account again: the rows stay and nothing reloads.
    let asked = network.requests(to: "/api/v1/workspace").count
    check(!list.accountChanged(session.state) && list.decks.count == 2 && network.requests(to: "/api/v1/workspace").count == asked,
          "the same account again keeps the rows without a request")

    // Signing out while a request is out: the rows go at once and the late reply is dropped.
    network.holdWhen = { $0.url?.path == "/api/v1/workspace" }
    network.pending = nil
    let late = list.load()
    await waitUntil { network.pending != nil }
    check(list.refreshing && list.decks.count == 2, "rows stay while the same account reloads")
    network.holdWhen = nil
    _ = await session.signOut()
    check(list.phase == .signedOut && list.decks.isEmpty && list.account == nil,
          "signing out clears the server list at once")
    network.pending?.resume()
    await late?.value
    check(list.decks.isEmpty && list.phase == .signedOut, "a reply that arrives after signing out is ignored")

    // Switching accounts: a reply for the first account never shows under the second.
    try await session.signIn()
    await list.load()?.value
    check(list.decks.count == 2, "the first account's list loads again")
    network.holdWhen = { $0.url?.path == "/api/v1/workspace" }
    network.pending = nil
    let stale = list.load()
    await waitUntil { network.pending != nil }
    network.holdWhen = nil
    sub = "u-2"
    workspace = [["owned": true, "slug": "second", "title": "두 번째 계정", "headRev": 1, "editable": true]]
    try await session.signIn(interactive: true)
    check(list.account == "u-2" && list.decks.isEmpty, "another account starts with an empty list")
    network.pending?.resume()
    await stale?.value
    check(list.decks.isEmpty && list.account == "u-2", "the first account's late reply is dropped")
    await list.load()?.value
    check(list.decks.map(\.slug) == ["second"], "the second account's own decks load")

    // An empty list, and failures that keep the rows of the same account.
    workspace = []
    await list.load()?.value
    check(list.phase == .loaded && list.decks.isEmpty, "an account with no published deck has an empty list")
    workspace = [["owned": true, "slug": "second", "title": "두 번째 계정", "headRev": 1, "editable": true]]
    await list.load()?.value
    let working = list.fetch
    list.fetch = { throw URLError(.notConnectedToInternet) }
    await list.load()?.value
    if case .offline(let text) = list.phase {
        check(text.contains("인터넷") && list.decks.count == 1, "offline is reported and the earlier rows stay")
    } else {
        check(false, "offline is reported (\(list.phase))")
    }
    list.fetch = { throw AccountError.server(500) }
    await list.load()?.value
    check(list.phase == .failed("서버가 목록을 보내지 못했습니다 (HTTP 500). 잠시 후 새로고침하세요."),
          "a server failure is described in Korean")
    let reader = try Publisher(session, transport: network, current: { true })
    singleCustomer = true
    visible = []
    let independent = try await reader.browseCatalogs(allowCustomers: { await list.shouldRequestCustomerCatalog() }) {
        visible += $0
    }
    check(independent && visible.map(\.title) == ["Read only", "Private"],
          "workspace failure leaves the separately authorized customer catalog complete")
    customerStatus = 403
    visible = []
    let denied = try await reader.browseCatalogs(allowCustomers: { await list.shouldRequestCustomerCatalog() }) {
        visible += $0
    }
    check(denied && visible.map(\.title) == ["Read only"], "customer denial after workspace failure stays public only")
    list.fetch = working

    // Two requests: only the last one's reply is used.
    var gates: [CheckedContinuation<Void, Never>] = []
    var replies = [[PublishDirectory.Deck]]()
    let first = PublishDirectory.Deck(slug: "first", customer: nil, title: "첫 응답", headRev: 1, owned: true, editable: true, takenDown: nil)
    let second = PublishDirectory.Deck(slug: "last", customer: nil, title: "마지막 응답", headRev: 1, owned: true, editable: true, takenDown: nil)
    replies = [[first], [second]]
    list.fetch = {
        let rows = replies.removeFirst()
        await withCheckedContinuation { gates.append($0) }
        return PublishDirectory(canPublish: true, decks: rows)
    }
    let older = list.load()
    await waitUntil { gates.count == 1 }
    let newer = list.load()
    await waitUntil { gates.count == 2 }
    gates[1].resume()
    await newer?.value
    gates[0].resume()
    await older?.value
    check(list.decks.map(\.slug) == ["last"], "an older reply never replaces a newer one")
    check(changes > 0, "list changes are reported to the home")

    check(HomeServerList.describe(AccountError.notSignedIn) == .failed("로그인이 끝났습니다. 다시 로그인하세요.")
          && HomeServerList.describe(URLError(.timedOut)) == .offline("서버에 연결할 수 없습니다. 인터넷 연결을 확인한 다음 새로고침하세요.")
          && HomeServerList.describe(AuthError.malformed) == .failed("서버 응답 형식을 확인할 수 없습니다. 관리자에게 문의하세요."),
          "failures map to Korean messages without server text")
    session.onChange = nil
    _ = await session.signOut()
}

/// Renaming a published deck from the home: only `title` is sent, by PATCH to the deck's slug; the
/// address, audience, folder and version stay; failures are described in Korean and never retried;
/// a reply for an account that is no longer signed in never reaches the list. Fakes only.
@MainActor
func checkHomeServerRename() async throws {
    let network = FakeTransport(), web = FakeWeb()
    let session = makeSession(network, web, FakeStore())
    var sub = "u-1"
    var titles = ["intro": "소개", "plan": "고객 계획"]
    // What the next PATCH answers; `keep` saves the title before a failing answer (as the API does
    // when its listing update fails after the save).
    var answer = (status: 200, keep: true)
    var reply: ((String, [String: Any]) -> [String: Any])?
    func detail(_ slug: String) -> [String: Any] {
        var row: [String: Any] = ["slug": slug, "title": titles[slug] ?? "", "headRev": slug == "intro" ? 2 : 1, "editable": true,
                                  "ownerSub": sub, "entry": "index.html"]
        if slug == "intro" { row["folderId"] = "talks"; row["folderRevision"] = 4 } else { row["customer"] = "acme" }
        return row
    }
    network.handler = platform { request in
        let path = request.url?.path ?? ""
        switch (request.httpMethod ?? "GET", path) {
        case (_, "/oauth2/token"): return (200, homeToken(sub))
        case ("GET", "/api/v1/workspace"):
            let decks = ["intro", "plan"].map { slug -> [String: Any] in var row = detail(slug); row["owned"] = true; return row }
            return (200, try JSONSerialization.data(withJSONObject: ["canPublish": true, "decks": sub == "u-1" ? decks : []]))
        case ("PATCH", let deckPath) where deckPath.hasPrefix("/api/v1/decks/"):
            let slug = String(deckPath.dropFirst("/api/v1/decks/".count))
            let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any] ?? [:]
            if answer.status == 200 || answer.keep, let title = body["title"] as? String { titles[slug] = title }
            guard answer.status == 200 else {
                return (answer.status, try JSONSerialization.data(withJSONObject: ["code": answer.status == 503 ? "catalog_pending" : "x"]))
            }
            let row = reply?(slug, detail(slug)) ?? detail(slug)
            return (200, try JSONSerialization.data(withJSONObject: row))
        case ("GET", let deckPath) where deckPath.hasPrefix("/api/v1/decks/"):
            return (200, try JSONSerialization.data(withJSONObject: detail(String(deckPath.dropFirst("/api/v1/decks/".count)))))
        default: return (200, Data("{}".utf8))
        }
    }
    approve(web)
    let list = HomeServerList()
    list.fetch = { try await Publisher(session, transport: network, current: { true }).ownedLibrary() }
    list.renameThrough(session, transport: network)
    session.onChange = { state in list.accountChanged(state) }
    try await session.signIn()
    await list.load()?.value
    guard let intro = list.decks.first(where: { $0.slug == "intro" }), let plan = list.decks.first(where: { $0.slug == "plan" }) else {
        check(false, "the rename fixture lists both decks"); return
    }
    func patches() -> [URLRequest] { network.requests.filter { $0.httpMethod == "PATCH" } }
    func message(_ work: () async throws -> Void) async -> String? {
        do { try await work(); return nil } catch { return (error as? LocalizedError)?.errorDescription ?? "\(error)" }
    }

    // A public deck: one PATCH to its slug with only the trimmed title.
    let lists = network.requests(to: "/api/v1/workspace").count
    let result = try await list.rename(intro, to: "  새 소개  ")
    let sent = patches()
    let body = (try? JSONSerialization.jsonObject(with: sent.last?.httpBody ?? Data())) as? [String: Any]
    check(sent.count == 1 && sent[0].url?.path == "/api/v1/decks/intro" && body?.keys.sorted() == ["title"] && body?["title"] as? String == "새 소개",
          "a rename sends PATCH /api/v1/decks/intro with only the trimmed title (\(String(describing: body)))")
    check(sent.first?.value(forHTTPHeaderField: "X-Remarp-Token")?.isEmpty == false, "the rename is sent signed in")
    check(result == .renamed(result.deck) && result.deck.slug == "intro" && result.deck.customer == nil && result.deck.title == "새 소개"
          && result.deck.headRev == 2 && result.deck.folderId == "talks",
          "the reply keeps the address, the audience, the folder and the version")
    await waitUntil { network.requests(to: "/api/v1/workspace").count > lists && !list.refreshing }
    check(list.decks.first { $0.slug == "intro" }?.title == "새 소개" && network.requests(to: "/api/v1/workspace").count > lists,
          "the row takes the new title and the list is read again")
    check(network.requests.allSatisfy { !($0.url?.path ?? "").hasSuffix("/versions") && !($0.url?.path ?? "").hasSuffix("/uploads")
                                         && !($0.url?.path ?? "").hasSuffix("/folder") },
          "a rename publishes nothing and moves nothing")

    // A customer deck: the slug, not the home's customer/slug path.
    _ = try await list.rename(plan, to: "고객 계획 v2")
    check(patches().last?.url?.path == "/api/v1/decks/plan" && list.decks.first { $0.slug == "plan" }?.customer == "acme",
          "a customer deck is renamed by its slug and stays customer-only")

    // Bad titles are refused before any request.
    let before = patches().count
    let empty = await message { _ = try await list.rename(intro, to: "   ") }
    let broken = await message { _ = try await list.rename(intro, to: "두 줄\n제목") }
    check(empty == "제목을 입력하세요." && broken?.contains("줄바꿈") == true && patches().count == before,
          "an empty or multi-line title is refused without a request")
    let stranger = PublishDirectory.Deck(slug: "other", customer: nil, title: "남의 덱", headRev: 1, owned: false, editable: true, takenDown: nil)
    let notMine = await message { _ = try await list.rename(stranger, to: "가로채기") }
    check(notMine?.contains("찾을 수 없습니다") == true && patches().count == before, "a deck not in the user's list is never sent")
    let malformed = PublishDirectory.Deck(slug: "../decks/intro", customer: nil, title: "이상한 주소", headRev: 1, owned: true, editable: true, takenDown: nil)
    let badPath = await message { _ = try await Publisher(session, transport: network, current: { true }).rename(malformed, to: "새 제목") }
    check(badPath?.contains("경로") == true && patches().count == before, "a malformed slug never reaches the request path")

    // Refusals and failures, in Korean and never retried.
    for (status, says) in [(403, "권한"), (404, "찾을 수 없습니다"), (400, "빈 제목")] {
        answer = (status, false)
        let count = patches().count
        let text = await message { _ = try await list.rename(intro, to: "거절될 제목") }
        await waitUntil { !list.refreshing }
        check(text?.contains(says) == true && patches().count == count + 1 && list.decks.first { $0.slug == "intro" }?.title == "새 소개",
              "HTTP \(status) is described (\(text ?? "-")) and the row keeps its title")
    }
    answer = (503, true)
    var count = patches().count
    let delayed = try await list.rename(intro, to: "늦게 반영")
    check(delayed == .listingDelayed(delayed.deck) && delayed.deck.title == "늦게 반영" && patches().count == count + 1,
          "a 503 after the save is confirmed by reading the deck, not by sending it again")
    answer = (500, false)
    count = patches().count
    let unconfirmed = await message { _ = try await list.rename(intro, to: "저장 안 됨") }
    check(unconfirmed == Publisher.renameUnconfirmed && patches().count == count + 1, "an unsaved server failure says it is unconfirmed")
    answer = (200, true)
    reply = { _, row in var row = row; row["customer"] = "someone"; return row }
    let loadsBefore = network.requests(to: "/api/v1/workspace").count
    let mismatch = await message { _ = try await list.rename(intro, to: "다른 고객") }
    await waitUntil { network.requests(to: "/api/v1/workspace").count > loadsBefore && !list.refreshing }
    check(mismatch != nil && network.requests(to: "/api/v1/workspace").count > loadsBefore
          && list.decks.first { $0.slug == "intro" }?.title == titles["intro"],
          "a reply for another audience is refused, and the list is read again to show what the server has")
    reply = nil

    // Another account signs in while a rename is out: its reply never reaches the new list.
    await list.load()?.value
    network.holdWhen = { $0.httpMethod == "PATCH" }
    network.pending = nil
    let current = list.decks.first { $0.slug == "intro" }!
    let racing = Task { await message { _ = try await list.rename(current, to: "다른 계정에 남지 않음") } }
    await waitUntil { network.pending != nil }
    network.holdWhen = nil
    sub = "u-2"
    try await session.signIn(interactive: true)
    check(list.account == "u-2" && list.decks.isEmpty, "the other account starts with its own empty list")
    network.pending?.resume()
    let raced = await racing.value
    check(raced != nil && list.decks.isEmpty && list.account == "u-2", "the first account's late rename reply is dropped (\(raced ?? "-"))")
    // Signing out while a rename is out: the same.
    sub = "u-1"
    try await session.signIn(interactive: true)
    await list.load()?.value
    network.holdWhen = { $0.httpMethod == "PATCH" }
    network.pending = nil
    let outRow = list.decks.first { $0.slug == "intro" }!
    let signingOut = Task { await message { _ = try await list.rename(outRow, to: "로그아웃 뒤") } }
    await waitUntil { network.pending != nil }
    network.holdWhen = nil
    _ = await session.signOut()
    network.pending?.resume()
    check(await signingOut.value != nil && list.decks.isEmpty && list.phase == .signedOut, "a rename reply after signing out is dropped")
    check(ServerDeckTitle.explanation(path: "acme/plan", audience: "고객 전용 · acme", revision: 1).contains("/acme/plan"),
          "the dialog names the address that stays")
    session.onChange = nil
}

/// Deleting a published deck from the home, against a synthetic platform API (fakes only): the
/// deck is read first and must still be the account's own with the confirmed audience, title and
/// version; then one DELETE /api/v1/decks/{slug}?baseRev=N with no body, where only 204 is success.
/// A newer version (409 stale_base) deletes nothing and asks again; a lost answer or a server error
/// is read back and retried once only when the deck is gone; refusals are described in Korean; a
/// deletion running when the account changes never touches the new list; one runs at a time.
@MainActor
func checkHomeServerDelete() async throws {
    let network = FakeTransport(), web = FakeWeb()
    let session = makeSession(network, web, FakeStore())
    var sub = "u-1"
    var revs = ["intro": 2, "plan": 1]
    var deleted = Set<String>()
    /// What the next DELETE does before it answers: nil answers as the platform does.
    var deleteAnswer: ((String) throws -> (Int, Data))?
    /// What the next cleanup-only DELETE (…/cleanup) answers: nil answers as the platform does.
    var cleanupAnswer: ((String) throws -> (Int, Data))?
    /// Changes the GET detail (the read before the DELETE and the read back after a failure).
    var detailEdit: ((inout [String: Any]) -> Void)?
    var detailStatus: Int?
    var workspaceStatus: Int?
    /// The token endpoint: a status to answer instead, and how long the ID tokens it gives live
    /// (under 300 seconds every request refreshes first).
    var tokenStatus: Int?
    var tokenLife: TimeInterval = 900
    func detail(_ slug: String) -> [String: Any] {
        var row: [String: Any] = ["slug": slug, "title": slug == "intro" ? "소개" : "고객 계획", "headRev": revs[slug] ?? 0,
                                  "editable": true, "ownerSub": "u-1", "entry": "index.html"]
        if slug == "plan" { row["customer"] = "acme" }
        detailEdit?(&row)
        return row
    }
    func json(_ object: Any) throws -> Data { try JSONSerialization.data(withJSONObject: object) }
    network.handler = platform { request in
        let path = request.url?.path ?? ""
        let rest = path.hasPrefix("/api/v1/decks/") ? String(path.dropFirst("/api/v1/decks/".count)) : ""
        let cleanup = rest.hasSuffix("/cleanup")
        let slug = cleanup ? String(rest.dropLast("/cleanup".count)) : rest
        let base = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?
            .first { $0.name == "baseRev" }?.value.flatMap(Int.init)
        switch (request.httpMethod ?? "GET", path) {
        case ("DELETE", _) where cleanup:
            if let cleanupAnswer { return try cleanupAnswer(slug) }
            guard let base, base >= 0 else { return (400, try json(["code": "bad_request"])) }
            guard sub == "u-1" else { return (403, try json(["code": "forbidden"])) }
            guard deleted.contains(slug) else { return (409, try json(["code": "not_deleted"])) }
            return base == revs[slug] ? (204, Data()) : (409, try json(["code": "stale_base"]))
        case (_, "/oauth2/token"):
            if let tokenStatus { return (tokenStatus, try json(["error": "server_error"])) }
            return (200, homeToken(sub, life: tokenLife))
        case ("GET", "/api/v1/workspace"):
            if let workspaceStatus { return (workspaceStatus, try json(["code": "x"])) }
            let decks = ["intro", "plan"].filter { !deleted.contains($0) }.map { slug -> [String: Any] in
                var row = detail(slug); row["owned"] = true; return row
            }
            return (200, try json(["canPublish": true, "decks": sub == "u-1" ? decks : []]))
        case ("GET", _) where !slug.isEmpty:
            if let detailStatus { return (detailStatus, try json(["code": "x"])) }
            return deleted.contains(slug) ? (404, try json(["code": "not_found"])) : (200, try json(detail(slug)))
        case ("DELETE", _) where !slug.isEmpty:
            if let deleteAnswer { return try deleteAnswer(slug) }
            guard let base, base >= 0 else { return (400, try json(["code": "bad_request"])) }
            guard sub == "u-1" else { return (403, try json(["code": "forbidden"])) }
            if !deleted.contains(slug) {
                guard base == revs[slug] else { return (409, try json(["code": "stale_base"])) }
                deleted.insert(slug)
            }
            return (204, Data())
        case ("POST", "/api/v1/decks"):
            // The deleted record keeps its slug: a new deck there is 409 slug_taken.
            let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any] ?? [:]
            return deleted.contains(body["slug"] as? String ?? "") ? (409, try json(["code": "slug_taken"])) : (500, Data())
        default: return (200, Data("{}".utf8))
        }
    }
    approve(web)
    let list = HomeServerList()
    list.fetch = { try await Publisher(session, transport: network, current: { true }).ownedLibrary() }
    list.deleteThrough(session, transport: network)
    session.onChange = { state in list.accountChanged(state) }
    try await session.signIn()
    await list.load()?.value
    func row(_ slug: String) -> PublishDirectory.Deck? { list.decks.first { $0.slug == slug } }
    func deckGets(_ slug: String) -> Int { network.requests(to: "/api/v1/decks/" + slug).filter { $0.httpMethod == "GET" }.count }
    func deletes() -> [URLRequest] { network.requests.filter { $0.httpMethod == "DELETE" && !($0.url?.path ?? "").hasSuffix("/cleanup") } }
    func cleanups() -> [URLRequest] { network.requests.filter { $0.httpMethod == "DELETE" && ($0.url?.path ?? "").hasSuffix("/cleanup") } }
    func baseRevs(_ requests: [URLRequest]) -> [String] {
        requests.map { URLComponents(url: $0.url!, resolvingAgainstBaseURL: false)?.queryItems?.map { "\($0.name)=\($0.value ?? "")" }
            .joined(separator: "&") ?? "" }
    }
    func message(_ work: () async throws -> Void) async -> String? {
        do { try await work(); return nil } catch { return (error as? LocalizedError)?.errorDescription ?? "\(error)" }
    }
    /// Both decks back on the server and in the list, with nothing overridden but the ID tokens'
    /// lifetime (`life`).
    func restore(tokenLife life: TimeInterval = 900) async {
        deleted = []; revs = ["intro": 2, "plan": 1]; deleteAnswer = nil; cleanupAnswer = nil; detailEdit = nil; detailStatus = nil; workspaceStatus = nil
        tokenStatus = nil; tokenLife = life
        await list.load()?.value
    }
    guard let intro = row("intro"), let plan = row("plan") else { check(false, "the delete fixture lists both decks"); return }

    // A public deck: the read, then one DELETE with the confirmed version and nothing else.
    let lists = network.requests(to: "/api/v1/workspace").count
    let firstRequest = network.requests.count
    try await list.delete(intro)
    let made = network.requests[firstRequest...].filter { $0.url?.path == "/api/v1/decks/intro" }
    check(made.map { $0.httpMethod ?? "GET" } == ["GET", "DELETE"], "a deletion reads the deck, then deletes it (\(made.map { $0.httpMethod ?? "GET" }))")
    let sent = deletes()
    check(sent.count == 1 && sent[0].url?.path == "/api/v1/decks/intro" && baseRevs(sent) == ["baseRev=2"],
          "the DELETE goes to /api/v1/decks/intro with only baseRev=2 in its query (\(baseRevs(sent)))")
    check((sent[0].httpBody ?? Data()).isEmpty && sent[0].value(forHTTPHeaderField: "Content-Type") == nil
          && sent[0].value(forHTTPHeaderField: "X-Remarp-Token")?.isEmpty == false,
          "the DELETE has no body and is sent signed in")
    check(row("intro") == nil, "the deleted row leaves the list at once")
    await waitUntil { network.requests(to: "/api/v1/workspace").count > lists && !list.refreshing }
    check(network.requests(to: "/api/v1/workspace").count > lists && row("intro") == nil && row("plan") != nil,
          "the list is read again and keeps the other deck")
    check(network.requests.filter { ($0.url?.path ?? "").hasPrefix("/api/v1/") }.allSatisfy { ["GET", "DELETE"].contains($0.httpMethod ?? "GET") },
          "a deletion publishes, renames and moves nothing")

    // Publishing again at the deleted address asks for a new path, as a new deck or an update.
    let state = FileManager.default.temporaryDirectory.appendingPathComponent("delete-check-\(UUID().uuidString).json")
    let page = AudienceFile(path: "index.html", data: Data("<p>x</p>".utf8), hash: sha256Hex(Data("<p>x</p>".utf8)))
    let republisher = try Publisher(session, transport: network, current: { true })
    let asNew = await message {
        try await republisher.publish([page], title: "소개", target: try PublishTarget(slug: "intro", customer: nil), revision: nil, stateFile: state)
    }
    let asUpdate = await message {
        try await republisher.publish([page], title: "소개", target: try PublishTarget(slug: "intro", customer: nil), revision: 2, stateFile: state)
    }
    check(asNew == Publisher.publishTaken && asNew?.contains("새 경로") == true && asUpdate == Publisher.publishMissing
          && network.requests.allSatisfy { !($0.url?.path ?? "").hasSuffix("/versions") },
          "publishing at a deleted address, new or as an update, says a new path is needed and uploads nothing")

    // A customer deck: by its slug, with its own version.
    try await list.delete(plan)
    check(deletes().last?.url?.path == "/api/v1/decks/plan" && baseRevs([deletes().last!]) == ["baseRev=1"],
          "a customer deck is deleted by its slug and its own version")
    await restore()

    // Refused before any request: not in the list, not owned, changed since shown, a malformed slug.
    var before = network.requests.count
    let stranger = PublishDirectory.Deck(slug: "other", customer: nil, title: "남의 덱", headRev: 1, owned: true, editable: true, takenDown: nil)
    let notListed = await message { try await list.delete(stranger) }
    var notOwned = row("intro")!
    notOwned.owned = false
    let notMine = await message { try await list.delete(notOwned) }
    let older = PublishDirectory.Deck(slug: "intro", customer: nil, title: "소개", headRev: 1, owned: true, editable: true, takenDown: nil)
    var staleRow: Publisher.DeleteStale?
    do { try await list.delete(older) } catch let error as Publisher.DeleteStale { staleRow = error } catch {}
    let malformed = PublishDirectory.Deck(slug: "../decks/intro", customer: nil, title: "이상한 주소", headRev: 1, owned: true, editable: true, takenDown: nil)
    let badPath = await message { try await Publisher(session, transport: network, current: { true }).delete(malformed) }
    check(notListed == HomeServerList.deleteNotListed && notMine == Publisher.deleteNotOwner && staleRow?.revision == 2 && staleRow?.current == row("intro") && staleRow?.reloaded == true
          && badPath?.contains("경로") == true && network.requests.count == before,
          "a deck not listed, not owned, changed since shown or with a malformed slug is never sent")

    // The read before the DELETE disagrees: nothing is deleted.
    let disagreeing: [(edit: (inout [String: Any]) -> Void, says: String)] = [
        ({ $0["headRev"] = 3 }, "v3"),
        ({ $0["title"] = "다른 제목" }, "바뀌어"),
        ({ $0["customer"] = "acme" }, "바뀌어"),
        ({ $0["ownerSub"] = "u-9" }, "소유한 자료가 아니어서"),
    ]
    for (edit, says) in disagreeing {
        detailEdit = edit
        let count = deletes().count
        let text = await message { try await list.delete(row("intro")!) }
        check(text?.contains(says) == true && deletes().count == count && row("intro") != nil,
              "a read that disagrees is refused without a DELETE (\(text ?? "-"))")
        detailEdit = nil
        await restore()
    }

    // Refusals: described, sent once, never retried and never without baseRev.
    for (status, says) in [(403, Publisher.deleteForbidden), (404, Publisher.deleteMissing), (400, Publisher.deleteRefused)] {
        deleteAnswer = { _ in (status, try json(["code": "x"])) }
        let count = deletes().count
        let text = await message { try await list.delete(row("intro")!) }
        check(text == says && deletes().count == count + 1 && cleanups().isEmpty, "HTTP \(status) is described and not retried (\(text ?? "-"))")
        await restore()
    }

    // 401: the sign-in is refreshed, but the DELETE is not sent again and nothing is read back.
    deleteAnswer = { _ in (401, try json(["code": "unauthorized"])) }
    var count = deletes().count
    var cleaned = cleanups().count
    var deckReads = deckGets("intro")
    let refreshes = network.requests(to: "/oauth2/token").count
    var text = await message { try await list.delete(row("intro")!) }
    check(text == Publisher.deleteUnauthorized && HomeServerList.deleteFailureTitle(text ?? "") == "게시본을 삭제하지 않았습니다"
          && deletes().count == count + 1 && cleanups().count == cleaned && deckGets("intro") == deckReads + 1
          && network.requests(to: "/oauth2/token").count > refreshes && !deleted.contains("intro"),
          "a 401 refreshes the sign-in, sends the DELETE once only, reads nothing back and says nothing was deleted (\(text ?? "-"))")
    await restore()

    // The token cannot be refreshed after the read: the DELETE never goes out, nothing is read back.
    // Short-lived ID tokens (kept by restore) make every request refresh first, the DELETE included.
    tokenLife = 120
    try await session.signIn(interactive: true)
    await restore(tokenLife: 120)
    detailEdit = { _ in tokenStatus = 503 }
    count = deletes().count
    cleaned = cleanups().count
    deckReads = deckGets("intro")
    let notSentFrom = network.requests.count
    text = await message { try await list.delete(row("intro")!) }
    let afterRead = Array(network.requests[notSentFrom...].drop(while: { !($0.httpMethod == "GET" && $0.url?.path == "/api/v1/decks/intro") }).dropFirst())
    check(afterRead.first?.url?.path == "/oauth2/token",
          "the request after the read is the token refresh the DELETE needs (\(afterRead.first?.url?.path ?? "none"))")
    check(text == Publisher.deleteNotSent && HomeServerList.deleteFailureTitle(text ?? "") == "게시본을 삭제하지 않았습니다"
          && deletes().count == count && cleanups().count == cleaned && deckGets("intro") == deckReads + 1,
          "an error before the DELETE is sent sends nothing, reads nothing back and cleans nothing up (\(text ?? "-"))")
    detailEdit = nil
    tokenStatus = nil
    tokenLife = 900
    try await session.signIn(interactive: true)
    await restore()

    // An unexpected answer, even with the deck gone afterwards: unconfirmed, no read back, no cleanup.
    let unexpected: [(says: String, answer: (String) throws -> (Int, Data))] = [
        ("200", { slug in deleted.insert(slug); return (200, Data("{}".utf8)) }),
        ("202", { slug in deleted.insert(slug); return (202, Data()) }),
        ("302", { slug in deleted.insert(slug); return (302, Data()) }),
        ("a bad server response", { slug in deleted.insert(slug); throw URLError(.badServerResponse) }),
    ]
    for (says, answer) in unexpected {
        deleteAnswer = answer
        count = deletes().count
        cleaned = cleanups().count
        deckReads = deckGets("intro")
        text = await message { try await list.delete(row("intro")!) }
        check(text == Publisher.deleteUnconfirmed && deletes().count == count + 1 && cleanups().count == cleaned
              && deckGets("intro") == deckReads + 1,
              "\(says) to the DELETE is unconfirmed, with no read back and no cleanup even when the deck is gone (\(text ?? "-"))")
        await restore()
    }

    // A newer version published meanwhile: 409 stale_base deletes nothing and gives the new version.
    deleteAnswer = { _ in revs["intro"] = 3; return (409, try json(["code": "stale_base"])) }
    count = deletes().count
    var stale: Publisher.DeleteStale?
    do { try await list.delete(row("intro")!) } catch let error as Publisher.DeleteStale { stale = error } catch {}
    check(stale?.revision == 3 && deletes().count == count + 1 && baseRevs([deletes().last!]) == ["baseRev=2"],
          "409 stale_base is not retried and names the server's version (\(String(describing: stale)))")
    check(stale?.reloaded == true && stale?.current?.headRev == 3 && stale?.current == row("intro") && !deleted.contains("intro"),
          "the list is read again before asking, and only its new v3 row is offered for confirmation")
    deleteAnswer = nil
    try await list.delete(row("intro")!)
    check(baseRevs([deletes().last!]) == ["baseRev=3"] && deleted.contains("intro"), "confirming again deletes with the new version")
    await restore()

    // 409 stale_base and the new read of the list fails: nothing is offered again.
    deleteAnswer = { _ in revs["intro"] = 3; workspaceStatus = 500; return (409, try json(["code": "stale_base"])) }
    stale = nil
    do { try await list.delete(row("intro")!) } catch let error as Publisher.DeleteStale { stale = error } catch {}
    check(stale != nil && stale?.current == nil && stale?.reloaded == false && stale?.errorDescription?.contains("새로 불러오지 못했습니다") == true
          && row("intro")?.headRev == 2,
          "a failed new read offers no row to confirm again, never the old v2 row (\(stale?.errorDescription ?? "-"))")
    await restore()
    // 409 stale_base and the deck is gone from the new list: nothing is offered again.
    deleteAnswer = { slug in deleted.insert(slug); return (409, try json(["code": "stale_base"])) }
    stale = nil
    do { try await list.delete(row("intro")!) } catch let error as Publisher.DeleteStale { stale = error } catch {}
    check(stale?.current == nil && stale?.reloaded == true && stale?.errorDescription?.contains("목록에 이 자료가 없습니다") == true,
          "a new list without the deck offers nothing to confirm again")
    await restore()
    // 409 stale_base and the new read is replaced by a newer one: its result is not used to ask again.
    deleteAnswer = { _ in revs["intro"] = 3; return (409, try json(["code": "stale_base"])) }
    network.holdWhen = { $0.url?.path == "/api/v1/workspace" }
    network.pending = nil
    let replaced = Task { () -> Publisher.DeleteStale? in
        do { try await list.delete(row("intro")!); return nil } catch let error as Publisher.DeleteStale { return error } catch { return nil }
    }
    await waitUntil { network.pending != nil }
    network.holdWhen = nil
    let newer = list.load()
    await newer?.value
    network.pending?.resume()
    let replacedStale = await replaced.value
    check(replacedStale != nil && replacedStale?.current == nil && replacedStale?.reloaded == false,
          "a new read replaced by another request offers no row to confirm again")
    await restore()

    // 409 with another code: a definite refusal; not read back, not retried.
    deleteAnswer = { _ in (409, try json(["code": "conflict"])) }
    count = deletes().count
    deckReads = deckGets("intro")
    text = await message { try await list.delete(row("intro")!) }
    check(text == Publisher.deleteRejected(409) && deletes().count == count + 1 && deckGets("intro") == deckReads + 1,
          "another 409 is a refusal that deleted nothing, with no read back and no retry (\(text ?? "-"))")
    await restore()

    // A server error after the deck was marked deleted: read back (404), then only the cleanup.
    deleteAnswer = { slug in deleted.insert(slug); return (500, try json(["code": "route_unsettled"])) }
    count = deletes().count
    cleaned = cleanups().count
    try await list.delete(row("intro")!)
    let cleanup = cleanups().last
    check(deletes().count == count + 1 && cleanups().count == cleaned + 1 && cleanup?.url?.path == "/api/v1/decks/intro/cleanup"
          && baseRevs([cleanup!]) == ["baseRev=2"] && (cleanup?.httpBody ?? Data()).isEmpty && row("intro") == nil,
          "500 then 404 sends DELETE /api/v1/decks/intro/cleanup?baseRev=2 once, never the plain DELETE again, and succeeds on its 204")
    await restore()

    // A lost answer: the same, read back first.
    deleteAnswer = { slug in deleted.insert(slug); throw URLError(.networkConnectionLost) }
    count = deletes().count
    cleaned = cleanups().count
    try await list.delete(row("intro")!)
    check(deletes().count == count + 1 && cleanups().count == cleaned + 1 && row("intro") == nil,
          "a lost answer is read back, then only the cleanup finishes it once")
    await restore()

    // The cleanup fails: never reported as success, whatever it answers.
    for (status, code) in [(500, "x"), (409, "stale_base"), (403, "forbidden"), (401, "unauthorized"), (400, "bad_request")] {
        deleteAnswer = { slug in deleted.insert(slug); return (500, try json(["code": "x"])) }
        cleanupAnswer = { _ in (status, try json(["code": code])) }
        count = deletes().count
        cleaned = cleanups().count
        text = await message { try await list.delete(row("intro")!) }
        // Sent once whatever it answers, 401 included, and never followed by a plain DELETE.
        check(text == Publisher.deleteCleanupUnconfirmed
              && HomeServerList.deleteFailureTitle(text ?? "") == "게시본은 삭제했지만 정리를 확인하지 못했습니다"
              && deletes().count == count + 1 && cleanups().count == cleaned + 1,
              "a cleanup answering \(status) \(code) is sent once, is not success and says the cleanup is unconfirmed (\(text ?? "-"))")
        await restore()
    }
    // The cleanup does not find the deck (404): sent once, never followed by a plain DELETE, and
    // the outcome is unknown rather than a deletion.
    deleteAnswer = { slug in deleted.insert(slug); return (500, try json(["code": "x"])) }
    cleanupAnswer = { _ in (404, try json(["code": "not_found"])) }
    count = deletes().count
    cleaned = cleanups().count
    text = await message { try await list.delete(row("intro")!) }
    check(text == Publisher.deleteUnconfirmed && HomeServerList.deleteFailureTitle(text ?? "") == "삭제 결과를 확인하지 못했습니다"
          && deletes().count == count + 1 && cleanups().count == cleaned + 1,
          "a cleanup answering 404 is sent once, never followed by a plain DELETE, and reports an unknown outcome (\(text ?? "-"))")
    await restore()
    // The cleanup finds the deck live (409 not_deleted): the first request's outcome is unknown.
    deleteAnswer = { _ in detailStatus = 404; return (500, try json(["code": "x"])) }
    count = deletes().count
    cleaned = cleanups().count
    text = await message { try await list.delete(row("intro")!) }
    check(text == Publisher.deleteUnconfirmed && deletes().count == count + 1 && cleanups().count == cleaned + 1 && !deleted.contains("intro"),
          "a cleanup answering 409 not_deleted reports an unknown outcome, not a deletion (\(text ?? "-"))")
    await restore()

    // Without a 404 read back no cleanup is ever sent.
    let cleanupsBeforeUnknown = cleanups().count
    // A server error and the deck is still listed: it may still be applying, so unconfirmed, no retry.
    deleteAnswer = { _ in (500, try json(["code": "x"])) }
    count = deletes().count
    deckReads = deckGets("intro")
    text = await message { try await list.delete(row("intro")!) }
    check(text == Publisher.deleteUnconfirmed && deletes().count == count + 1 && row("intro") != nil && deckGets("intro") == deckReads + 2,
          "a 500 with the deck still there is read back once, reported unconfirmed and not resent")
    await restore()
    // A timeout and the deck is still listed: the same.
    deleteAnswer = { _ in throw URLError(.timedOut) }
    count = deletes().count
    text = await message { try await list.delete(row("intro")!) }
    check(text == Publisher.deleteUnconfirmed && deletes().count == count + 1,
          "a timeout with the deck still there is unconfirmed, never called a failure, and not resent")
    await restore()

    // The read back fails as well: unconfirmed, no retry.
    deleteAnswer = { _ in detailStatus = 502; throw URLError(.timedOut) }
    count = deletes().count
    text = await message { try await list.delete(row("intro")!) }
    check(text == Publisher.deleteUnconfirmed && deletes().count == count + 1, "an unreadable outcome is reported as unconfirmed")
    check(cleanups().count == cleanupsBeforeUnknown, "a deck still listed or unreadable gets no cleanup request")
    await restore()

    // One at a time: a second deletion while the first is out sends nothing.
    network.holdWhen = { $0.httpMethod == "DELETE" }
    network.pending = nil
    let first = Task { await message { try await list.delete(row("intro")!) } }
    await waitUntil { network.pending != nil }
    network.holdWhen = nil
    before = network.requests.count
    let second = await message { try await list.delete(row("plan")!) }
    check(second == HomeServerList.deleteBusy && network.requests.count == before && list.deleting == "intro",
          "a second deletion waits for the first and sends nothing")
    network.pending?.resume()
    check(await first.value == nil && list.deleting == nil, "the first deletion finishes")
    await restore()

    // Another account signs in while the DELETE is out, which then answers 500 with the deck gone:
    // its outcome is unknown, nothing is read back or cleaned up, and the new list is untouched.
    deleteAnswer = { slug in deleted.insert(slug); return (500, try json(["code": "x"])) }
    let cleanupsBeforeRace = cleanups().count
    let readsBeforeRace = deckGets("intro")
    network.holdWhen = { $0.httpMethod == "DELETE" }
    network.pending = nil
    let racing = Task { await message { try await list.delete(row("intro")!) } }
    await waitUntil { network.pending != nil }
    network.holdWhen = nil
    sub = "u-2"
    try await session.signIn(interactive: true)
    check(list.account == "u-2" && list.decks.isEmpty, "the other account starts with its own empty list")
    let loadsAfterSwitch = network.requests(to: "/api/v1/workspace").count
    network.pending?.resume()
    let raced = await racing.value
    check(raced == Publisher.deleteInterrupted && list.decks.isEmpty && list.account == "u-2"
          && network.requests(to: "/api/v1/workspace").count == loadsAfterSwitch
          && cleanups().count == cleanupsBeforeRace && deckGets("intro") == readsBeforeRace + 1,
          "a DELETE out when the account changed reports an unknown outcome and never touches the new list (\(raced ?? "-"))")
    // The account changes during the read before the DELETE: nothing is deleted.
    sub = "u-1"
    try await session.signIn(interactive: true)
    await restore()
    network.holdWhen = { $0.httpMethod == "GET" && $0.url?.path == "/api/v1/decks/intro" }
    network.pending = nil
    count = deletes().count
    let early = Task { await message { try await list.delete(row("intro")!) } }
    await waitUntil { network.pending != nil }
    network.holdWhen = nil
    sub = "u-2"
    try await session.signIn(interactive: true)
    network.pending?.resume()
    let earlyText = await early.value
    check(earlyText == HomeServerList.deleteStale && deletes().count == count && !deleted.contains("intro"),
          "a switch before the DELETE is sent stops without deleting and says so (\(earlyText ?? "-"))")
    check(HomeServerList.deleteFailureTitle(HomeServerList.deleteStale) == "게시본을 삭제하지 않았습니다"
          && HomeServerList.deleteFailureTitle(Publisher.deleteInterrupted) == "삭제 결과를 확인하지 못했습니다"
          && HomeServerList.deleteFailureTitle(Publisher.deleteUnconfirmed) == "삭제 결과를 확인하지 못했습니다"
          && HomeServerList.deleteFailureTitle(Publisher.deleteCleanupUnconfirmed) == "게시본은 삭제했지만 정리를 확인하지 못했습니다"
          && HomeServerList.deleteFailureTitle(Publisher.deleteForbidden) == "게시본을 삭제하지 않았습니다"
          && HomeServerList.deleteFailureTitle(Publisher.deleteRejected(409)) == "게시본을 삭제하지 않았습니다",
          "the failure alert's title tells an unknown outcome and an unconfirmed cleanup from a deletion that did not happen")
    // Signing out while the DELETE is out: the same unknown outcome, and the list stays signed out.
    sub = "u-1"
    try await session.signIn(interactive: true)
    await restore()
    network.holdWhen = { $0.httpMethod == "DELETE" }
    network.pending = nil
    let signingOut = Task { await message { try await list.delete(row("intro")!) } }
    await waitUntil { network.pending != nil }
    network.holdWhen = nil
    _ = await session.signOut()
    network.pending?.resume()
    check(await signingOut.value == Publisher.deleteInterrupted && list.decks.isEmpty && list.phase == .signedOut,
          "a DELETE out when signing out reports an unknown outcome and the list stays signed out")

    // The confirmation names the deck and what stays.
    let explained = ServerDeckDeletion.explanation(title: "고객 계획", address: "https://platform.example.com/acme/plan/",
                                                   audience: "고객 전용 · acme", revision: 1)
    check(explained.contains("고객 계획") && explained.contains("https://platform.example.com/acme/plan/")
          && explained.contains("고객 전용 · acme") && explained.contains("v1") && explained.contains("되돌릴 수 없습니다")
          && explained.contains("같은 주소는 다시 쓸 수 없습니다") && explained.contains("원본 파일과 작업본은 지우지 않고"),
          "the confirmation names the title, address, audience and version, and what cannot be undone or reused")
    let address = try PublishTarget(slug: "plan", customer: "acme").address(sessionBase).absoluteString
    check(address == "https://platform.example.com/acme/plan/", "the confirmation's address is the deck's full URL (\(address))")
    session.onChange = nil
}

/// An anonymous catalog, then the same slug as a private dashboard draft and a publication.
@MainActor
func checkWebDrafts() async throws {
    let network = FakeTransport(), web = FakeWeb()
    var now = Date()
    let credentials = FakeStore()
    credentials.items[sessionBase.absoluteString] = "stale"
    let account = AccountSession(baseURL: sessionBase, transport: network, web: web,
                                 store: credentials, defaults: freshDefaults(), now: { now })
    let support = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let original = NoteOverrides.store, previousDeck = Settings.lastDeckID
    let previousAnswer = Dialogs.answer
    NoteOverrides.store = freshDefaults()
    Dialogs.answer = { _ in false }
    defer {
        NoteOverrides.store = original
        Settings.lastDeckID = previousDeck
        Dialogs.answer = previousAnswer
        try? FileManager.default.removeItem(at: support)
    }
    let main = MainWindowController(rememberLayout: false)
    let opener = ImportController(main: main, downloadSupport: support)
    let delegate = AppDelegate()
    defer { withExtendedLifetime(delegate) {} }
    delegate.attach(opener)
    delegate.bindAccount(main, session: account, network: network)
    let gallery = main.sidebar.gallery
    gallery.render = { _ in HomeCover(image: nil, author: nil) }
    var owner = "u-1"
    var revision = 1
    var replyOwner = owner
    var replyRevision = 1
    let notes = "비공개 스크립트 <private>"
    let stamp = "2026-12-01T10:00:00.000Z"
    network.handler = platform { request in
        guard let url = request.url else { throw Unreachable() }
        switch url.path {
        case "/oauth2/token":
            if formFields(request)["grant_type"] == "refresh_token" {
                return (400, Data(#"{"error":"invalid_grant"}"#.utf8))
            }
            return (200, homeToken(owner))
        case "/oauth2/revoke": return (200, Data())
        case "/catalog.json":
            check(request.value(forHTTPHeaderField: "X-Remarp-Token") == nil, "anonymous catalog carries no account token")
            return (200, Data(#"[{"slug":"shared","title":"게시본","entry":"index.html","folderId":"claude","folderName":"Claude"}]"#.utf8))
        case "/api/v1/workspace":
            let item: [String: Any] = ["slug": "shared", "revision": revision, "title": "초안", "updatedAt": stamp]
            return (200, try JSONSerialization.data(withJSONObject: ["decks": [], "canPublish": false, "drafts": [item]]))
        case "/api/v1/drafts/shared":
            check(request.httpMethod == "GET" && request.value(forHTTPHeaderField: "X-Remarp-Token") != nil,
                  "draft reads use the signed-in account")
            let draft: [String: Any] = ["slug": "shared", "title": "초안", "updatedAt": stamp,
                "ownerSub": replyOwner, "revision": replyRevision, "text": "첫 장\n<script>1</script>\r\n---\r\n다음 장", "notes": notes]
            return (200, try JSONSerialization.data(withJSONObject: draft))
        default: throw Unreachable()
        }
    }
    gallery.reload()
    await waitUntil { gallery.rows.count == 1 }
    check(gallery.rows.first?.folderName == "Claude" && gallery.kinds.isHidden && main.home.customers.isHidden &&
          network.requests(to: "/api/v1/workspace").isEmpty, "anonymous Home reads only public topics")
    let anonymousSelection = gallery.selectionID
    await account.restore()
    check(credentials.items.isEmpty && network.requests(to: "/catalog.json").count == 1 &&
          gallery.rows.first?.folderName == "Claude" && anonymousSelection == gallery.selectionID,
          "a rejected launch restore preserves the live anonymous catalog without a second read")
    approve(web)
    try await account.signIn()
    @MainActor func selectDraft() async -> Bool {
        await waitUntil {
            !main.serverList.readingWorkspace && main.serverList.drafts.first?.revision == revision &&
                gallery.rows.count == 1 && !gallery.refreshingSelection
        }
        guard let draft = main.serverList.drafts.first, draft.revision == revision,
              let row = gallery.entries.firstIndex(of: .draft(draft)) else { return false }
        gallery.table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        return gallery.selectedDraft == draft && gallery.selected == nil
    }
    guard await selectDraft(), let draft = gallery.selectedDraft else { check(false, "draft and publication share one list"); return }
    check(network.requests(to: "/api/v1/customers").isEmpty && main.home.customers.isHidden && !main.canConnectPhone,
          "a non-publisher can import private drafts without customer management")
    let publisher = try Publisher(account, transport: network, current: { true })
    for stale in ["revision", "owner"] {
        replyOwner = stale == "owner" ? "other" : owner
        replyRevision = stale == "revision" ? 2 : 1
        do { _ = try await publisher.privateDraft(draft); check(false, "reject a different \(stale)") }
        catch { check(main.deck == nil, "a different \(stale) leaves the local editor closed") }
    }
    replyOwner = owner
    replyRevision = revision
    gallery.openButton.performClick(nil)
    await waitUntil { !main.home.busy && main.deck != nil }
    guard let first = main.deck else { check(false, "open the private draft"); return }
    let html = try String(contentsOf: first.entry, encoding: .utf8)
    check(first.isPage && first.slides.count == 2 && !html.contains("비공개 스크립트") && html.contains("&lt;script&gt;") &&
          NoteOverrides.text(for: first, at: 0) == notes, "plain slide text is escaped and the one private note stays local")
    main.editNote(0, "내 수정")
    guard await opener.goHome(), await selectDraft() else { check(false, "return to the draft"); return }
    gallery.table.onActivate?(gallery.table.selectedRow)
    await waitUntil { !main.home.busy && main.deck != nil }
    check(main.deck?.id == first.id && NoteOverrides.text(for: first, at: 0) == "내 수정", "Return resumes the same revision and preserves edits")
    revision = 2
    replyRevision = 2
    // Force the public catalog to finish before the workspace. The cached revision
    // can remain visible but neither Return nor the button may open it.
    network.holdWhen = { $0.url?.path == "/api/v1/workspace" }
    guard await opener.goHome() else { check(false, "return before the changed draft"); return }
    await waitUntil { network.pending != nil && gallery.rows.count == 1 }
    let before = network.requests(to: "/api/v1/drafts/shared").count
    if let row = gallery.entries.firstIndex(of: .draft(draft)) {
        gallery.table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        gallery.table.onActivate?(row)
        check(!gallery.openButton.isEnabled && !main.home.busy &&
              network.requests(to: "/api/v1/drafts/shared").count == before, "a cached draft waits for its current revision")
    } else { check(false, "a pending workspace retains the previous draft row") }
    network.holdWhen = nil
    network.pending?.resume()
    network.pending = nil
    guard await selectDraft() else { check(false, "reload the changed draft"); return }
    gallery.openButton.performClick(nil)
    await waitUntil { !main.home.busy && main.deck != nil }
    check(main.deck != nil && main.deck?.id != first.id && NoteOverrides.text(for: first, at: 0) == "내 수정",
          "a new revision never overwrites the older working copy")
    guard await opener.goHome(), await selectDraft() else { check(false, "select before sign-out"); return }
    network.holdWhen = { $0.url?.path == "/api/v1/drafts/shared" }
    gallery.openButton.performClick(nil)
    await waitUntil { network.pending != nil }
    check(network.pending != nil, "the draft response is in flight")
    network.holdWhen = nil
    _ = await account.signOut()
    network.pending?.resume()
    await waitUntil { !main.home.busy }
    check(main.deck == nil && main.serverList.drafts.isEmpty && gallery.kinds.isHidden &&
          !main.home.recents.items.contains { $0.id == first.id }, "sign-out drops drafts, their local rows and a late reply")
    owner = "u-2"
    replyOwner = owner
    try await account.signIn()
    guard await selectDraft() else { check(false, "another account can select its own draft"); return }
    gallery.openButton.performClick(nil)
    await waitUntil { !main.home.busy && main.deck != nil }
    check(main.deck != nil && main.deck?.id != first.id && !main.canReadCopy(first.origin),
          "the same slug under another account has its own origin")
    guard let active = main.deck, let field = main.inspector.textViews.first else {
        check(false, "the draft has editable text")
        return
    }
    check(main.canReadCopy("/elsewhere/studio.reactive.presenter/WebDrafts/user/file.html"),
          "an unrelated folder with the same name is a normal local source")
    field.string = "만료 전 입력"
    main.inspector.textDidChange(Notification(name: NSText.didChangeNotification, object: field))
    main.notesPane.box.beginEditing()
    main.notesPane.box.editor.string = "만료 전 비공개 노트"
    main.showPhone(.local(.loopback))
    let waiting = main.pendingPhone
    now = now.addingTimeInterval(31 * 86400)
    waiting?.checkAccount?()
    check(waiting?.link.running == false && main.deck == nil && gallery.selectedDraft == nil &&
          main.inspector.buffer == nil && !main.canReadCopy(active.origin),
          "expiry hides the draft and stops pairing synchronously")
    check(NoteOverrides.text(for: active, at: 0) == "만료 전 비공개 노트",
          "expiry commits the unfinished note to the owner’s local copy")
    owner = "u-1"
    replyOwner = owner
    try await account.signIn()
    guard await selectDraft() else { check(false, "select the other account’s draft"); return }
    gallery.openButton.performClick(nil)
    await waitUntil { !main.home.busy && main.deck != nil }
    check(main.deck?.id != active.id && main.inspector.buffer?.texts.first != "만료 전 입력",
          "an unrelated owner cannot see the interrupted edit")
    _ = await account.signOut()
    owner = "u-2"
    replyOwner = owner
    try await account.signIn()
    guard await selectDraft() else { check(false, "reselect after expiry"); return }
    gallery.openButton.performClick(nil)
    await waitUntil { !main.home.busy && main.deck != nil }
    check(main.deck?.id == active.id && main.inspector.buffer?.texts.first == "만료 전 입력" &&
          main.hasUnsavedEdits, "the same account resumes the interrupted inspector edit")
    check(await main.saveBeforeLeaving(), "the resumed draft passes through the ordinary save flow")
    _ = await account.signOut()
    check(main.deck == nil && gallery.selectedDraft == nil, "an open private draft closes on logout")
}

/// A reader outside the workspace opens the entire published page, edits a private script,
/// and returns through the catalog with a fresh grant and the same working-copy identity.
@MainActor
func checkCatalogEditor() async throws {
    let network = FakeTransport(), web = FakeWeb()
    let account = makeSession(network, web, FakeStore())
    let copyRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let previousNotes = NoteOverrides.store, previousDeck = Settings.lastDeckID
    let previousAnswer = Dialogs.answer
    NoteOverrides.store = freshDefaults()
    var alerts = [String]()
    Dialogs.answer = { message in alerts.append(message); return false }
    var denied = false
    defer {
        NoteOverrides.store = previousNotes
        Settings.lastDeckID = previousDeck
        Dialogs.answer = previousAnswer
        try? FileManager.default.removeItem(at: copyRoot)
    }
    let target = try PublishTarget(slug: "reader", customer: "acme")
    let root = target.address(sessionBase)
    let item = HomePublication(target: target, title: "Reader", root: root, viewer: root.appendingPathComponent("deck.html"))
    var objects: [String: Data] = [:]
    for path in ["deck.html", "css/look.css", "img/dot.svg"] {
        objects[path] = try Data(contentsOf: URL(fileURLWithPath: "tests/fixtures/page/" + path))
    }
    // The publish CLI uploads dot files; they are listed but their objects must never be requested.
    let hidden = [".gitignore", ".research/note.md", "img/.cache/x"]
    let files: [[String: Any]] = (objects.map { ($0.key, $0.value) } + hidden.map { ($0, Data("hidden".utf8)) }).map { path, data in
        ["path": path, "size": data.count, "sha256": sha256Hex(data), "url": "https://test.s3.amazonaws.com/" + path]
    }
    network.handler = platform { request in
        guard let url = request.url else { throw Unreachable() }
        if url.path == "/oauth2/token" { return (200, tokenResponse(exp: Date().timeIntervalSince1970 + 900, refresh: "fake")) }
        if url.path == "/oauth2/revoke" { return (200, Data()) }
        if url.path == "/catalog.json" { return (200, Data("[]".utf8)) }
        if url.path == "/api/v1/remote/sessions" {
            check(request.httpMethod == "POST" && request.value(forHTTPHeaderField: "X-Remarp-Token") != nil,
                  "a relay request uses the current account")
            return (503, Data())
        }
        check(request.httpMethod == "GET", "opening and editing never publish")
        if url.host == "test.s3.amazonaws.com", let bytes = objects[String(url.path.dropFirst())] {
            check(request.value(forHTTPHeaderField: "X-Remarp-Token") == nil, "assets never receive platform credentials")
            return (200, bytes)
        }
        check(request.value(forHTTPHeaderField: "X-Remarp-Token") != nil, "reader API uses the current account")
        switch url.path {
        case "/api/v1/decks/reader":
            return (200, try JSONSerialization.data(withJSONObject: ["customer": "acme", "slug": "reader",
                "ownerSub": "someone-else", "headRev": 1, "entry": "deck.html", "editable": false]))
        case "/api/v1/decks/reader/files":
            if denied { return (403, Data()) }
            return (200, try JSONSerialization.data(withJSONObject: ["rev": 1, "files": files]))
        default: throw Unreachable()
        }
    }
    approve(web)
    try await account.signIn()
    let main = MainWindowController(rememberLayout: false)
    let opener = ImportController(main: main, downloadSupport: copyRoot)
    let delegate = AppDelegate()
    defer { withExtendedLifetime(delegate) {} }
    delegate.attach(opener)
    delegate.bindAccount(main, session: account, network: network)
    let gallery = main.sidebar.gallery
    main.serverList.fetch = { PublishDirectory(canPublish: false, decks: []) }
    gallery.fetch = { append, _ in append([item]); return true }
    gallery.render = { _ in HomeCover(image: nil, author: nil) }
    main.show(nil)
    main.setAccount(account.state)
    @MainActor func selectRow() async {
        await waitUntil { gallery.rows == [item] && !gallery.refreshingSelection }
        guard let row = gallery.tableRow(for: item.identity) else {
            check(false, "reader is visible under its customer")
            return
        }
        gallery.table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        check(gallery.selected == item && main.deck == nil && main.session == nil, "selection alone previews the server deck")
    }
    @MainActor func openSelection(useReturn: Bool) async {
        if useReturn {
            guard let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                             windowNumber: main.window!.windowNumber, context: nil, characters: "\r",
                                             charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36) else {
                check(false, "Return key event was created")
                return
            }
            gallery.table.keyDown(with: key)
        } else {
            gallery.openButton.performClick(nil)
        }
        check(main.home.busy, "AppDelegate reserved the platform request")
        await waitUntil { !main.home.busy }
    }
    await selectRow()
    let actions = [#selector(AppDelegate.showPhoneRelay(_:)), #selector(AppDelegate.showPhoneRemote(_:))]
    check(actions.allSatisfy { delegate.validateMenuItem(NSMenuItem(title: "", action: $0, keyEquivalent: "")) },
          "selection enables both phone menu actions before playback")
    main.connectPhone(nil)
    await waitUntil { !network.requests(to: "/api/v1/remote/sessions").isEmpty }
    check(main.pendingPhone?.relay != nil && main.pendingPhone?.server == nil &&
          network.requests(to: "/api/v1/remote/sessions").count == 1, "the toolbar default asks the signed-in platform for a relay")
    main.pendingPhone?.end()
    await openSelection(useReturn: false)
    guard let deck = main.deck else { check(false, "the reader opens an editor copy"); return }
    check(deck.isPage && deck.slides.count == 2 && deck.slides.first?.notes == "First slide note"
          && main.session == nil && deck.remote == nil, "Open loads the page and authored notes without starting playback")
    check(try Data(contentsOf: deck.entry.deletingLastPathComponent().appendingPathComponent("img/dot.svg")) == objects["img/dot.svg"],
          "nested assets survive the editor import")
    check(hidden.allSatisfy { network.requests(to: "/" + $0).isEmpty &&
          !FileManager.default.fileExists(atPath: deck.entry.deletingLastPathComponent().appendingPathComponent($0).path) },
          "dot files are left out of the editor import")
    main.editNote(0, "My private script")
    guard await opener.goHome() else { check(false, "the editor saves before leaving"); return }
    await selectRow()
    await openSelection(useReturn: true)
    guard let reopened = main.deck else { check(false, "reopening the copy succeeds"); return }
    let copies = try await main.store.recent().filter { $0.origin == deck.origin }
    check(reopened.id == deck.id, "the catalog resumes the same working-copy ID")
    check(copies.count == 1, "one verified origin has one working copy (found \(copies.count))")
    check(NoteOverrides.slides(of: reopened).first?.notes == "My private script"
          && reopened.slides.first?.notes == "First slide note", "the presenter receives the saved local script on reopening")
    check(network.requests(to: "/api/v1/decks/reader/files").count == 2 && network.requests(to: "/deck.html").count == 1
          && web.calls.count == 1, "reopening checks permissions and reuses verified bytes without signing in again")
    check(alerts.isEmpty, "Open and Return use the production AppDelegate path without additional prompts")
    main.closeDeck()
    await selectRow()
    denied = true
    await openSelection(useReturn: false)
    await openSelection(useReturn: true)
    check(alerts == ["발표자료를 열 수 없습니다", "발표자료를 열 수 없습니다"] &&
          main.deck == nil && main.session == nil && web.calls.count == 1 && network.requests(to: "/deck.html").count == 1,
          "Open and Return both stop at API denial despite a local copy, without password, object fetch or playback")
    denied = false
    network.holdWhen = { $0.url?.path == "/api/v1/decks/reader/files" }
    let late = Task { await openSelection(useReturn: false) }
    await waitUntil { network.pending != nil }
    network.holdWhen = nil
    check(network.pending != nil, "the server open waits for a fresh manifest")
    _ = await account.signOut()
    network.pending?.resume()
    await late.value
    check(main.deck == nil && gallery.rows.isEmpty && network.requests(to: "/deck.html").count == 1 && alerts.count == 2,
          "a late grant cannot reopen a cached working copy after logout")
    check(await opener.openRecent(id: deck.id), "the explicit local copy remains available offline")
    check(main.deck.map { NoteOverrides.text(for: $0, at: 0) } == "My private script",
          "the local copy keeps its script after logout")
    main.closeDeck()
}

@MainActor
func checkCatalogTransfers() async throws {
    let network = FakeTransport(), web = FakeWeb()
    let account = makeSession(network, web, FakeStore())
    let target = try PublishTarget(slug: "cover", customer: "acme")
    let root = target.address(sessionBase)
    let item = HomePublication(target: target, title: "Cover", root: root, viewer: root.appendingPathComponent("index.html"))
    var objects = [
        "index.html": Data(#"<a class="block-card" href="first.html">First</a><a class="block-card" href="second.html">Second</a>"#.utf8),
        "first.html": Data(#"<div class="slide"><img src="hero.png"><video src="movie.mp4"></video></div><div class="slide"><img src="later.png"></div>"#.utf8),
        "second.html": Data("Another block".utf8), "hero.png": Data("Hero".utf8),
        "later.png": Data("Later".utf8), "movie.mp4": Data("Movie".utf8),
        ".gitignore": Data("*.log".utf8), ".assets/a.png": Data("Hidden".utf8),
    ]
    var extraPath: String?
    var manifests = 0, details = 0
    var objectRequests = [String]()
    var objectStatus = 200
    var denyRenewal = false, changeRevision = false
    network.handler = platform { request in
        guard let url = request.url else { throw Unreachable() }
        if url.path == "/oauth2/token" { return (200, homeToken("reader")) }
        if url.host == "test.s3.amazonaws.com" {
            let path = String(url.path.dropFirst())
            objectRequests.append(path)
            check(request.value(forHTTPHeaderField: "X-Remarp-Token") == nil, "renewed objects omit API credentials")
            if objectStatus != 200 || url.query == "link=1" { return (objectStatus == 200 ? 403 : objectStatus, Data()) }
            guard let data = objects[path] else { throw Unreachable() }
            return (200, data)
        }
        if url.path == "/api/v1/decks/cover" {
            details += 1
            if denyRenewal && objectRequests.count == 1 { return (403, Data()) }
            let revision = changeRevision && objectRequests.count == 1 ? 2 : 1
            return (200, try JSONSerialization.data(withJSONObject: ["customer": "acme", "slug": "cover",
                "entry": "index.html", "headRev": revision]))
        }
        guard url.path == "/api/v1/decks/cover/files" else { throw Unreachable() }
        manifests += 1
        var files: [[String: Any]] = objects.map { path, data in
            ["path": path, "sha256": sha256Hex(data), "size": data.count,
             "url": "https://test.s3.amazonaws.com/\(path)?link=\(manifests)"]
        }
        if let extraPath {
            files.append(["path": extraPath, "sha256": sha256Hex(Data()), "size": 0,
                          "url": "https://test.s3.amazonaws.com/extra"])
        }
        return (200, try JSONSerialization.data(withJSONObject: ["rev": url.query == "rev=2" ? 2 : 1, "files": files]))
    }
    approve(web)
    try await account.signIn()
    let publisher = try Publisher(account, transport: network, current: { true })
    let server = try await CoreBridge.call("viewer_root", [:]) as? [String: String]
    guard let cache = server?["root"] else { throw Unreachable() }
    func staged() throws -> Set<String> { Set(try FileManager.default.contentsOfDirectory(atPath: cache)) }
    let before = try staged()
    var preview: PublicationViewer? = try await publisher.viewer(item, cover: true)
    check(preview != nil && manifests == 2 && details == 2 && objectRequests == ["index.html", "index.html", "first.html", "hero.png"],
          "one renewed link and only the first block and first-slide artwork are fetched for the cover")
    preview = nil
    check(try staged() == before, "releasing the preview removes its files")
    objectRequests = []
    objects["hero.png"] = Data(repeating: 0, count: 5 << 20)
    do {
        _ = try await publisher.viewer(item, cover: true)
        check(false, "the preview refuses an oversized asset")
    } catch Publisher.TransferError.coverLimit {
        check(try staged() == before && !objectRequests.contains("hero.png"), "cover limits apply before the GET and clean partial files")
    }
    objectRequests = []
    do {
        let full = try await publisher.viewer(item, cover: false)
        check(Set(objectRequests) == Set(objects.keys.filter { !$0.hasPrefix(".") }) &&
              FileManager.default.fileExists(atPath: full.directory.appendingPathComponent("movie.mp4").path) &&
              !FileManager.default.fileExists(atPath: full.directory.appendingPathComponent(".gitignore").path),
              "direct playback keeps the complete publication outside the cover budget, without dot files")
    }
    for path in ["../escape", "img/../../escape", "./x", "img//x", "/x", ".hidden/../x", "img\\x", "c:x"] {
        extraPath = path
        objectRequests = []
        do {
            _ = try await publisher.viewer(item, cover: false)
            check(false, "an unsafe path stays refused: \(path)")
        } catch CoreError.failed {
            check(objectRequests.isEmpty, "an unsafe path is refused before any object is fetched: \(path)")
        }
    }
    extraPath = nil
    objectRequests = []
    objectStatus = 404
    let attempts = manifests
    do {
        _ = try await publisher.viewer(item, cover: false)
        check(false, "a missing object cannot start playback")
    } catch Publisher.TransferError.objectUnavailable {
        check(manifests == attempts + 2 && objectRequests.count == 2, "one retry per transfer and a file-specific error after two 404s")
    }
    objectRequests = []
    objectStatus = 403
    denyRenewal = true
    do {
        _ = try await publisher.viewer(item, cover: true)
        check(false, "revoked read permission cannot renew the file")
    } catch AccountError.server(403) {
        check(objectRequests.count == 1 && web.calls.count == 1, "API denial stops renewal without a password prompt")
    }
    denyRenewal = false
    changeRevision = true
    objectRequests = []
    do {
        _ = try await publisher.viewer(item, cover: true)
        check(false, "a different revision cannot supply the replacement object")
    } catch Publisher.TransferError.changed {
        check(objectRequests.count == 1, "a revision change stops before mixing files")
    }
    changeRevision = false
    objectStatus = 200
    network.holdWhen = { $0.url?.path == "/first.html" }
    let cancelled = Task { try await publisher.viewer(item, cover: true) }
    await waitUntil { network.pending != nil }
    check(network.pending != nil, "cover cancellation interrupts a partially staged preview")
    cancelled.cancel()
    network.holdWhen = nil
    network.pending?.resume()
    do {
        _ = try await cancelled.value
        check(false, "cancelled cover unexpectedly succeeded")
    } catch is CancellationError {
        check(try staged() == before, "failed and cancelled viewers release partial snapshots")
    }
}

@MainActor
private func checkCustomerGrantRefresh() async throws {
    let network = FakeTransport(), web = FakeWeb()
    let session = makeSession(network, web, FakeStore())
    var groups = ["admins"]
    network.handler = platform { request in
        if request.url?.path == "/oauth2/token" {
            return (200, tokenResponse(exp: Date().timeIntervalSince1970 + 900, refresh: "fake", groups: groups))
        }
        return (200, Data(#"{"customers":[{"name":"acme"}]}"#.utf8))
    }
    approve(web)
    try await session.signIn()
    let controller = MainWindowController(rememberLayout: false)
    controller.setAccount(session.state)
    session.onChange = { state in controller.setAccount(state) }
    let publisher = try Publisher(session, transport: network, current: { true })
    let window = NSWindow(contentViewController: NSHostingController(rootView: CustomerSettings(publisher: publisher) {}))
    window.orderFront(nil)
    defer { window.orderOut(nil) }
    let path = "/api/v1/customers"
    await waitUntil { network.requests(to: path).count == 1 }
    groups = ["admins", "other"]
    _ = try await session.refresh()
    await waitUntil { network.requests(to: path).count == 2 }
    check(network.requests(to: path).count == 2, "same-owner grant change reloads open customer settings")
    controller.setAccount(.signedOut)
    await Task.yield()
    check(network.requests(to: path).count == 2, "sign-out clears customer settings without a new request")
}
