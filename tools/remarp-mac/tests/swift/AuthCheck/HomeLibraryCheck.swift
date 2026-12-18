// The home: recent rows and the signed-in user's server decks, against a synthetic platform API
// (fakes only). A list belongs to one account; signing out or switching clears it at once and a
// reply to an earlier request is dropped.
import AppKit
import Foundation

private func homeToken(_ sub: String) -> Data {
    let object: [String: Any] = [
        "id_token": jwt(["sub": sub, "name": sub == "u-1" ? "Owner" : "Other", "email": "owner@example.com",
                         "exp": Date().timeIntervalSince1970 + 900]),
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
          && HomeAudience.allCases.map(\.title) == ["모두", "전체 공개", "고객 전용"],
          "the home's filters are in Korean")
}

@MainActor
func checkHomeServerList() async throws {
    let network = FakeTransport(), web = FakeWeb()
    let session = makeSession(network, web, FakeStore())
    var sub = "u-1"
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
        case "/api/v1/workspace":
            return (200, try JSONSerialization.data(withJSONObject: ["canPublish": true, "decks": workspace]))
        default: return (200, Data("{}".utf8))
        }
    }
    approve(web)
    let list = HomeServerList()
    var changes = 0
    list.onChange = { changes += 1 }
    list.fetch = { try await Publisher(session, transport: network, current: { true }).ownedDecks() }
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
        return rows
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
    list.fetch = { try await Publisher(session, transport: network, current: { true }).ownedDecks() }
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
