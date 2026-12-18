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
