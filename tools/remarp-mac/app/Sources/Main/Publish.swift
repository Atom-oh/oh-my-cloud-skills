import AppKit
import os
import CryptoKit

/// API tokens and signed PUTs must never follow a redirect into a deck or another origin.
final class PlatformNetwork: NSObject, URLSessionTaskDelegate {
    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 30
        return URLSession(configuration: config, delegate: PlatformNetwork(), delegateQueue: nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct PublishTarget: Codable, Equatable {
    let slug: String
    let customer: String?
    /// The topic folder of a public deck. It classifies the deck and is never part of its address.
    /// Optional so that a target saved by an earlier version still decodes.
    let folder: String?

    // Platform api/src/slug.ts, restricted to names that match the slug format.
    private static let reserved: Set<String> = [
        "api", "assets", "hub", "download", "static", "meta", "decks", "blobs", "login", "admin", "mac",
        "common", "architecture-diagrams", "eks-capabilities"
    ]

    init(slug: String, customer: String?, folder: String? = nil) throws {
        for name in [slug, customer].compactMap({ $0 }) {
            guard !Self.reserved.contains(name) else { throw CoreError.failed("예약된 경로입니다. 다른 경로를 입력하세요.") }
            guard name.range(of: #"\A[a-z0-9][a-z0-9-]{1,62}\z"#, options: .regularExpression) != nil else {
                throw CoreError.failed("경로는 영문 소문자 또는 숫자로 시작하는 2~63자의 영문 소문자, 숫자, 하이픈만 허용합니다.")
            }
        }
        if let folder {
            guard customer == nil else { throw CoreError.failed("고객 전용 덱은 주제 폴더에 넣을 수 없습니다.") }
            guard PublishDirectory.Folder.valid(folder) else {
                throw CoreError.failed("주제 폴더 정보가 올바르지 않습니다. 모든 폴더에서 다시 선택하세요.")
            }
        }
        self.slug = slug
        self.customer = customer
        self.folder = folder
    }

    func address(_ base: URL) -> URL {
        let root = customer.map { base.appendingPathComponent($0) } ?? base
        return root.appendingPathComponent(slug, isDirectory: true)
    }

    var scope: String { customer.map { "고객 전용 · " + $0 } ?? PublishFolder.everyone.name }

    /// The public deck list filtered to this folder. The deck itself keeps `address(_:)`.
    func folderListing(_ base: URL) -> URL? {
        guard customer == nil, let folder,
              var parts = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }
        parts.path = parts.path.hasSuffix("/") ? parts.path : parts.path + "/"
        parts.queryItems = [URLQueryItem(name: "folder", value: folder)]
        parts.fragment = nil
        return parts.url
    }
}

struct AudienceFile {
    let path: String
    let data: Data
    let hash: String

    /// `keepingData: false` walks and hashes the same files but keeps no contents: for a digest.
    static func snapshot(_ root: URL, keepingData: Bool = true) throws -> [AudienceFile] {
        guard try root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else {
            throw CoreError.failed("로컬 public 폴더에는 심볼릭 링크를 사용할 수 없습니다.")
        }
        var files = [AudienceFile]()
        var remaining = 1 << 30
        var names = Set<String>()
        func visit(_ folder: URL, _ prefix: String) throws {
            for url in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
                let info = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey, .fileSizeKey])
                let name = url.lastPathComponent.precomposedStringWithCanonicalMapping
                let path = prefix + name
                if name == ".DS_Store", info.isRegularFile == true, info.isSymbolicLink == false { continue }
                guard !name.hasPrefix(".") else {
                    throw CoreError.failed("게시할 수 없는 숨김 항목입니다.\npublic/\(path)\nFinder에서 Command + Shift + 마침표 키로 숨김 항목을 표시하고 로컬 public 폴더 밖으로 옮기세요.")
                }
                guard info.isSymbolicLink == false else {
                    throw CoreError.failed("심볼릭 링크를 로컬 public 폴더 밖으로 옮기세요.\npublic/\(path)")
                }
                guard !name.contains("\\") else {
                    throw CoreError.failed("로컬 파일 이름에서 역슬래시를 제거하세요.\npublic/\(path)")
                }
                guard names.insert(path.uppercased().lowercased()).inserted else {
                    throw CoreError.failed("대소문자나 문자 조합만 다른 로컬 파일 이름을 변경하세요.\npublic/\(path)")
                }
                if info.isDirectory == true {
                    try visit(url, path + "/")
                } else {
                    guard info.isRegularFile == true else { throw CoreError.failed("일반 파일만 게시할 수 있습니다.\npublic/\(path)") }
                    guard let size = info.fileSize else { throw CoreError.failed("파일 크기를 확인할 수 없습니다.\npublic/\(path)") }
                    guard files.count < 2000 else { throw CoreError.failed("파일이 2,000개를 초과합니다.\npublic/\(path)") }
                    guard size <= 100 << 20 else { throw CoreError.failed("파일이 100 MiB를 초과합니다.\npublic/\(path)") }
                    guard size <= remaining else { throw CoreError.failed("전체 용량이 1 GiB를 초과합니다.\npublic/\(path)") }
                    let data = try Data(contentsOf: url)
                    guard data.count == size else { throw CoreError.failed("로컬 파일이 변경되었습니다. 다시 시도하세요.\npublic/\(path)") }
                    remaining -= size
                    files.append(AudienceFile(path: path, data: keepingData ? data : Data(), hash: sha256Hex(data)))
                }
            }
        }
        try visit(root, "")
        guard files.contains(where: { $0.path == "index.html" }) else { throw CoreError.failed("로컬 public 폴더에 index.html이 없습니다.") }
        return files.sorted { $0.path < $1.path }
    }
}

/// A pending commit survives a lost response. Its UUID belongs to one manifest and one base.
struct Publication: Codable {
    var revision = 0
    var pendingID: String?
    var pendingHash: String?
    var pendingFiles: [[String: String]]?
    var publishedHash: String?

    static func load(_ url: URL, revision: Int?) throws -> Publication {
        guard let revision, FileManager.default.fileExists(atPath: url.path) else {
            return Publication(revision: revision ?? 0)
        }
        return try JSONDecoder().decode(Publication.self, from: Data(contentsOf: url))
    }

    func hasPendingRequest(at head: Int) -> Bool {
        pendingID != nil && pendingFiles != nil && pendingHash != nil &&
            (revision == head || (head > 0 && revision == head - 1))
    }
}

@MainActor final class Publisher {
    private let session: AccountSession
    private let transport: HTTPTransport
    private let generation: Int
    private let subject: String
    private let current: () -> Bool
    /// Why a request stopped when `current` turned false: publishing a draft by default.
    private let stale: String
    private(set) var outcomeUnknown = false
    private(set) var confirmedPriorRevision: Int?
    /// The `code` of the last error response, such as `folder_limit`.
    private(set) var lastErrorCode: String?

    static let draftChanged = "초안이 바뀌어 게시를 멈췄습니다. 저장한 다음 다시 게시하세요."

    init(_ session: AccountSession, transport: HTTPTransport, stale: String = Publisher.draftChanged,
         current: @escaping () -> Bool) throws {
        guard case .signedIn(let user) = session.state else { throw AccountError.notSignedIn }
        self.session = session
        self.transport = transport
        self.generation = session.generation
        self.subject = user.sub
        self.current = current
        self.stale = stale
    }

    var customerDashboard: URL {
        session.customerSettings ?? session.baseURL.appendingPathComponent("login", isDirectory: true)
    }

    var customerAdmin: Bool {
        guard case .signedIn(let user) = session.state else { return false }
        return user.groups.contains("admins")
    }

    private func checkSession() throws {
        try Task.checkCancellation()
        session.expireIfNeeded()
        guard session.generation == generation, case .signedIn(let user) = session.state,
              user.sub == subject else { throw AccountError.notSignedIn }
        guard current() else { throw CoreError.failed(stale) }
    }

    private func api(_ suffix: String, _ body: [String: Any]? = nil, method: String? = nil) async throws -> [String: Any] {
        let data = try await apiData(suffix, body, method: method)
        guard let result = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw AuthError.malformed }
        return result
    }

    func apiData(_ suffix: String, _ body: [String: Any]? = nil, method: String? = nil,
                 revision: Int? = nil, customerWrite: Bool = false) async throws -> Data {
        lastErrorCode = nil
        try checkSession()
        var token = try await session.idToken()
        for attempt in 0...1 {
            try checkSession()
            var url = session.baseURL.appendingPathComponent("api/v1/" + suffix)
            if let revision { url.append(queryItems: [URLQueryItem(name: "rev", value: String(revision))]) }
            var request = URLRequest(url: url)
            request.setValue(token, forHTTPHeaderField: "X-Remarp-Token")
            if let body {
                request.httpMethod = method ?? "POST"
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try JSONSerialization.data(withJSONObject: body, options: .sortedKeys)
            }
            request.setValue(sha256Hex(request.httpBody ?? Data()), forHTTPHeaderField: "x-amz-content-sha256")
            // Only a version commit can make the audience files live. A lost response
            // or server failure after this point requires a retry at the same URL.
            if body != nil && suffix.hasSuffix("/versions") { outcomeUnknown = true }
            let (data, response) = try await transport.send(request)
            if (400...499).contains(response.statusCode) { outcomeUnknown = false }
            try checkSession()
            if response.statusCode == 401 && attempt == 0 {
                token = try await session.refresh()
                continue
            }
            guard (200...201).contains(response.statusCode) else {
                let error = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
                lastErrorCode = (error?["code"] as? String).flatMap { $0.count <= 64 ? $0 : nil }
                if customerWrite, response.statusCode == 503, lastErrorCode == "password_not_stored" {
                    return data
                }
                throw AccountError.server(response.statusCode)
            }
            return data
        }
        throw AccountError.server(401)
    }

    /// The anonymous public catalog. With a snapshot, ask whether it changed (`If-None-Match`,
    /// or `If-Modified-Since` when the server gave no ETag); a 304 reuses the stored body.
    static func publicCatalog(base: URL, transport: HTTPTransport,
                              snapshot: HomeCatalogSnapshot? = nil) async throws -> [HomePublication] {
        let started = ProcessInfo.processInfo.systemUptime
        let interval = HomeMetrics.signposter.beginInterval("catalog.public", id: HomeMetrics.signposter.makeSignpostID())
        var source = "error", bytes = 0
        defer {
            let elapsed = HomeMetrics.milliseconds(since: started), outcome = source, size = bytes
            HomeMetrics.signposter.endInterval("catalog.public", interval, "source=\(outcome)")
            HomeMetrics.log.info("catalog.public source=\(outcome, privacy: .public) bytes=\(size) ms=\(elapsed)")
        }
        var request = URLRequest(url: base.appendingPathComponent("catalog.json"))
        // Only a stored body that still decodes may answer a 304.
        let stored = snapshot?.base == base ? snapshot?.load() : nil
        if let etag = stored?.stored.etag {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        } else if let modified = stored?.stored.lastModified {
            request.setValue(modified, forHTTPHeaderField: "If-Modified-Since")
        }
        let reply: (Data, HTTPURLResponse)
        do { reply = try await transport.send(request) } catch {
            // A newer load or an opened deck replaced this request; that is not a server failure.
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled { source = "cancelled" }
            throw error
        }
        let (data, response) = reply
        if response.statusCode == 304, let stored {
            source = "304"
            return stored.publications
        }
        guard response.statusCode == 200 else {
            source = "status-\(response.statusCode)"
            throw AccountError.server(response.statusCode)
        }
        let items = try HomePublication.decode(data, customer: nil, base: base)
        if let snapshot, snapshot.base == base { snapshot.save(data, response: response) }
        source = "200"
        bytes = data.count
        return items
    }

    /// At most this many customer catalogs are requested at once.
    static let customerCatalogConcurrency = 4

    /// What the customer side of `browseCatalogs` learned, for the account's stored lists. The
    /// caller decides what to keep; a refusal (403, or 404 for one customer) is never a transient
    /// failure, which reports nothing.
    enum CustomerCatalogEvent: Equatable {
        /// This account may not read customer catalogs: not a publisher, or the directory said 403.
        case denied
        /// One customer's catalog answered with this body (already decoded once).
        case loaded(String, Data)
        /// One customer's catalog was refused (403 or 404).
        case refused(String)
        /// The finished directory: every customer name the account may read, sorted.
        case directory([String])
    }

    /// Catalogs authorize viewing only. Only the named customer API receives the ID token.
    /// Customer catalogs are read concurrently and delivered in the directory's order.
    func browseCatalogs(publicSnapshot: HomeCatalogSnapshot? = nil, allowCustomers: @MainActor () async -> Bool? = { true },
                        onCustomers: (CustomerCatalogEvent) -> Void = { _ in }, append: ([HomePublication]) -> Void) async throws -> Bool {
        try checkSession()
        var complete = true
        do {
            let items = try await Self.publicCatalog(base: session.baseURL, transport: transport, snapshot: publicSnapshot)
            try checkSession()
            append(items)
        } catch {
            try checkSession()
            complete = false
        }

        guard let permitted = await allowCustomers() else { return false }
        guard permitted else {
            if (try? checkSession()) != nil { onCustomers(.denied) }
            return complete
        }
        try checkSession()
        let customers: [[String: Any]]
        let listStarted = ProcessInfo.processInfo.systemUptime
        do {
            let reply = try await api("customers")
            guard let rows = reply["customers"] as? [[String: Any]] else { throw AuthError.malformed }
            customers = rows
        } catch {
            try checkSession()
            if error as? AccountError == .server(401) || error as? AccountError == .notSignedIn { throw error }
            if error as? AccountError == .server(403) { onCustomers(.denied) }
            return error as? AccountError == .server(403) && complete
        }
        HomeMetrics.log.info("customers.list count=\(customers.count) ms=\(HomeMetrics.milliseconds(since: listStarted))")
        var seen = Set<String>()
        var names: [String] = []
        for row in customers {
            guard let name = row["name"] as? String, (try? PublishTarget(slug: name, customer: nil)) != nil else {
                complete = false
                continue
            }
            if seen.insert(name).inserted { names.append(name) }
        }
        let base = session.baseURL
        let catalogsStarted = ProcessInfo.processInfo.systemUptime
        try await withThrowingTaskGroup(of: (Int, Result<Data, Error>).self) { group in
            var next = 0
            func start() {
                guard next < names.count else { return }
                let index = next, name = names[index]
                next += 1
                group.addTask { @MainActor [self] in
                    let interval = HomeMetrics.signposter.beginInterval("customers.catalog", id: HomeMetrics.signposter.makeSignpostID(),
                                                                        "index=\(index)")
                    defer { HomeMetrics.signposter.endInterval("customers.catalog", interval) }
                    do { return (index, .success(try await self.apiData("customers/" + name + "/catalog"))) }
                    catch { return (index, .failure(error)) }
                }
            }
            for _ in 0..<Self.customerCatalogConcurrency { start() }
            var results: [Int: Result<Data, Error>] = [:]
            var delivered = 0
            while let answer = try await group.next() {
                // A refusal applies as soon as it arrives; an earlier, slower customer never delays it.
                if case .failure(let error) = answer.1 {
                    try checkSession()
                    let refusal = error as? AccountError
                    if refusal == .server(401) {
                        group.cancelAll()
                        throw error
                    }
                    if refusal == .server(403) || refusal == .server(404) { onCustomers(.refused(names[answer.0])) }
                }
                results[answer.0] = answer.1
                // Deliver in order, as soon as every earlier customer has answered.
                while let ready = results.removeValue(forKey: delivered) {
                    let name = names[delivered]
                    delivered += 1
                    do {
                        // An empty batch always means an empty public catalog (HomeGallery relies on it).
                        let body = try ready.get()
                        let rows = try HomePublication.decode(body, customer: name, base: base)
                        try checkSession()
                        onCustomers(.loaded(name, body))
                        if !rows.isEmpty { append(rows) }
                    } catch {
                        try checkSession()
                        complete = false
                    }
                }
                start()
            }
        }
        HomeMetrics.log.info("customers.catalogs count=\(names.count) ms=\(HomeMetrics.milliseconds(since: catalogsStarted))")
        try checkSession()
        onCustomers(.directory(seen.sorted()))
        return complete
    }

    private func workspace() async throws -> PublishDirectory {
        let started = ProcessInfo.processInfo.systemUptime
        let interval = HomeMetrics.signposter.beginInterval("workspace", id: HomeMetrics.signposter.makeSignpostID())
        defer {
            HomeMetrics.signposter.endInterval("workspace", interval)
            HomeMetrics.log.info("workspace ms=\(HomeMetrics.milliseconds(since: started))")
        }
        let response = try await api("workspace")
        var listing = try JSONDecoder().decode(PublishDirectory.self, from: JSONSerialization.data(withJSONObject: response))
        guard case .signedIn(let user) = session.state else { throw AccountError.notSignedIn }
        listing.isAdmin = user.groups.contains("admins")
        return listing
    }

    func ownedLibrary() async throws -> PublishDirectory {
        let listing = try await workspace()
        let decks = listing.decks.filter { $0.owned == true && $0.available && $0.headRev > 0 }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        let drafts = listing.drafts?.filter {
            $0.revision > 0 && (try? PublishTarget(slug: $0.slug, customer: nil)) != nil
        }
        return PublishDirectory(canPublish: listing.canPublish, decks: decks, drafts: drafts,
                                unreleasedDecks: listing.unreleasedDecks, isAdmin: listing.isAdmin)
    }

    func privateDraft(_ item: PublishDirectory.Draft) async throws -> WebDraft {
        guard (try? PublishTarget(slug: item.slug, customer: nil)) != nil else { throw AuthError.malformed }
        let data = try await apiData("drafts/" + item.slug)
        let draft = try JSONDecoder().decode(WebDraft.self, from: data)
        guard draft.ownerSub == subject, draft.slug == item.slug, draft.revision == item.revision,
              draft.title == item.title, draft.updatedAt == item.updatedAt else {
            throw CoreError.failed("서버 초안이 변경되었습니다. 새로고침한 뒤 다시 선택하세요.")
        }
        return draft
    }

    func ownedDecks() async throws -> [PublishDirectory.Deck] {
        try await ownedLibrary().decks
    }

    /// What a title change of a published deck did.
    enum RenameResult: Equatable {
        /// The server saved the title and answered with the deck.
        case renamed(PublishDirectory.Deck)
        /// The server saved the title, read back after a failed listing update (503
        /// catalog_pending, or another server error after the save); the public list may be late.
        case listingDelayed(PublishDirectory.Deck)

        var deck: PublishDirectory.Deck {
            switch self { case .renamed(let deck), .listingDelayed(let deck): return deck }
        }
    }

    static let renameUnconfirmed = "제목 변경 결과를 확인하지 못했습니다. 다시 바꾸기 전에 새로고침해 현재 제목을 확인하세요."

    /// Change only the listed title of one of the user's decks: PATCH /api/v1/decks/{slug} with
    /// the one field `title`. Its address (slug), audience (customer), folder and versions are not
    /// sent and must come back unchanged. A server error is never retried: the deck is read again
    /// (GET /api/v1/decks/{slug}) to see whether the title was saved.
    /// Platform contract this relies on (the platform's api/src handler.ts and decks.ts, outside
    /// this repository): PATCH takes `title` when it is a non-empty string after trimming and
    /// answers with the deck; it saves before rewriting the public lists, which can then fail
    /// with 503 `catalog_pending`; GET answers with the same deck view.
    func rename(_ deck: PublishDirectory.Deck, to raw: String) async throws -> RenameResult {
        let title = ServerDeckTitle.normalized(raw)
        if let problem = ServerDeckTitle.problem(title) { throw CoreError.failed(problem) }
        // The slug goes into the request path only once it is a valid deck address (as download).
        let path = "decks/" + (try PublishTarget(slug: deck.slug, customer: deck.customer)).slug
        let result: [String: Any]
        do {
            result = try await api(path, ["title": title], method: "PATCH")
        } catch AccountError.server(let code) where code >= 500 {
            let latest: [String: Any]
            do {
                latest = try await api(path)
            } catch AccountError.notSignedIn {
                throw AccountError.notSignedIn
            } catch let error as CancellationError {
                throw error
            } catch let error as CoreError {
                // The account changed or the request went stale (checkSession): say that instead.
                throw error
            } catch {
                throw CoreError.failed(Self.renameUnconfirmed)
            }
            guard let saved = try? Self.renamed(deck, latest), saved.title == title else {
                throw CoreError.failed(Self.renameUnconfirmed)
            }
            return .listingDelayed(saved)
        } catch AccountError.server(403) {
            throw CoreError.failed("이 자료의 제목을 바꿀 권한이 없습니다. 자료 소유자에게 요청하세요.")
        } catch AccountError.server(404) {
            throw CoreError.failed("자료를 찾을 수 없습니다. 목록을 새로고침한 다음 다시 선택하세요.")
        } catch AccountError.server(400) {
            throw CoreError.failed("서버가 이 제목을 받지 않았습니다. 빈 제목이 아닌지 확인하세요.")
        }
        let saved = try Self.renamed(deck, result)
        guard saved.title == title else { throw AuthError.malformed }
        return .renamed(saved)
    }

    /// The deck a rename reply describes: the same address and audience, else malformed.
    private static func renamed(_ deck: PublishDirectory.Deck, _ reply: [String: Any]) throws -> PublishDirectory.Deck {
        let customer = reply["customer"]
        guard reply["slug"] as? String == deck.slug,
              customer == nil || customer is NSNull || customer is String,
              customer as? String == deck.customer,
              let title = reply["title"] as? String else { throw AuthError.malformed }
        var updated = PublishDirectory.Deck(slug: deck.slug, customer: deck.customer, title: title,
                                            headRev: reply["headRev"] as? Int ?? deck.headRev, owned: deck.owned,
                                            editable: deck.editable, takenDown: reply["takenDown"] as? Bool ?? deck.takenDown)
        updated.folderId = deck.folderId
        updated.folderRevision = deck.folderRevision
        // The server sends it for every private deck, so a reply without it is about a public one.
        updated.unreleased = reply["unreleased"] as? Bool
        return updated
    }

    /// A deletion stopped because the deck on the server is not the one the user confirmed: a
    /// newer version (409 `stale_base`, or a different version or title read just before), or
    /// another audience. Nothing was deleted; the caller reads the list again and asks again.
    struct DeleteStale: LocalizedError, Equatable {
        /// The server's current version, when it could be read.
        let revision: Int?
        /// The deck's row from a list read again after the conflict by the same account, when
        /// that read succeeded and still lists it (HomeServerList.delete); only this row may be
        /// confirmed again. Nil asks for nothing again.
        var current: PublishDirectory.Deck? = nil
        /// That read succeeded (whether or not it still lists the deck).
        var reloaded = false
        var errorDescription: String? {
            let now = revision.map { " (현재 v\($0))" } ?? ""
            let next: String
            if current != nil {
                next = "목록을 새로 불러왔으니 지금 내용을 다시 확인한 다음 삭제하세요."
            } else if reloaded {
                next = "새로 불러온 목록에 이 자료가 없습니다. 목록에서 다시 확인하세요."
            } else {
                next = "목록을 새로 불러오지 못했습니다. 새로고침한 다음 다시 선택하세요."
            }
            return "확인한 뒤에 서버의 자료가 바뀌어\(now) 삭제하지 않았습니다. " + next
        }
    }

    /// Publishing to an address the server no longer has a live deck at (deleted, or never there).
    static let publishMissing = "이 주소의 덱이 서버에서 삭제되었거나 찾을 수 없습니다. 삭제한 게시본의 주소에는 다시 게시할 수 없으니 " +
        "파일 ▸ 초안 게시에서 새 경로를 입력하세요."
    /// A new deck at an address already taken, including one whose deck was deleted (409 `slug_taken`).
    static let publishTaken = "이미 사용 중이거나 삭제한 게시본의 경로입니다. 삭제한 주소는 다시 쓸 수 없습니다. " +
        "파일 ▸ 초안 게시에서 새 경로를 입력하거나 원래 폴더에서 편집 가능한 덱을 선택하세요."

    static let deleteForbidden = "이 자료를 삭제할 권한이 없습니다. 자료 소유자 본인만 삭제할 수 있습니다."
    static let deleteNotOwner = "로그인한 계정이 소유한 자료가 아니어서 삭제하지 않았습니다. 자료 소유자 본인만 삭제할 수 있습니다."
    static let deleteMissing = "서버에서 이 자료를 찾을 수 없습니다. 이미 삭제되었을 수 있으니 목록을 새로고침해 확인하세요."
    static let deleteRefused = "서버가 이 삭제 요청을 받지 않았습니다. 자료는 삭제되지 않았습니다. 앱을 최신 버전으로 업데이트한 다음 다시 시도하세요."
    /// A definite refusal other than 400, 403, 404 and 409 stale_base.
    static func deleteRejected(_ status: Int) -> String {
        "서버가 삭제 요청을 거절했습니다 (HTTP \(status)). 자료는 삭제되지 않았습니다. 목록을 새로고침한 다음 다시 시도하세요."
    }
    static let deleteUnconfirmed = "삭제 결과를 확인하지 못했습니다. 목록을 새로고침해 자료가 남아 있는지 확인한 다음, 남아 있으면 다시 삭제하세요."
    static let deleteCleanupUnconfirmed = "서버에서 자료는 삭제되었지만 공개 주소와 목록 정리가 끝났는지 확인하지 못했습니다. " +
        "잠시 후 주소를 열어 확인하고, 계속 열리면 관리자에게 문의하세요."
    static let deleteUnauthorized = "로그인이 만료되어 서버가 삭제 요청을 받지 않았습니다. 자료는 삭제되지 않았습니다. " +
        "로그인 상태를 확인하고 목록을 새로고침한 다음 다시 삭제하세요."
    static let deleteNotSent = "삭제 요청을 보내지 못했습니다. 자료는 삭제되지 않았습니다. 네트워크와 로그인 상태를 확인한 다음 다시 시도하세요."
    static let deleteInterrupted = "삭제 요청을 보낸 뒤 로그인 상태가 바뀌어 결과를 확인하지 못했습니다. " +
        "요청이 서버에 닿았을 수 있으니 같은 계정으로 다시 로그인한 다음 홈의 내 서버 발표자료에서 확인하세요."

    /// True once a DELETE request has gone to the transport: from then on the outcome is unknown
    /// until the server answers.
    private(set) var deleteSent = false

    /// Delete one of the user's published decks: DELETE /api/v1/decks/{slug}?baseRev=N with no
    /// body, where N is the version the user confirmed; only 204 is success. Before it, the deck
    /// is read (GET /api/v1/decks/{slug}) and must still be this account's own, with the same
    /// audience, title and version that the confirmation showed; otherwise nothing is sent.
    /// A newer version (409 `stale_base`) deletes nothing and throws `DeleteStale`; the request
    /// never falls back to a delete without `baseRev`. Each request is sent once: a 401 refreshes
    /// the session and stops. Only after the DELETE was sent and answered 5xx, or its connection
    /// was lost or timed out, is the deck read again, and only when that read says it is gone (404)
    /// is the cleanup-only request sent once (`confirmGone`) to finish removing the public address
    /// and lists; its failure is not reported as success, and the plain DELETE is never sent again.
    /// An error before sending, a change of account, a cancellation, any other 4xx and an
    /// unexpected answer (another 2xx, a 3xx) never lead to a read back or a cleanup.
    /// Platform contract this relies on (its api/src decks.ts `deleteDeck`, outside this
    /// repository): only the owner (or an admin, which the app never acts as) may delete; the
    /// deck record stays marked deleted, so its address is never published again; GET answers
    /// 404 for a deleted deck.
    func delete(_ deck: PublishDirectory.Deck) async throws {
        deleteSent = false
        // The slug goes into the request path only once it is a valid deck address (as download).
        let path = "decks/" + (try PublishTarget(slug: deck.slug, customer: deck.customer)).slug
        guard deck.owned == true else { throw CoreError.failed(Self.deleteNotOwner) }
        let latest: [String: Any]
        do {
            latest = try await api(path)
        } catch AccountError.server(403) {
            throw CoreError.failed(Self.deleteForbidden)
        } catch AccountError.server(404) {
            throw CoreError.failed(Self.deleteMissing)
        } catch AccountError.notSignedIn {
            // Signed out or another account before anything was sent: the same reason as checkSession's.
            throw CoreError.failed(stale)
        }
        let customer = latest["customer"]
        guard latest["slug"] as? String == deck.slug, customer == nil || customer is NSNull || customer is String else {
            throw AuthError.malformed
        }
        guard let owner = latest["ownerSub"] as? String, owner == subject else { throw CoreError.failed(Self.deleteNotOwner) }
        let revision = latest["headRev"] as? Int
        guard customer as? String == deck.customer, revision == deck.headRev, latest["title"] as? String == deck.title else {
            throw DeleteStale(revision: revision)
        }
        do {
            try await remove(path, baseRev: deck.headRev)
        } catch RemoveFailure.unknown {
            // Sent, then a server error or a lost or timed-out connection: see what the server has.
            try await confirmGone(path, baseRev: deck.headRev)
        } catch RemoveFailure.unexpected {
            // An answer that is neither 204 nor an error: not read back, not cleaned up, not resent.
            throw CoreError.failed(Self.deleteUnconfirmed)
        } catch RemoveFailure.notSent {
            throw CoreError.failed(Self.deleteNotSent)
        } catch AccountError.server(401) {
            // The session was refreshed, but the request is not sent again: the user confirms anew.
            throw CoreError.failed(Self.deleteUnauthorized)
        } catch AccountError.server(403) {
            throw CoreError.failed(Self.deleteForbidden)
        } catch AccountError.server(404) {
            throw CoreError.failed(Self.deleteMissing)
        } catch AccountError.server(400) {
            throw CoreError.failed(Self.deleteRefused)
        } catch AccountError.server(409) where lastErrorCode == "stale_base" {
            let now = try? await api(path)
            throw DeleteStale(revision: now?["headRev"] as? Int)
        } catch let error where interrupted(error) {
            // Signed out, another account, or the request was cancelled: once sent, say so.
            if deleteSent { throw CoreError.failed(Self.deleteInterrupted) }
            if case AccountError.notSignedIn? = error as? AccountError { throw CoreError.failed(stale) }
            throw error
        } catch AccountError.server(let status) {
            // Any other 4xx the server gave on purpose: nothing was deleted, nothing is resent.
            throw CoreError.failed(Self.deleteRejected(status))
        }
    }

    /// After an unknown outcome: 404 (read by the same account) means deleted, and
    /// DELETE /api/v1/decks/{slug}/cleanup?baseRev=N, with no body, finishes removing its public
    /// address and lists (only its 204 is success). The cleanup has its own path so that a server
    /// that ignores the query can never take it for a plain delete; it answers 204 only for a deck
    /// marked deleted at that version, 409 `not_deleted` for a live deck and 409 `stale_base` for
    /// another version. The deck still listed is not proof of a failure (the server
    /// may still be applying the request), so that is reported as unconfirmed and nothing is resent.
    private func confirmGone(_ path: String, baseRev: Int) async throws {
        do {
            _ = try await api(path)
        } catch AccountError.server(404) {
            // Gone for this account: finish only the cleanup, never another plain DELETE.
            do {
                try await remove(path + "/cleanup", baseRev: baseRev)
                return
            } catch AccountError.server(409) where lastErrorCode == "not_deleted" {
                // The server still has the deck live: the first request's outcome is not known.
                throw CoreError.failed(Self.deleteUnconfirmed)
            } catch AccountError.server(404) {
                // The cleanup does not find it either, which does not show that it was deleted.
                throw CoreError.failed(Self.deleteUnconfirmed)
            } catch {
                throw CoreError.failed(Self.deleteCleanupUnconfirmed)
            }
        } catch let error where interrupted(error) {
            throw CoreError.failed(Self.deleteInterrupted)
        } catch {
            throw CoreError.failed(Self.deleteUnconfirmed)
        }
        throw CoreError.failed(Self.deleteUnconfirmed)
    }

    /// The session or the task stopped the request (checkSession, a cancelled task or transfer).
    private func interrupted(_ error: Error) -> Bool {
        if error is CancellationError || (error as? URLError)?.code == .cancelled { return true }
        if case AccountError.notSignedIn? = error as? AccountError { return true }
        // Only checkSession's `stale` reason: the account no longer owns the list.
        if case CoreError.failed(let reason)? = error as? CoreError { return reason == stale }
        return false
    }

    /// How a DELETE that did not succeed ended, when that is not an `AccountError.server` 4xx
    /// answer or an interruption (`interrupted`), which are thrown as they are.
    private enum RemoveFailure: Error {
        /// It failed before the request went out (the token, the address): nothing was sent.
        case notSent
        /// It was sent, then the server answered 5xx or the connection was lost or timed out.
        case unknown
        /// It was sent and answered something that is neither 204 nor an error status.
        case unexpected
    }

    /// A transport failure after the request went out that leaves its outcome unknown.
    private static func lostAfterSending(_ error: Error) -> Bool {
        guard let code = (error as? URLError)?.code else { return false }
        return code == .networkConnectionLost || code == .timedOut
    }

    /// One DELETE with `baseRev` in the query and no body, sent exactly once; succeeds only on 204.
    /// A 401 refreshes the session for the next request and throws `AccountError.server(401)`:
    /// the request is never sent again, the user confirms it anew.
    private func remove(_ suffix: String, baseRev: Int) async throws {
        lastErrorCode = nil
        let request: URLRequest
        do {
            try checkSession()
            let token = try await session.idToken()
            guard var parts = URLComponents(url: session.baseURL.appendingPathComponent("api/v1/" + suffix),
                                            resolvingAgainstBaseURL: false) else { throw AuthError.malformed }
            parts.queryItems = [URLQueryItem(name: "baseRev", value: String(baseRev))]
            guard let url = parts.url else { throw AuthError.malformed }
            try checkSession()
            var built = URLRequest(url: url)
            built.httpMethod = "DELETE"
            built.setValue(token, forHTTPHeaderField: "X-Remarp-Token")
            built.setValue(sha256Hex(Data()), forHTTPHeaderField: "x-amz-content-sha256")
            request = built
        } catch let error where interrupted(error) {
            throw error
        } catch {
            throw RemoveFailure.notSent
        }
        deleteSent = true
        let answer: (Data, HTTPURLResponse)
        do {
            answer = try await transport.send(request)
        } catch let error where interrupted(error) {
            throw error
        } catch let error where Self.lostAfterSending(error) {
            try checkSession()
            throw RemoveFailure.unknown
        } catch {
            // Any other transport failure: its outcome is not known, but it is not read back either.
            try checkSession()
            throw RemoveFailure.unexpected
        }
        let (data, response) = answer
        try checkSession()
        switch response.statusCode {
        case 204:
            return
        case 401:
            // Refused unauthenticated: nothing was deleted. Refresh for the next request, never resend.
            _ = try? await session.refresh()
            throw AccountError.server(401)
        case 400...499:
            let error = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            lastErrorCode = (error?["code"] as? String).flatMap { $0.count <= 64 ? $0 : nil }
            throw AccountError.server(response.statusCode)
        case 500...599:
            throw RemoveFailure.unknown
        default:
            throw RemoveFailure.unexpected
        }
    }

    struct Download {
        let root: URL
        let entry: URL
    }

    // Server identifiers never become path components. Each revision may have edited
    // originals that still back working copies, so never replace a mismatching directory.
    static func downloadScope(server: URL, subject: String, target: PublishTarget, revision: Int) throws -> String {
        let fields = [server.absoluteString, subject, target.slug, target.customer ?? "", String(revision)]
        return sha256Hex(try JSONEncoder().encode(fields))
    }

    private struct Manifest: Decodable {
        struct File: Decodable {
            let path: String
            let size: Int
            let sha256: String
            let url: URL

            // Hash and write the object on the generic executor, outside the UI actor.
            func verifyAndWrite(_ data: Data, to root: URL) async throws {
                guard data.count == size, sha256Hex(data) == sha256 else {
                    throw CoreError.failed("파일을 확인할 수 없습니다. 내 발표자료에서 다시 열어 주세요.")
                }
                try Task.checkCancellation()
                let file = root.appendingPathComponent(path)
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: file, options: .withoutOverwriting)
            }
        }
        let rev: Int
        let files: [File]

        // Hashing a large local deck runs off the UI actor.
        func destination(in directory: URL) async throws -> (root: URL, reuse: Bool) {
            let manager = FileManager.default
            let names = try manager.contentsOfDirectory(atPath: directory.path)
            let slots = names.filter { $0.allSatisfy { $0.isNumber } }.sorted()
            for slot in slots {
                try Task.checkCancellation()
                let root = directory.appendingPathComponent(slot, isDirectory: true)
                if try matches(root) { return (root, true) }
            }
            let occupied = Set(names)
            var slot = 0
            while occupied.contains(String(slot)) { slot += 1 }
            return (directory.appendingPathComponent(String(slot), isDirectory: true), false)
        }

        // Compare the complete tree, including nested assets. Read one file at a time.
        // Directory listings and attributes are checked before descending into a child.
        private func matches(_ root: URL) throws -> Bool {
            let manager = FileManager.default
            var pending = Dictionary(uniqueKeysWithValues: files.map { ($0.path, $0) })
            var folders = Set<String>()
            for file in files {
                var prefix = ""
                for part in file.path.split(separator: "/").dropLast() {
                    prefix += String(part) + "/"
                    folders.insert(prefix)
                }
            }
            func visit(_ folder: URL, prefix: String) throws -> Bool {
                guard try folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else { return false }
                let attrs = try manager.attributesOfItem(atPath: folder.path)
                guard attrs[.type] as? FileAttributeType == .typeDirectory else { return false }
                for url in try manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
                    try Task.checkCancellation()
                    let path = prefix + url.lastPathComponent
                    if folders.remove(path + "/") != nil {
                        guard try visit(url, prefix: path + "/") else { return false }
                    } else {
                        let info = try manager.attributesOfItem(atPath: url.path)
                        guard let file = pending.removeValue(forKey: path),
                              info[.type] as? FileAttributeType == .typeRegular,
                              (info[.referenceCount] as? NSNumber)?.intValue == 1,
                              (info[.size] as? NSNumber)?.intValue == file.size,
                              sha256Hex(try Data(contentsOf: url)) == file.sha256 else { return false }
                    }
                }
                return true
            }
            return try visit(root, prefix: "") && pending.isEmpty && folders.isEmpty
        }

        /// The files this app downloads. The publish CLI also uploads dot files such as `.gitignore`;
        /// they pass the same checks as every other file and are then left out.
        func readable(entry: String, revision: Int) throws -> Manifest {
            let visible = files.filter { file in
                !file.path.components(separatedBy: "/").contains { $0.hasPrefix(".") }
            }
            guard rev == revision, files.count <= 2000, visible.contains(where: { $0.path == entry }),
                  ["html", "htm"].contains((entry as NSString).pathExtension.lowercased()) else {
                throw CoreError.failed("게시 버전 또는 시작 HTML을 확인할 수 없습니다.")
            }
            var remaining = 1 << 30
            var names = Set<String>()
            for file in files {
                let parts = file.path.components(separatedBy: "/")
                let url = file.url
                guard parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
                      !file.path.contains("\\"), !file.path.contains(":"),
                      file.path.rangeOfCharacter(from: .controlCharacters) == nil,
                      names.insert(file.path.uppercased().lowercased()).inserted,
                      file.size >= 0, file.size <= remaining, file.size <= 100 << 20,
                      file.sha256.range(of: #"\A[0-9a-f]{64}\z"#, options: .regularExpression) != nil,
                      url.scheme == "https", url.user == nil, url.password == nil, url.port == nil,
                      url.host?.range(of: #"\A(?:[a-z0-9.-]+\.)?s3(?:[.-][a-z0-9-]+)?\.amazonaws\.com\z"#,
                                      options: .regularExpression) != nil else {
                    throw CoreError.failed("게시 파일의 경로, 주소 또는 크기를 확인할 수 없습니다.")
                }
                remaining -= file.size
            }
            return Manifest(rev: rev, files: visible)
        }
    }

    /// Recheck ownership before requesting the signed object URLs. Object GETs omit platform headers.
    func download(_ deck: PublishDirectory.Deck,
                  support: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]) async throws -> Download {
        guard deck.owned == true, deck.available, deck.headRev > 0 else { throw AuthError.malformed }
        let target = try PublishTarget(slug: deck.slug, customer: deck.customer)
        return try await download(target, ownedRevision: deck.headRev, support: support)
    }

    /// Reading a published snapshot grants no permissions on the server original.
    func download(_ item: HomePublication,
                  support: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]) async throws -> Download {
        try await download(item.target, catalog: item, support: support)
    }

    private func snapshot(_ target: PublishTarget, catalog: HomePublication?, ownedRevision: Int?) async throws -> (String, Manifest) {
        let path = "decks/" + target.slug
        let detail = try await api(path)
        guard detail["slug"] as? String == target.slug, detail["takenDown"] as? Bool != true,
              let revision = detail["headRev"] as? Int, revision > 0,
              detail["customer"] == nil || detail["customer"] is NSNull || detail["customer"] is String,
              detail["customer"] as? String == target.customer, let entry = detail["entry"] as? String else {
            throw CoreError.failed("게시본이나 접근 권한이 변경되었습니다. 목록에서 다시 선택하세요.")
        }
        if let catalog {
            let root = target.address(session.baseURL)
            guard catalog.root == root, root.appendingPathComponent(entry) == catalog.viewer else {
                throw CoreError.failed("시작 페이지가 바뀌었습니다. 목록을 새로고침하세요.")
            }
        } else {
            guard ownedRevision == revision, detail["ownerSub"] as? String == subject else {
                throw CoreError.failed("게시본이나 접근 권한이 변경되었습니다. 목록에서 다시 선택하세요.")
            }
        }
        let listing = try await apiData(path + "/files", revision: revision)
        let manifest = try JSONDecoder().decode(Manifest.self, from: listing)
        return (entry, try manifest.readable(entry: entry, revision: revision))
    }

    enum TransferError: LocalizedError {
        case coverLimit, objectUnavailable, changed
        var errorDescription: String? {
            switch self {
            case .coverLimit: return "미리보기 용량을 초과했습니다."
            case .objectUnavailable: return "게시 파일을 받지 못했습니다. 잠시 후 다시 시도하세요."
            case .changed: return "내려받는 동안 게시본이 바뀌었습니다. 목록을 새로고침하세요."
            }
        }
    }

    /// Only a detail or manifest response determines access. A signed object link can
    /// expire independently. Renew once per transfer and never mix revisions or bytes.
    private func transfer(_ manifest: Manifest, entry: String, to root: URL, cover: Bool = false,
                          renew: () async throws -> (String, Manifest)) async throws {
        var files = Dictionary(uniqueKeysWithValues: manifest.files.map { ($0.path, $0) })
        var pending = cover ? [entry] : manifest.files.map(\.path)
        var seen = Set<String>()
        var remaining = 8 << 20
        var renewed = false
        var index = 0
        while index < pending.count {
            let path = pending[index]
            index += 1
            guard seen.insert(path).inserted, let file = files[path] else { continue }
            if cover {
                guard seen.count <= 32, file.size <= 4 << 20, file.size <= remaining else {
                    throw TransferError.coverLimit
                }
                remaining -= file.size
            }
            try checkSession()
            var (data, response) = try await transport.send(URLRequest(url: file.url))
            try checkSession()
            if !renewed && [403, 404].contains(response.statusCode) {
                renewed = true
                let (nextEntry, next) = try await renew()
                guard nextEntry == entry, next.rev == manifest.rev, next.files.count == files.count,
                      next.files.allSatisfy({ files[$0.path]?.sha256 == $0.sha256 && files[$0.path]?.size == $0.size }) else {
                    throw TransferError.changed
                }
                files = Dictionary(uniqueKeysWithValues: next.files.map { ($0.path, $0) })
                guard let fresh = files[path] else { throw TransferError.changed }
                try checkSession()
                (data, response) = try await transport.send(URLRequest(url: fresh.url))
                try checkSession()
            }
            guard response.statusCode == 200 else { throw TransferError.objectUnavailable }
            try await file.verifyAndWrite(data, to: root)
            if cover && ["htm", "html", "css"].contains((path as NSString).pathExtension.lowercased()) {
                let request: [String: Any] = ["path": path, "text": String(decoding: data, as: UTF8.self), "index": path == entry]
                let references = try await CoreBridge.call("cover_references", request) as? [String] ?? []
                pending.append(contentsOf: references.filter { files[$0] != nil && !seen.contains($0) })
            }
        }
        try checkSession()
    }

    /// Keep the cover budget independent of direct playback and working-copy imports.
    func viewer(_ item: HomePublication, cover: Bool) async throws -> PublicationViewer {
        let (entry, manifest) = try await snapshot(item.target, catalog: item, ownedRevision: nil)
        let viewer = try await PublicationViewer.stage(item, entry: entry)
        try await transfer(manifest, entry: entry, to: viewer.directory, cover: cover) {
            try await snapshot(item.target, catalog: item, ownedRevision: nil)
        }
        return viewer
    }

    private func download(_ target: PublishTarget, catalog: HomePublication? = nil, ownedRevision: Int? = nil,
                          support: URL) async throws -> Download {
        let (entry, manifest) = try await snapshot(target, catalog: catalog, ownedRevision: ownedRevision)
        let manager = FileManager.default
        let scope = try Self.downloadScope(server: session.baseURL, subject: subject, target: target, revision: manifest.rev)
        var directory = support
        for component in ["studio.reactive.presenter", "Downloads", scope] {
            directory.appendPathComponent(component, isDirectory: true)
            try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let info = try directory.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
            guard info.isSymbolicLink == false, info.isDirectory == true else {
                throw CoreError.failed("발표자료 저장 폴더를 확인하세요.")
            }
        }
        func original(_ root: URL) -> Download {
            Download(root: root, entry: root.appendingPathComponent(entry))
        }
        // Publish only complete snapshots. Concurrent downloads race for the same numbered
        // slot and the loser verifies the winner before using it.
        var destination = try await manifest.destination(in: directory)
        try checkSession()
        if destination.reuse { return original(destination.root) }
        let root = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: root) }
        try await transfer(manifest, entry: entry, to: root) {
            try await snapshot(target, catalog: catalog, ownedRevision: ownedRevision)
        }
        while true {
            do {
                try manager.moveItem(at: root, to: destination.root)
                return original(destination.root)
            } catch CocoaError.fileWriteFileExists {
                destination = try await manifest.destination(in: directory)
                try checkSession()
                if destination.reuse { return original(destination.root) }
            }
        }
    }

    func directory() async throws -> PublishDirectory {
        var listing = try await workspace()
        if listing.canPublish || listing.isAdmin {
            do {
                let response = try await api("customers")
                guard let rows = response["customers"] as? [[String: Any]] else { throw AuthError.malformed }
                listing.customers = try rows.map { row in
                    guard let name = row["name"] as? String else { throw AuthError.malformed }
                    return try PublishTarget(slug: name, customer: nil).slug
                }.sorted()
            } catch {
                try checkSession()
                if let accountError = error as? AccountError,
                   accountError == .notSignedIn || accountError == .server(401) { throw error }
                if error as? AccountError == .server(403) {
                    listing.customerFailure = "고객 목록을 볼 권한이 없습니다. 관리자에게 권한을 요청하세요." +
                        (listing.canPublish ? " 누구나 열람해도 되는 자료만 모든 폴더에서 전체 공개를 직접 선택하세요." : "")
                } else if error is CoreError || error as? AuthError == .malformed {
                    listing.customerFailure = "고객 목록 형식에 문제가 있습니다. 관리자에게 문의하세요."
                } else {
                    listing.customerFailure = "고객 목록을 불러오지 못했습니다. 새로고침하세요."
                }
            }
            // The platform serves the folder list to publishers only, like the customer list.
            listing.folderLookup = try await folderLookup()
        }
        return listing
    }

    /// 404 means a server without topic folders: the feature stays hidden.
    /// Any other failure leaves every classification unknown and unchanged.
    func folderLookup(forHome: Bool = false) async throws -> PublishDirectory.FolderLookup {
        do {
            return .loaded(try await folders())
        } catch {
            try checkSession()
            if let accountError = error as? AccountError,
               accountError == .notSignedIn || accountError == .server(401) { throw error }
            if forHome, error is URLError { throw error }
            if error as? AccountError == .server(404) { return .unsupported }
            if error as? AccountError == .server(403) {
                if forHome { return .unsupported }
                return .failed("주제 폴더 목록을 볼 권한이 없습니다. 폴더 분류는 확인하거나 바꿀 수 없습니다.")
            }
            if error as? AuthError == .malformed {
                return .failed("주제 폴더 목록 형식에 문제가 있습니다. 폴더 분류는 확인하거나 바꿀 수 없습니다.")
            }
            return .failed("주제 폴더 목록을 불러오지 못했습니다. 폴더 분류는 확인하거나 바꿀 수 없습니다. 새로고침하세요.")
        }
    }

    func folders() async throws -> [PublishDirectory.Folder] {
        let response = try await api("folders")
        guard let rows = response["folders"] as? [Any] else { throw AuthError.malformed }
        let folders = try rows.map { try PublishDirectory.Folder.parse($0) }
        guard Set(folders.map(\.id)).count == folders.count else { throw AuthError.malformed }
        return folders.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Creates a public topic folder. The server issues the id and treats the same name as success.
    func createFolder(_ raw: String) async throws -> PublishDirectory.Folder {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 60, !name.contains(where: \.isNewline) else {
            throw CoreError.failed("폴더 이름은 줄바꿈 없이 1~60자로 입력하세요.")
        }
        guard PublishPath.validName(PublishPath.displayName(name)) else {
            throw CoreError.failed("폴더 이름은 글자나 숫자로 시작하고 글자, 숫자, 공백, 마침표(.), 밑줄(_), 더하기(+), 하이픈(-)만 써서 60자 이내로 입력하세요. 전체와 미분류는 쓸 수 없습니다.")
        }
        let response: [String: Any]
        do {
            response = try await api("folders", ["name": name])
        } catch AccountError.server(409) {
            switch lastErrorCode {
            case "folder_limit":
                throw CoreError.failed("주제 폴더를 더 만들 수 없습니다. 최대 폴더 수에 도달했습니다. 기존 폴더를 선택하세요.")
            case "folder_taken":
                throw CoreError.failed("이 이름은 다른 폴더, 고객 또는 예약된 이름과 겹쳐 사용할 수 없습니다. 새로고침해 기존 폴더를 선택하거나 다른 이름을 입력하세요.")
            default:
                throw CoreError.failed("이름이 비슷한 폴더가 이미 있습니다. 새로고침해 기존 폴더를 선택하거나 다른 이름을 입력하세요.")
            }
        } catch AccountError.server(400) {
            throw CoreError.failed("사용할 수 없는 폴더 이름입니다. 글자나 숫자로 시작하고 글자, 숫자, 공백, 마침표, 밑줄, 더하기, 하이픈만 써서 60자 이내로 입력하세요.")
        } catch AccountError.server(403) {
            throw CoreError.failed("폴더를 만들 권한이 없습니다. 관리자에게 권한을 요청하세요.")
        } catch AccountError.server(404) {
            throw CoreError.failed("이 서버에서는 주제 폴더를 만들 수 없습니다.")
        }
        return try PublishDirectory.Folder.parse(response)
    }

    enum MoveResult: Equatable {
        case moved
        /// The deck is already in the destination; nothing was sent.
        case unchanged
        /// The server saved the classification; only the public listing is late (503 catalog_pending).
        case listingDelayed
    }

    /// An explicit classification change of a public deck. Its address and audience never change.
    /// Every conflict or failure stops here; nothing is retried or published.
    @discardableResult
    func classify(_ deck: PublishDirectory.Deck, to destination: String?) async throws -> MoveResult {
        guard deck.customer == nil, deck.available else { throw CoreError.failed("이 덱의 폴더를 바꿀 수 없습니다.") }
        if let destination {
            guard PublishDirectory.Folder.valid(destination) else { throw AuthError.malformed }
            let current: [PublishDirectory.Folder]
            do {
                current = try await folders()
            } catch AccountError.server(404) {
                throw CoreError.failed("이 서버에서는 주제 폴더를 사용할 수 없습니다.")
            }
            guard current.contains(where: { $0.id == destination }) else {
                throw CoreError.failed("옮길 폴더를 찾을 수 없습니다. 새로고침한 다음 다시 선택하세요.")
            }
        }
        let path = "decks/" + deck.slug
        let detail: [String: Any]
        do {
            detail = try await api(path)
        } catch AccountError.server(404) {
            throw CoreError.failed("덱이나 폴더를 찾을 수 없습니다. 새로고침한 다음 다시 선택하세요.")
        }
        let remote = detail["folderId"]
        let revision = detail["folderRevision"]
        guard detail["slug"] as? String == deck.slug,
              detail["customer"] == nil || detail["customer"] is NSNull,
              detail["takenDown"] as? Bool != true,
              remote == nil || remote is NSNull || remote is String,
              (remote as? String) == deck.folderId,
              revision == nil || revision is NSNull || revision is Int,
              let head = detail["headRev"] as? Int else {
            throw CoreError.failed("덱의 상태나 폴더 분류가 바뀌어 옮길 수 없습니다. 새로고침한 다음 다시 선택하세요.")
        }
        guard (remote as? String) != destination else { return .unchanged }
        // JSON null is the explicit move to unfiled. Omitting the field would mean no change.
        let body: [String: Any] = [
            "folderId": destination.map { $0 as Any } ?? NSNull(),
            "baseRev": head,
            "folderRevision": revision as? Int ?? 0
        ]
        let result: [String: Any]
        do {
            result = try await api(path + "/folder", body, method: "PUT")
        } catch AccountError.server(503) where lastErrorCode == "catalog_pending" {
            // Read the deck again instead of sending the move a second time.
            let unconfirmed = "폴더 이동 결과를 확인하지 못했습니다. 다시 옮기기 전에 새로고침해 현재 분류를 확인하세요."
            let latest: [String: Any]
            do {
                latest = try await api(path)
            } catch AccountError.notSignedIn {
                throw AccountError.notSignedIn
            } catch {
                throw CoreError.failed(unconfirmed)
            }
            let now = latest["folderId"]
            guard latest["slug"] as? String == deck.slug,
                  destination == nil ? (now == nil || now is NSNull) : (now as? String) == destination else {
                throw CoreError.failed(unconfirmed)
            }
            return .listingDelayed
        } catch AccountError.server(409) {
            throw CoreError.failed("다른 곳에서 덱이나 폴더 분류가 바뀌었습니다. 새로고침해 확인한 다음 다시 옮기세요.")
        } catch AccountError.server(403) {
            throw CoreError.failed("이 덱의 폴더를 바꿀 권한이 없습니다. 덱 소유자나 편집자에게 요청하세요.")
        } catch AccountError.server(404) {
            throw CoreError.failed("덱이나 폴더를 찾을 수 없습니다. 새로고침한 다음 다시 선택하세요.")
        }
        let moved = result["folderId"]
        guard result["slug"] as? String == deck.slug, result["folderRevision"] is Int,
              destination == nil ? (moved == nil || moved is NSNull) : (moved as? String) == destination else {
            throw AuthError.malformed
        }
        return .moved
    }

    static let privateUnsupported = "서버가 비공개 게시를 지원하지 않아 멈췄습니다. 파일은 올리지 않았습니다. 관리자에게 문의하세요."
    static let privateReleased = "이 덱은 그사이 공개되었습니다. 새 버전은 게시하지 않았습니다. 바로 공개해도 되면 파일 ▸ 초안 게시에서 덱을 다시 선택하세요."
    static let releaseUnconfirmed = "공개 결과를 확인하지 못했습니다. 목록을 새로고침하세요. 비공개 표시가 남아 있으면 다시 공개하세요."
    static let releaseUnsettled = "공개로 바꿨지만 주소와 목록에 반영되었는지 확인하지 못했습니다. 잠시 뒤 주소를 열어 보고, 계속 열리지 않으면 관리자에게 알리세요."

    /// Make one of the user's private decks public at its address, for the audience it was uploaded for:
    /// POST /api/v1/decks/{slug}/release with the version the user confirmed. It cannot be undone.
    /// The server stores the change before it opens the address and rewrites the lists, and repeating
    /// the request finishes those steps, so an unknown outcome is sent once more and then read back.
    func release(_ deck: PublishDirectory.Deck) async throws -> PublishDirectory.Deck {
        let path = "decks/" + (try PublishTarget(slug: deck.slug, customer: deck.customer)).slug
        guard deck.owned == true, deck.unreleased == true, deck.headRev > 0 else {
            throw CoreError.failed("내가 소유한 비공개 자료만 공개할 수 있습니다.")
        }
        // A refusal of the repeat says nothing about the first request, so it is read back as well.
        for attempt in 0...1 {
            do {
                let released = try Self.renamed(deck, try await api(path + "/release", ["baseRev": deck.headRev]))
                guard released.unreleased != true else { throw AuthError.malformed }
                return released
            } catch AccountError.server(409) where attempt == 0 {
                throw CoreError.failed("그사이 새 버전이 게시되었거나 상태가 바뀌었습니다. 공개하지 않았습니다. 새로고침해 최신 버전을 확인한 다음 다시 공개하세요.")
            } catch AccountError.server(403) where attempt == 0 {
                throw CoreError.failed(lastErrorCode == "taken_down" ? "관리자가 게시를 중단한 자료라 공개할 수 없습니다. 관리자에게 문의하세요."
                    : "이 자료를 공개할 권한이 없습니다. 게시 권한이 있는 소유자만 공개할 수 있습니다.")
            } catch AccountError.server(404) where attempt == 0 {
                throw CoreError.failed("자료를 찾을 수 없습니다. 목록을 새로고침한 다음 다시 선택하세요.")
            } catch AccountError.server(let code) where code < 500 && attempt == 0 {
                throw AccountError.server(code)
            } catch let error where error is CancellationError || error is CoreError || error as? AccountError == .notSignedIn {
                throw error
            } catch {
                if attempt == 0 { continue }
            }
        }
        guard let latest = try? await api(path), let now = try? Self.renamed(deck, latest) else {
            try checkSession()
            throw CoreError.failed(Self.releaseUnconfirmed)
        }
        throw CoreError.failed(now.unreleased == true ? Self.releaseUnconfirmed : Self.releaseUnsettled)
    }

    @discardableResult
    func publish(_ files: [AudienceFile], title: String, target: PublishTarget, revision: Int?, isPrivate: Bool = false,
                 stateFile: URL, preference: URL? = nil) async throws -> Int {
        outcomeUnknown = false
        confirmedPriorRevision = nil
        let path = "decks/" + target.slug
        let manifest = files.map { ["path": $0.path, "sha256": $0.hash] }
        let digest = sha256Hex(try JSONSerialization.data(withJSONObject: manifest, options: .sortedKeys))
        var state = try Publication.load(stateFile, revision: revision)
        let detail: [String: Any]
        if revision != nil {
            do {
                detail = try await api(path)
            } catch AccountError.server(404) {
                // A deleted deck's address is never published again: say so instead of a bare 404.
                throw CoreError.failed(Self.publishMissing)
            }
        } else {
            // POST is create-only. A conflict must never turn into an update or discard pending state.
            var create: [String: Any] = ["slug": target.slug, "title": title]
            create["customer"] = target.customer
            if isPrivate { create["unreleased"] = true }
            if let folder = target.folder {
                // A folder that vanished never turns into an unfiled public deck.
                let current: [PublishDirectory.Folder]
                do {
                    current = try await folders()
                } catch AccountError.server(404) {
                    throw CoreError.failed("이 서버에서는 주제 폴더를 사용할 수 없습니다. 파일 ▸ 초안 게시에서 폴더를 다시 선택하세요.")
                }
                guard current.contains(where: { $0.id == folder }) else {
                    throw CoreError.failed("주제 폴더를 찾을 수 없습니다. 파일 ▸ 초안 게시에서 폴더를 다시 선택하세요.")
                }
                create["folderId"] = folder
            }
            do {
                detail = try await api("decks", create)
            } catch AccountError.server(409) {
                throw CoreError.failed(Self.publishTaken)
            } catch AccountError.server(404) {
                let missing = target.customer != nil ? "고객 폴더 또는 새 게시 대상을 찾을 수 없습니다."
                    : target.folder != nil ? "주제 폴더 또는 새 게시 대상을 찾을 수 없습니다." : "새 게시 대상을 찾을 수 없습니다."
                throw CoreError.failed("\(missing) 파일 ▸ 초안 게시에서 폴더를 다시 선택하세요.")
            } catch AccountError.server(400) {
                let reason = target.customer != nil ? "고객 폴더가 아직 있는지와 새 덱 경로를 확인하세요."
                    : target.folder != nil ? "주제 폴더가 아직 있는지와 새 덱 경로를 확인하세요." : "새 덱 경로를 확인하세요."
                throw CoreError.failed("새 덱을 만들 수 없습니다. 파일 ▸ 초안 게시에서 \(reason)")
            }
        }
        if detail["takenDown"] as? Bool == true {
            throw CoreError.failed("게시가 중단된 덱입니다. 관리자에게 문의하거나 파일 ▸ 초안 게시에서 다른 덱을 선택하세요.")
        }
        guard detail["slug"] as? String == target.slug,
              detail["customer"] == nil || detail["customer"] is NSNull || detail["customer"] is String,
              detail["customer"] as? String == target.customer else {
            throw CoreError.failed("덱 경로나 공개 범위가 선택과 다릅니다. 파일 ▸ 초안 게시에서 폴더와 덱을 다시 선택하세요.")
        }
        // Before any file is sent. A server without private decks ignores the field and would publish.
        guard !isPrivate || detail["unreleased"] as? Bool == true else {
            throw CoreError.failed(revision == nil ? Self.privateUnsupported : Self.privateReleased)
        }
        // Version commits never carry folder fields, so a republish keeps the classification.
        // A deck filed elsewhere, or a customer deck with a folder, is a different target.
        let remoteFolder = detail["folderId"]
        guard remoteFolder == nil || remoteFolder is NSNull || remoteFolder is String,
              (remoteFolder as? String) == target.folder else {
            throw CoreError.failed("덱 \(target.slug)의 폴더 분류가 선택과 다릅니다. 파일 ▸ 초안 게시에서 이 덱이 있는 폴더를 확인해 선택하거나 다른 폴더로 옮기세요.")
        }
        guard detail["entry"] == nil || detail["entry"] as? String == "index.html" else {
            throw CoreError.failed("index.html로 시작하는 덱만 갱신할 수 있습니다. 파일 ▸ 초안 게시에서 다른 덱을 선택하세요.")
        }
        guard let head = detail["headRev"] as? Int, head == (revision ?? 0) else {
            throw CoreError.failed("덱 버전이 변경되었거나 확인되지 않았습니다. 파일 ▸ 초안 게시를 다시 열어 최신 버전을 확인하세요.")
        }
        if let preference { try JSONEncoder().encode(target).write(to: preference, options: .atomic) }
        // Only the next revision can be our pending commit. Replay it even after a local edit.
        if head != state.revision, state.hasPendingRequest(at: head) {
            state = try await commit(path, state, stateFile, confirmedHead: head, isPrivate: isPrivate)
            confirmedPriorRevision = state.revision
        } else if head != state.revision {
            // The confirmed head supersedes both stale pending requests and cached hashes.
            state = Publication(revision: head)
        }
        if state.publishedHash == digest { return state.revision }
        try await upload(files, path: path)
        try checkSession()
        if state.pendingHash != digest || state.pendingID == nil {
            state.pendingID = UUID().uuidString.lowercased()
        }
        state.pendingHash = digest
        state.pendingFiles = manifest
        try JSONEncoder().encode(state).write(to: stateFile, options: .atomic)
        return try await commit(path, state, stateFile, confirmedHead: head, isPrivate: isPrivate).revision
    }

    private func upload(_ files: [AudienceFile], path: String) async throws {
        let entries: [[String: Any]] = files.map { ["path": $0.path, "sha256": $0.hash, "size": $0.data.count] }
        let response: [String: Any]
        do {
            response = try await api(path + "/uploads", ["files": entries])
        } catch AccountError.server(409) {
            throw CoreError.failed("파일 업로드를 준비하지 못했습니다 (HTTP 409). 같은 게시 대상으로 다시 시도하세요.")
        }
        guard let uploads = response["uploads"] as? [[String: Any]] else { throw AuthError.malformed }
        for upload in uploads {
            try checkSession()
            guard let hash = upload["sha256"] as? String, let file = files.first(where: { $0.hash == hash }),
                  let raw = upload["url"] as? String, let url = URL(string: raw), url.scheme == "https",
                  url.host != nil, url.user == nil, url.password == nil,
                  let headers = upload["headers"] as? [String: String],
                  headers == ["x-amz-checksum-sha256": Data(SHA256.hash(data: file.data)).base64EncodedString()]
            else { throw AuthError.malformed }
            var put = URLRequest(url: url)
            put.httpMethod = "PUT"
            put.allHTTPHeaderFields = headers
            put.httpBody = file.data
            let (_, response) = try await transport.send(put)
            guard response.statusCode == 200 else {
                throw CoreError.failed("파일 업로드가 완료되지 않았습니다 (HTTP \(response.statusCode)). 파일 ▸ 초안 게시에서 같은 대상에 다시 게시하세요.")
            }
        }
    }

    private func commit(_ path: String, _ state: Publication, _ stateFile: URL, confirmedHead: Int,
                        isPrivate: Bool) async throws -> Publication {
        guard let id = state.pendingID, let manifest = state.pendingFiles, let digest = state.pendingHash else {
            throw CoreError.failed("이전 게시 요청을 확인할 수 없습니다.")
        }
        let result: [String: Any]
        do {
            var body: [String: Any] = ["baseRev": state.revision, "requestId": id, "files": manifest]
            // The server then refuses the version if the deck was made public in the meantime.
            if isPrivate { body["unreleased"] = true }
            result = try await api(path + "/versions", body)
        } catch AccountError.server(409) {
            // Require another confirmation without replaying a known conflict.
            try JSONEncoder().encode(Publication(revision: confirmedHead)).write(to: stateFile, options: .atomic)
            if lastErrorCode == "released" { throw CoreError.failed(Self.privateReleased) }
            throw AccountError.server(409)
        }
        guard let rev = result["rev"] as? Int, rev == state.revision + 1,
              let vid = result["vid"] as? String, !vid.isEmpty else { throw AuthError.malformed }
        let committed = Publication(revision: rev, publishedHash: digest)
        try JSONEncoder().encode(committed).write(to: stateFile, options: .atomic)
        outcomeUnknown = false
        return committed
    }
}
