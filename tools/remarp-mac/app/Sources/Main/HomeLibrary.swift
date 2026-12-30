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

    /// A working copy's second line: when it was last changed, and, once it has a name of its
    /// own, the original it came from, so the two are not confused.
    /// Named means the shown title is not the one the import or source gave (`sourceTitle`):
    /// an unnamed page whose title is its `<title>` shows only the time.
    static func copyDetail(_ item: RecentItem, when: String) -> String {
        guard !item.sourceTitle.isEmpty, item.title != item.sourceTitle else { return when }
        let original = item.origin.isEmpty ? item.sourceTitle : (item.origin as NSString).lastPathComponent
        guard !original.isEmpty, original != item.title else { return when }
        return "원본 " + original + " · " + when
    }

    /// "오늘 14:05", "어제 09:30" or "3월 2일 14:05" (with the year when it is not this year).
    static func when(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let time = formatter("HH:mm", calendar)
        if calendar.isDate(date, inSameDayAs: now) { return "오늘 " + time.string(from: date) }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "어제 " + time.string(from: date)
        }
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        return formatter(sameYear ? "M월 d일 HH:mm" : "yyyy년 M월 d일", calendar).string(from: date)
    }

    /// One formatter per format, calendar and time zone, reused for every row (main thread only).
    private static var formatters: [String: DateFormatter] = [:]

    private static func formatter(_ format: String, _ calendar: Calendar) -> DateFormatter {
        let key = "\(format)|\(calendar.identifier)|\(calendar.timeZone.identifier)"
        if let cached = formatters[key] { return cached }
        let made = DateFormatter()
        made.locale = Locale(identifier: "ko_KR")
        made.calendar = calendar
        made.timeZone = calendar.timeZone
        made.dateFormat = format
        formatters[key] = made
        return made
    }
}

/// Which audience of the signed-in user's server decks the home shows.
enum HomeAudience: Int, CaseIterable {
    case all, everyone, customer, unreleased
    var title: String { ["모두", "전체 공개", "고객 전용", "비공개"][rawValue] }

    func includes(_ deck: PublishDirectory.Deck) -> Bool {
        switch self {
        case .all: return true
        case .everyone: return deck.customer == nil
        case .customer: return deck.customer != nil
        case .unreleased: return deck.unreleased == true
        }
    }

    static func label(_ deck: PublishDirectory.Deck) -> String {
        let audience = deck.customer.map { "고객 전용 · " + $0 } ?? "전체 공개"
        return deck.unreleased == true ? "비공개 (공개한 뒤 \(audience))" : audience
    }
}

/// The deletion confirmation of one server deck, as the app and the checks show it: true only
/// when the user chose 삭제.
@MainActor enum ServerDeckDeletionPrompt {
    static func confirm(_ deck: PublishDirectory.Deck, baseURL: URL, changed: String? = nil) -> Bool {
        guard let target = try? PublishTarget(slug: deck.slug, customer: deck.customer) else { return false }
        var message = ServerDeckDeletion.explanation(title: deck.title, address: target.address(baseURL).absoluteString,
                                                     audience: HomeAudience.label(deck), revision: deck.headRev)
        if let changed { message = changed + "\n\n" + message }
        return Dialogs.confirmDeletion(ServerDeckDeletion.title(deck.title), message)
    }
}

/// The confirmation before a private deck becomes public: true only when the user chose 공개.
@MainActor enum ServerDeckReleasePrompt {
    static func title(_ deck: PublishDirectory.Deck) -> String { "‘\(deck.title)’ 자료를 공개할까요?" }

    static func explanation(_ deck: PublishDirectory.Deck, address: URL) -> String {
        let readers = deck.customer.map { "고객 전용 · \($0) (고객 비밀번호 보유자 열람)" } ?? PublishFolder.everyone.name
        return "공개 범위 · \(readers)\n주소 · \(address.absoluteString)\n버전 · \(deck.headRev)\n\n" +
            "바로 주소가 열리고 목록과 검색에 나타납니다. 공개한 자료는 다시 비공개로 바꿀 수 없습니다."
    }

    static func confirm(_ deck: PublishDirectory.Deck, baseURL: URL) -> Bool {
        guard let target = try? PublishTarget(slug: deck.slug, customer: deck.customer) else { return false }
        // As for a deletion, 취소 is the default: this cannot be undone either.
        return Dialogs.confirmDeletion(title(deck), explanation(deck, address: target.address(baseURL)), ok: "공개")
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
    private(set) var drafts: [PublishDirectory.Draft] = []
    private var workspaceRead: Task<PublishDirectory, Error>?
    private(set) var readingWorkspace = false

    /// Skip known non-publishers without waiting for the optional
    /// public folder service. Follow a replacement read for the same account.
    func shouldRequestCustomerCatalog() async -> Bool? {
        guard let owner = account else { return nil }
        while let read = workspaceRead {
            let listing = try? await read.value
            guard !Task.isCancelled, owner == account else { return nil }
            if workspaceRead == read {
                // When workspace is unavailable the authenticated customer endpoint
                // enforces the same publisher/admin gate (403 means public only).
                guard let listing else { return true }
                return listing.canPublish || listing.isAdmin
            }
        }
        return nil
    }

    /// A request is running (rows, if any, are from the previous one).
    private(set) var refreshing = false
    /// The account the rows belong to.
    private(set) var account: String?
    /// Bumped by every reset and request; a reply for an older value is ignored.
    private(set) var epoch = 0
    private(set) var folderLookup = PublishDirectory.FolderLookup.unsupported
    var fetchFolders: (@MainActor () async throws -> PublishDirectory.FolderLookup)?
    private var changingFolders = false
    private var running: Task<Void, Never>?

    /// The owned decks and workspace permissions (Publisher.ownedLibrary); set by the app delegate.
    var fetch: (@MainActor () async throws -> PublishDirectory)?
    /// Change one deck's listed title for the account named (Publisher.rename); set by the app
    /// delegate. Its requests stop once `isCurrent(owner)` turns false.
    var patchTitle: (@MainActor (_ deck: PublishDirectory.Deck, _ title: String, _ owner: String) async throws -> Publisher.RenameResult)?
    /// Delete one deck of the account named (Publisher.delete); set by the app delegate. Its
    /// requests stop once `isCurrent(owner)` turns false.
    var removeDeck: (@MainActor (_ deck: PublishDirectory.Deck, _ owner: String) async throws -> Void)?
    /// Make one private deck of the account named public (Publisher.release); set by the app delegate.
    var releaseDeck: (@MainActor (_ deck: PublishDirectory.Deck, _ owner: String) async throws -> PublishDirectory.Deck)?
    var onChange: (() -> Void)?
    var onReloadCatalog: (() -> Void)?
    var onRenamePublication: ((PublishDirectory.Deck, String) -> Void)?
    var onDeletePublication: ((PublishDirectory.Deck) -> Void)?
    var onResetCatalog: (() -> Void)?
    private var grants = Set<String>()
    /// Private lists on disk, per account (installed at launch); nil keeps them in memory only.
    var accountCache: HomeAccountCache?
    /// The store of the account that owns the rows. It opens only when the session reports that
    /// account signed in, and closes with every reset.
    private(set) var store: HomeAccountStore?
    /// `decks` came from the account's store and no reply of this launch has replaced them yet.
    private var decksFromStore = false
    private func storeLibrary() { store?.saveLibrary(decks, folders: topics) }
    /// The slug of the deck being deleted, so a second request for any deck waits.
    private(set) var deleting: String?

    /// Why a title change stopped: the account changed or signed out while it ran.
    static let renameStale = "로그인한 계정이 바뀌어 제목 변경을 멈췄습니다. 홈의 내 서버 발표자료에서 다시 선택하세요."
    /// Why a deletion stopped before its request: the account changed or signed out.
    static let deleteStale = "로그인 상태나 계정이 바뀌어 삭제를 멈췄습니다. 게시본은 삭제되지 않았습니다. 다시 로그인한 다음 홈의 내 서버 발표자료에서 다시 선택하세요."
    static let deleteNotListed = "목록에서 이 자료를 찾을 수 없습니다. 새로고침한 다음 다시 선택하세요."
    static let deleteBusy = "다른 자료를 삭제하는 중입니다. 끝난 다음 다시 시도하세요."

    /// The alert title for a failed deletion: an unknown outcome, a deletion whose cleanup is
    /// unconfirmed, or a deletion that did not happen (every other reason, including an account
    /// change before the request was sent).
    static func deleteFailureTitle(_ reason: String) -> String {
        switch reason {
        case Publisher.deleteUnconfirmed, Publisher.deleteInterrupted: return "삭제 결과를 확인하지 못했습니다"
        case Publisher.deleteCleanupUnconfirmed: return "게시본은 삭제했지만 정리를 확인하지 못했습니다"
        default: return "게시본을 삭제하지 않았습니다"
        }
    }

    /// True while `owner` still owns the rows.
    func isCurrent(_ owner: String) -> Bool { account == owner }

    /// Change the listed title of `deck`, one of this account's rows. The reply is used only
    /// while the same account still owns the list; the row takes the new title at once and the
    /// list is then read again from the server. Its address, audience, folder and version stay.
    /// A failed request also reads the list again (the server may have saved the title before it
    /// failed), so a row never keeps a title the server no longer has.
    func rename(_ deck: PublishDirectory.Deck, to title: String) async throws -> Publisher.RenameResult {
        guard let owner = account, let patchTitle else { throw AccountError.notSignedIn }
        if let problem = ServerDeckTitle.problem(title) { throw CoreError.failed(problem) }
        guard decks.contains(where: { $0.slug == deck.slug && $0.customer == deck.customer }) else {
            throw CoreError.failed("목록에서 이 자료를 찾을 수 없습니다. 새로고침한 다음 다시 선택하세요.")
        }
        let result: Publisher.RenameResult
        do {
            result = try await patchTitle(deck, title, owner)
        } catch {
            if account == owner, !(error is CancellationError) { load(refreshCatalog: false) }
            throw error
        }
        // An answer for an account that is no longer signed in never changes this list.
        guard account == owner else { throw CoreError.failed(Self.renameStale) }
        if let index = decks.firstIndex(where: { $0.slug == deck.slug && $0.customer == deck.customer }) {
            let row = decks[index]
            decks[index] = PublishDirectory.Deck(slug: row.slug, customer: row.customer, title: result.deck.title, headRev: row.headRev,
                                                 owned: row.owned, editable: row.editable, takenDown: row.takenDown,
                                                 folderId: row.folderId, folderRevision: row.folderRevision,
                                                 unreleased: row.unreleased)
            decks.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            storeLibrary()
            onChange?()
        }
        onRenamePublication?(deck, result.deck.title)
        load(refreshCatalog: false)
        return result
    }

    static let releaseStale = "로그인한 계정이나 목록이 바뀌어 공개를 멈췄습니다. 홈의 내 게시본 관리에서 상태를 확인하고 다시 선택하세요."

    /// Make `deck` public, exactly as the list shows it: a row that changed since the confirmation is
    /// not sent. Whatever the outcome, the list and the catalog are read again.
    func release(_ deck: PublishDirectory.Deck) async throws {
        guard let owner = account, let releaseDeck else { throw AccountError.notSignedIn }
        // Cancelled means signing out: this account's lists are not asked for again.
        defer { if account == owner, !Task.isCancelled { load() } }
        guard decks.contains(deck) else { throw CoreError.failed(Self.releaseStale) }
        let released = try await releaseDeck(deck, owner)
        guard account == owner else { throw CoreError.failed(Self.releaseStale) }
        if let index = decks.firstIndex(of: deck) {
            decks[index] = released
            storeLibrary()
            onChange?()
        }
    }

    /// Delete `deck`, one of this account's own rows, exactly as the list shows it (the same
    /// address, audience, title and version the confirmation named): a row that changed since is
    /// refused as `Publisher.DeleteStale`, and a row not owned is never sent. One deletion runs at
    /// a time. Success removes the row at once while the same account still owns the list, then
    /// reads the list again. A failure reads the list again and waits for it, so the caller can ask
    /// again about the server's current row; a reply for another account never changes the list.
    func delete(_ deck: PublishDirectory.Deck) async throws {
        guard let owner = account, let removeDeck else { throw AccountError.notSignedIn }
        guard deleting == nil else { throw CoreError.failed(Self.deleteBusy) }
        guard deck.owned == true else { throw CoreError.failed(Publisher.deleteNotOwner) }
        guard let row = decks.first(where: { $0.slug == deck.slug && $0.customer == deck.customer }) else {
            throw CoreError.failed(Self.deleteNotListed)
        }
        // The list already holds a newer row for this deck (read by this account since the
        // confirmation): that row is the one to confirm again.
        guard row == deck else { throw Publisher.DeleteStale(revision: row.headRev, current: row, reloaded: true) }
        deleting = deck.slug
        defer { deleting = nil }
        do {
            try await removeDeck(deck, owner)
        } catch let stale as Publisher.DeleteStale {
            // Confirm again only about a row this account's own new read returned.
            guard account == owner else { throw stale }
            let read = await reload(owner)
            let current = read ? decks.first(where: { $0.slug == deck.slug && $0.customer == deck.customer }) : nil
            throw Publisher.DeleteStale(revision: stale.revision, current: current, reloaded: read)
        } catch {
            if account == owner, !(error is CancellationError) { await load(refreshCatalog: false)?.value }
            throw error
        }
        guard account == owner else { return }
        if let index = decks.firstIndex(where: { $0.slug == deck.slug && $0.customer == deck.customer }) {
            decks.remove(at: index)
            storeLibrary()
            onChange?()
        }
        onDeletePublication?(deck)
        load(refreshCatalog: false)
    }

    /// Read the list again and wait for it. True only when this very request succeeded for
    /// `owner`: not replaced by a newer request, not failed, and no other account in between.
    private func reload(_ owner: String) async -> Bool {
        guard let task = load() else { return false }
        let mine = epoch
        await task.value
        return mine == epoch && account == owner && phase == .loaded
    }

    /// Send deletions through `session`, as `renameThrough` sends title changes.
    func deleteThrough(_ session: AccountSession, transport: HTTPTransport) {
        removeDeck = { [weak self] deck, owner in
            guard case .signedIn(let claims) = session.state, claims.sub == owner else { throw AccountError.notSignedIn }
            let publisher = try Publisher(session, transport: transport, stale: HomeServerList.deleteStale) {
                self?.isCurrent(owner) == true
            }
            try await publisher.delete(deck)
        }
    }

    /// Send releases through `session`, as `renameThrough` sends title changes.
    func releaseThrough(_ session: AccountSession, transport: HTTPTransport) {
        releaseDeck = { [weak self] deck, owner in
            guard case .signedIn(let claims) = session.state, claims.sub == owner else { throw AccountError.notSignedIn }
            let publisher = try Publisher(session, transport: transport, stale: HomeServerList.releaseStale) {
                self?.isCurrent(owner) == true
            }
            return try await publisher.release(deck)
        }
    }

    /// Send title changes through `session`: each one belongs to the account that owns the list,
    /// and its requests stop when another account signs in or the user signs out.
    func renameThrough(_ session: AccountSession, transport: HTTPTransport) {
        patchTitle = { [weak self] deck, title, owner in
            guard case .signedIn(let claims) = session.state, claims.sub == owner else { throw AccountError.notSignedIn }
            let publisher = try Publisher(session, transport: transport, stale: HomeServerList.renameStale) {
                self?.isCurrent(owner) == true
            }
            return try await publisher.rename(deck, to: title)
        }
    }

    /// Follow the account. True when the list belongs to a new account and should be loaded.
    /// A token refresh reports the same account again and keeps the rows.
    @discardableResult
    func accountChanged(_ state: AccountSession.State) -> Bool {
        switch state {
        case .signedIn(let claims):
            let next = Set(claims.groups)
            guard claims.sub != account || grants != next else { return false }
            grants = next
            reset(.idle)
            account = claims.sub
            // The session confirmed this account: its stored lists show while the server is asked
            // again. Opening removes other accounts' folders and, after a grant change, this
            // account's customer entries.
            if let accountCache {
                let started = ProcessInfo.processInfo.systemUptime
                let opened = accountCache.open(claims.sub, grants: next)
                store = opened
                drafts = opened.drafts() ?? []
                if let library = opened.library() {
                    decks = library.decks
                    if let folders = library.folders { folderLookup = .loaded(folders) }
                    decksFromStore = true
                }
                let count = drafts.count, published = decks.count
                HomeMetrics.log.info("account.cache drafts=\(count) decks=\(published) ms=\(HomeMetrics.milliseconds(since: started))")
            }
            onChange?()
            return true
        case .signingIn:
            // A sign-in in progress keeps the stored lists: it may be cancelled back to the same account.
            reset(.signingIn)
        case .signedOut:
            // The stored lists follow the session, not this state (HomeAccountCache.sessionChanged).
            reset(.signedOut)
        }
        onChange?()
        return false
    }

    private func reset(_ next: Phase) {
        // An anonymous sign-in attempt and its cancellation own no private rows.
        if account != nil || next == .idle { onResetCatalog?() }
        epoch += 1
        running?.cancel()
        running = nil
        decks = []
        decksFromStore = false
        drafts = []
        workspaceRead?.cancel()
        workspaceRead = nil
        readingWorkspace = false
        folderLookup = .unsupported
        account = nil
        store = nil
        refreshing = false
        phase = next
    }

    /// Ask for the list again. Rows of the same account stay until the reply replaces them.
    @discardableResult
    func load(refreshCatalog: Bool = true) -> Task<Void, Never>? {
        guard let owner = account, let fetch else { return nil }
        readingWorkspace = true
        if refreshCatalog { onReloadCatalog?() }
        epoch += 1
        let mine = epoch
        running?.cancel()
        workspaceRead?.cancel()
        let read = Task { try await fetch() }
        workspaceRead = read
        refreshing = true
        if phase == .idle || (decks.isEmpty && topics == nil) { phase = .loading }
        onChange?()
        let task = Task { @MainActor [weak self] in
            let result = await read.result
            guard let self, mine == self.epoch, self.account == owner else { return }
            self.readingWorkspace = false
            switch result {
            case .success(let listing):
                self.decks = listing.decks
                self.decksFromStore = false
                let organizes = listing.canPublish || listing.isAdmin
                if !organizes { self.folderLookup = .unsupported }
                self.storeLibrary()
                self.drafts = (listing.drafts ?? []).sorted {
                    $0.updatedAt == $1.updatedAt ? $0.slug < $1.slug : $0.updatedAt > $1.updatedAt
                }
                self.store?.saveDrafts(self.drafts)
                self.phase = .loaded
                if organizes, let fetchFolders = self.fetchFolders {
                    // The owned rows are usable immediately, even if the optional folder service stalls.
                    if self.topics == nil { self.folderLookup = .unsupported }
                    self.onChange?()
                    do {
                        let lookup = try await fetchFolders()
                        guard mine == self.epoch, self.account == owner else { return }
                        self.folderLookup = lookup
                        self.storeLibrary()
                    } catch {
                        guard mine == self.epoch, self.account == owner else { return }
                        if case .offline(let reason) = Self.describe(error), self.topics != nil {
                            self.phase = .offline(reason)
                        } else {
                            self.folderLookup = .failed("주제 폴더를 불러오지 못했습니다. 새로고침하세요.")
                        }
                    }
                } else {
                    self.folderLookup = .unsupported
                }
            case .failure(let error):
                self.drafts = []
                // The server refused this account's list: the stored one goes too. Other
                // failures keep it for the next launch.
                if error as? AccountError == .server(401) || error as? AccountError == .server(403) {
                    self.store?.removeDrafts()
                    self.store?.removeLibrary()
                    if self.decksFromStore {
                        self.decks = []
                        self.folderLookup = .unsupported
                    }
                }
                self.phase = Self.describe(error)
            }
            self.refreshing = false
            self.running = nil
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

extension HomeServerList {
    enum FolderChange: Equatable {
        case create(String)
        case move(PublishDirectory.Deck, PublishFolder)
    }

    var topics: [PublishDirectory.Folder]? {
        guard case .loaded(let folders) = folderLookup else { return nil }
        return folders
    }

    var canOrganize: Bool {
        account != nil && topics != nil && phase == .loaded && !refreshing && !changingFolders && deleting == nil
    }

    func name(of folder: PublishFolder) -> String {
        switch folder {
        case .everyone: return PublishChoice.unfiled
        case .topic(let id): return topics?.first { $0.id == id }?.name ?? id
        default: return folder.name
        }
    }

    func destinations(for deck: PublishDirectory.Deck) -> [PublishFolder] {
        guard canOrganize, let topics, deck.owned == true, deck.customer == nil, deck.available,
              deck.headRev > 0, decks.contains(deck), (try? PublishTarget(slug: deck.slug, customer: nil)) != nil
        else { return [] }
        return ([PublishFolder.everyone] + topics.map { .topic($0.id) }).filter { $0 != PublishFolder(deck) }
    }

    /// A dialog, drag and write all refer to the same read of the same account. A refresh
    /// supersedes that read, even when a user signs back in with the same subject.
    func organize(_ change: FolderChange, epoch expected: Int, session: AccountSession,
                  transport: HTTPTransport) async throws -> String {
        let stale = CoreError.failed("계정이나 목록이 바뀌었습니다. 새로고침한 다음 다시 선택하세요.")
        guard canOrganize, epoch == expected, case .signedIn(let claims) = session.state,
              account == claims.sub else { throw stale }
        if case .move(let deck, let folder) = change, !destinations(for: deck).contains(folder) { throw stale }
        let publisher = try Publisher(session, transport: transport, stale: stale.localizedDescription) { [weak self] in
            self?.epoch == expected
        }
        changingFolders = true
        defer {
            changingFolders = false
            if epoch == expected { load(refreshCatalog: false) }
            else { onChange?() }
        }
        switch change {
        case .create(let name):
            let created = try await publisher.createFolder(name)
            return "전체 공개에서 ‘\(created.name)’ 폴더를 사용할 수 있습니다."
        case .move(let deck, let folder):
            let id: String?
            switch folder {
            case .everyone: id = nil
            case .topic(let value): id = value
            default: throw stale
            }
            // The general publish browser also handles shared editable decks. Home requires
            // a fresh ownership check against exactly the row the user confirmed.
            guard try await publisher.ownedDecks().contains(deck) else { throw stale }
            let result = try await publisher.classify(deck, to: id)
            if result == .listingDelayed {
                return "폴더를 옮겼습니다. 웹 공개 목록에는 조금 늦게 반영됩니다."
            }
            return "‘\(deck.title)’ 자료가 ‘\(name(of: folder))’에 있습니다."
        }
    }
}
