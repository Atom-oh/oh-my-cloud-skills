import Foundation

/// The recent rows the home lists: working copies (imported files, HTML and folders) and web
/// addresses. An id starting with `url:` is an address (ImportController.refreshRecent).
struct HomeRecents: Equatable {
    enum Filter: Int, CaseIterable {
        case all, copies, links
        var title: String { ["모두", "작업본", "URL"][rawValue] }
    }

    let items: [RecentItem]

    init(_ items: [RecentItem]) { self.items = items }

    static func isLink(_ id: String) -> Bool { id.hasPrefix("url:") }

    func rows(_ filter: Filter) -> [RecentItem] {
        switch filter {
        case .all: return items
        case .copies: return items.filter { !Self.isLink($0.id) }
        case .links: return items.filter { Self.isLink($0.id) }
        }
    }

    /// The title without the globe the recent menus put before an address.
    static func title(_ item: RecentItem) -> String {
        isLink(item.id) && item.title.hasPrefix("🌐 ") ? String(item.title.dropFirst(2)) : item.title
    }

    /// The address of a URL row, or nil for a working copy.
    static func address(_ item: RecentItem) -> String? {
        isLink(item.id) ? String(item.id.dropFirst(4)) : nil
    }

    static func kind(_ item: RecentItem) -> String { isLink(item.id) ? "URL" : "작업본" }

    /// "오늘 14:05", "어제 09:30" or "3월 2일 14:05" (with the year when it is not this year).
    static func when(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let time = DateFormatter()
        time.locale = Locale(identifier: "ko_KR")
        time.calendar = calendar
        time.timeZone = calendar.timeZone
        time.dateFormat = "HH:mm"
        if calendar.isDate(date, inSameDayAs: now) { return "오늘 " + time.string(from: date) }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "어제 " + time.string(from: date)
        }
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        time.dateFormat = sameYear ? "M월 d일 HH:mm" : "yyyy년 M월 d일"
        return time.string(from: date)
    }
}

/// Which audience of the signed-in user's server decks the home shows.
enum HomeAudience: Int, CaseIterable {
    case all, everyone, customer
    var title: String { ["모두", "전체 공개", "고객 전용"][rawValue] }

    func includes(_ deck: PublishDirectory.Deck) -> Bool {
        switch self {
        case .all: return true
        case .everyone: return deck.customer == nil
        case .customer: return deck.customer != nil
        }
    }

    static func label(_ deck: PublishDirectory.Deck) -> String {
        deck.customer.map { "고객 전용 · " + $0 } ?? "전체 공개"
    }
}

/// The signed-in user's own published decks, as the home lists them. The list belongs to one
/// account (its `sub`): any other sign-in state, or another account, clears it at once, and a
/// reply to a request made before that is dropped. It never signs in by itself.
@MainActor final class HomeServerList {
    enum Phase: Equatable {
        /// Not signed in: there is no list to show.
        case signedOut
        case signingIn
        /// Signed in; nothing asked yet (the home was not shown).
        case idle
        /// The first request for this account is running and there are no rows.
        case loading
        case loaded
        /// The last request failed; rows from an earlier request of the same account stay.
        case failed(String)
        /// The last request could not reach the server.
        case offline(String)
    }

    private(set) var phase: Phase = .signedOut
    private(set) var decks: [PublishDirectory.Deck] = []
    /// A request is running (rows, if any, are from the previous one).
    private(set) var refreshing = false
    /// The account the rows belong to.
    private(set) var account: String?
    /// Bumped by every reset and request; a reply for an older value is ignored.
    private(set) var epoch = 0
    private var running: Task<Void, Never>?

    /// The owned decks of the signed-in account (Publisher.ownedDecks); set by the app delegate.
    var fetch: (@MainActor () async throws -> [PublishDirectory.Deck])?
    var onChange: (() -> Void)?

    /// Follow the account. True when the list belongs to a new account and should be loaded.
    /// A token refresh reports the same account again and keeps the rows.
    @discardableResult
    func accountChanged(_ state: AccountSession.State) -> Bool {
        switch state {
        case .signedIn(let claims):
            guard claims.sub != account else { return false }
            reset(.idle)
            account = claims.sub
            onChange?()
            return true
        case .signingIn:
            reset(.signingIn)
        case .signedOut:
            reset(.signedOut)
        }
        onChange?()
        return false
    }

    private func reset(_ next: Phase) {
        epoch += 1
        running?.cancel()
        running = nil
        decks = []
        account = nil
        refreshing = false
        phase = next
    }

    /// Ask for the list again. Rows of the same account stay until the reply replaces them.
    @discardableResult
    func load() -> Task<Void, Never>? {
        guard let owner = account, let fetch else { return nil }
        epoch += 1
        let mine = epoch
        running?.cancel()
        refreshing = true
        if decks.isEmpty { phase = .loading }
        onChange?()
        let task = Task { @MainActor [weak self] in
            let result: Result<[PublishDirectory.Deck], Error>
            do { result = .success(try await fetch()) } catch { result = .failure(error) }
            guard let self, mine == self.epoch, self.account == owner else { return }
            self.refreshing = false
            self.running = nil
            switch result {
            case .success(let rows):
                self.decks = rows
                self.phase = .loaded
            case .failure(let error):
                // A cancelled request was replaced by a newer one, which owns the state.
                if error is CancellationError { return }
                self.phase = Self.describe(error)
            }
            self.onChange?()
        }
        running = task
        return task
    }

    func rows(search: String, audience: HomeAudience) -> [PublishDirectory.Deck] {
        decks.filter { audience.includes($0) && $0.matchesLibrarySearch(search) }
    }

    /// Korean text for a failed request; never echoes server or system text.
    static func describe(_ error: Error) -> Phase {
        if let url = error as? URLError {
            switch url.code {
            case .notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost,
                 .cannotConnectToHost, .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff:
                return .offline("서버에 연결할 수 없습니다. 인터넷 연결을 확인한 다음 새로고침하세요.")
            default:
                return .failed("서버에서 목록을 받지 못했습니다. 잠시 후 새로고침하세요.")
            }
        }
        switch error as? AccountError {
        case .notSignedIn?: return .failed("로그인이 끝났습니다. 다시 로그인하세요.")
        case .server(401)?: return .failed("로그인이 끝났습니다. 다시 로그인하세요.")
        case .server(403)?: return .failed("발표자료 목록을 볼 권한이 없습니다. 관리자에게 문의하세요.")
        case .server(let code)?: return .failed("서버가 목록을 보내지 못했습니다 (HTTP \(code)). 잠시 후 새로고침하세요.")
        case nil: break
        }
        if error is AuthError || error is DecodingError {
            return .failed("서버 응답 형식을 확인할 수 없습니다. 관리자에게 문의하세요.")
        }
        return .failed("목록을 불러오지 못했습니다. 새로고침하세요.")
    }
}
