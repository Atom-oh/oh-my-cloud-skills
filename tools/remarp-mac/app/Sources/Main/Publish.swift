import AppKit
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

    // Platform api/src/slug.ts, restricted to names that match the slug format.
    private static let reserved: Set<String> = [
        "api", "assets", "hub", "download", "static", "meta", "decks", "blobs", "login", "admin",
        "common", "architecture-diagrams", "eks-capabilities"
    ]

    init(slug: String, customer: String?) throws {
        for name in [slug, customer].compactMap({ $0 }) {
            guard !Self.reserved.contains(name) else { throw CoreError.failed("예약된 경로입니다. 다른 경로를 입력하세요.") }
            guard name.range(of: #"\A[a-z0-9][a-z0-9-]{1,62}\z"#, options: .regularExpression) != nil else {
                throw CoreError.failed("경로는 영문 소문자 또는 숫자로 시작하는 2~63자의 영문 소문자, 숫자, 하이픈만 허용합니다.")
            }
        }
        self.slug = slug
        self.customer = customer
    }

    func address(_ base: URL) -> URL {
        let root = customer.map { base.appendingPathComponent($0) } ?? base
        return root.appendingPathComponent(slug, isDirectory: true)
    }

    var scope: String { customer.map { "고객 전용 · " + $0 } ?? PublishFolder.everyone.name }
}

struct AudienceFile {
    let path: String
    let data: Data
    let hash: String

    static func snapshot(_ root: URL) throws -> [AudienceFile] {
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
                    files.append(AudienceFile(path: path, data: data, hash: sha256Hex(data)))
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
    private(set) var outcomeUnknown = false
    private(set) var confirmedPriorRevision: Int?

    init(_ session: AccountSession, transport: HTTPTransport, current: @escaping () -> Bool) throws {
        guard case .signedIn(let user) = session.state else { throw AccountError.notSignedIn }
        self.session = session
        self.transport = transport
        self.generation = session.generation
        self.subject = user.sub
        self.current = current
    }

    private func checkSession() throws {
        try Task.checkCancellation()
        guard session.generation == generation, case .signedIn(let user) = session.state,
              user.sub == subject else { throw AccountError.notSignedIn }
        guard current() else { throw CoreError.failed("초안이 바뀌어 게시를 멈췄습니다. 저장한 다음 다시 게시하세요.") }
    }

    private func api(_ suffix: String, _ body: [String: Any]? = nil) async throws -> [String: Any] {
        try checkSession()
        var token = try await session.idToken()
        for attempt in 0...1 {
            try checkSession()
            var request = URLRequest(url: session.baseURL.appendingPathComponent("api/v1/" + suffix))
            request.setValue(token, forHTTPHeaderField: "X-Remarp-Token")
            if let body {
                request.httpMethod = "POST"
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
            guard (200...201).contains(response.statusCode) else { throw AccountError.server(response.statusCode) }
            guard let result = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw AuthError.malformed }
            return result
        }
        throw AccountError.server(401)
    }

    func directory() async throws -> PublishDirectory {
        let workspace = try await api("workspace")
        var listing = try JSONDecoder().decode(PublishDirectory.self, from: JSONSerialization.data(withJSONObject: workspace))
        guard case .signedIn(let user) = session.state else { throw AccountError.notSignedIn }
        listing.isAdmin = user.groups.contains("admins")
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
        }
        return listing
    }

    @discardableResult
    func publish(_ files: [AudienceFile], title: String, target: PublishTarget, revision: Int?,
                 stateFile: URL, preference: URL? = nil) async throws -> Int {
        outcomeUnknown = false
        confirmedPriorRevision = nil
        let path = "decks/" + target.slug
        let manifest = files.map { ["path": $0.path, "sha256": $0.hash] }
        let digest = sha256Hex(try JSONSerialization.data(withJSONObject: manifest, options: .sortedKeys))
        var state = try Publication.load(stateFile, revision: revision)
        let detail: [String: Any]
        if revision != nil {
            detail = try await api(path)
        } else {
            // POST is create-only. A conflict must never turn into an update or discard pending state.
            var create = ["slug": target.slug, "title": title]
            create["customer"] = target.customer
            do {
                detail = try await api("decks", create)
            } catch AccountError.server(409) {
                throw CoreError.failed("이미 사용 중인 경로입니다. 파일 ▸ 초안 게시에서 새 경로를 입력하거나 원래 폴더에서 편집 가능한 덱을 선택하세요.")
            } catch AccountError.server(404) {
                let missing = target.customer == nil ? "새 게시 대상을 찾을 수 없습니다." : "고객 폴더 또는 새 게시 대상을 찾을 수 없습니다."
                throw CoreError.failed("\(missing) 파일 ▸ 초안 게시에서 폴더를 다시 선택하세요.")
            } catch AccountError.server(400) {
                let reason = target.customer == nil ? "새 덱 경로를 확인하세요." : "고객 폴더가 아직 있는지와 새 덱 경로를 확인하세요."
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
        guard detail["entry"] == nil || detail["entry"] as? String == "index.html" else {
            throw CoreError.failed("index.html로 시작하는 덱만 갱신할 수 있습니다. 파일 ▸ 초안 게시에서 다른 덱을 선택하세요.")
        }
        guard let head = detail["headRev"] as? Int, head == (revision ?? 0) else {
            throw CoreError.failed("덱 버전이 변경되었거나 확인되지 않았습니다. 파일 ▸ 초안 게시를 다시 열어 최신 버전을 확인하세요.")
        }
        if let preference { try JSONEncoder().encode(target).write(to: preference, options: .atomic) }
        // Only the next revision can be our pending commit. Replay it even after a local edit.
        if head != state.revision, state.hasPendingRequest(at: head) {
            state = try await commit(path, state, stateFile, confirmedHead: head)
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
        return try await commit(path, state, stateFile, confirmedHead: head).revision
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

    private func commit(_ path: String, _ state: Publication, _ stateFile: URL, confirmedHead: Int) async throws -> Publication {
        guard let id = state.pendingID, let manifest = state.pendingFiles, let digest = state.pendingHash else {
            throw CoreError.failed("이전 게시 요청을 확인할 수 없습니다.")
        }
        let result: [String: Any]
        do {
            result = try await api(path + "/versions", ["baseRev": state.revision, "requestId": id, "files": manifest])
        } catch AccountError.server(409) {
            // Require another confirmation without replaying a known conflict.
            try JSONEncoder().encode(Publication(revision: confirmedHead)).write(to: stateFile, options: .atomic)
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
