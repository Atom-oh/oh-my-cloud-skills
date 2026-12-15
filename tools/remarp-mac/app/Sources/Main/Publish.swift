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
}

struct AudienceFile {
    let path: String
    let data: Data
    let hash: String

    static func snapshot(_ root: URL) throws -> [AudienceFile] {
        guard try root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else {
            throw CoreError.failed("게시 폴더 경로를 확인하세요.")
        }
        var files = [AudienceFile]()
        var remaining = 1 << 30
        var names = Set<String>()
        func visit(_ folder: URL, _ prefix: String) throws {
            for url in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
                let info = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey, .fileSizeKey])
                let name = url.lastPathComponent.precomposedStringWithCanonicalMapping
                let path = prefix + name
                guard !name.hasPrefix(".") else {
                    throw CoreError.failed("게시할 수 없는 숨김 항목이 있습니다.\n\(path)\nFinder에서 ⌘⇧. 키로 숨김 항목을 표시하고 게시 폴더 밖으로 옮기세요.")
                }
                guard info.isSymbolicLink == false, !name.contains("\\"),
                      names.insert(path.uppercased().lowercased()).inserted else { throw CoreError.failed("게시 파일 경로를 확인하세요.") }
                if info.isDirectory == true {
                    try visit(url, path + "/")
                } else {
                    guard info.isRegularFile == true else { throw CoreError.failed("일반 파일만 게시할 수 있습니다.") }
                    guard let size = info.fileSize, size <= min(remaining, 100 << 20), files.count < 2000 else {
                        throw CoreError.failed("게시 가능한 파일 크기 또는 개수를 초과했습니다.")
                    }
                    let data = try Data(contentsOf: url)
                    guard data.count == size else { throw CoreError.failed("게시 파일이 변경되었습니다.") }
                    remaining -= size
                    files.append(AudienceFile(path: path, data: data, hash: sha256Hex(data)))
                }
            }
        }
        try visit(root, "")
        guard files.contains(where: { $0.path == "index.html" }) else { throw CoreError.failed("index.html이 없습니다.") }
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
}

@MainActor final class Publisher {
    private let session: AccountSession
    private let transport: HTTPTransport
    private let generation: Int
    private let subject: String
    private let current: () -> Bool
    private(set) var outcomeUnknown = false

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
            if suffix.hasSuffix("/versions") { outcomeUnknown = true }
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
                listing.customerFailure = error as? AccountError == .server(403)
                    ? "고객 목록을 볼 권한이 없습니다."
                    : "고객 목록을 불러오지 못했습니다. 새로고침하세요."
            }
        }
        return listing
    }

    func publish(_ files: [AudienceFile], title: String, target: PublishTarget, revision: Int?,
                 stateFile: URL, preference: URL? = nil) async throws {
        outcomeUnknown = false
        let path = "decks/" + target.slug
        let manifest = files.map { ["path": $0.path, "sha256": $0.hash] }
        let digest = sha256Hex(try JSONSerialization.data(withJSONObject: manifest, options: .sortedKeys))
        var state = Publication(revision: revision ?? 0)
        if revision != nil, FileManager.default.fileExists(atPath: stateFile.path) {
            state = try JSONDecoder().decode(Publication.self, from: Data(contentsOf: stateFile))
        }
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
                throw CoreError.failed("이미 사용 중인 경로입니다. 파일 ▸ 초안 게시에서 다른 경로를 선택하세요.")
            } catch AccountError.server(let code) where code == 400 || code == 404 {
                let reason = target.customer == nil ? "새 덱 경로를 확인하세요." : "고객 폴더가 아직 있는지와 새 덱 경로를 확인하세요."
                throw CoreError.failed("새 덱을 만들 수 없습니다. 파일 ▸ 초안 게시에서 \(reason)")
            }
        }
        guard detail["slug"] as? String == target.slug,
              detail["customer"] == nil || detail["customer"] is NSNull || detail["customer"] is String,
              detail["customer"] as? String == target.customer, detail["takenDown"] as? Bool != true,
              detail["entry"] == nil || detail["entry"] as? String == "index.html",
              let head = detail["headRev"] as? Int, head == (revision ?? 0) else {
            throw CoreError.failed("게시 대상이나 버전이 변경되었습니다. 파일 ▸ 초안 게시를 다시 열어 경로와 최신 버전을 확인하세요.")
        }
        if let preference { try JSONEncoder().encode(target).write(to: preference, options: .atomic) }
        // Only the next revision can be our pending commit. Replay it even after a local edit.
        if head > 0, state.revision == head - 1, state.pendingID != nil, state.pendingFiles != nil, state.pendingHash != nil {
            do {
                state = try await commit(path, state, stateFile)
            } catch AccountError.server(409) {
                // Another writer won. Require another confirmation, without replaying this conflict forever.
                try JSONEncoder().encode(Publication(revision: head)).write(to: stateFile, options: .atomic)
                throw AccountError.server(409)
            }
        } else if head != state.revision {
            // The confirmed head supersedes both stale pending requests and cached hashes.
            state = Publication(revision: head)
        }
        if state.publishedHash == digest { return }
        try await upload(files, path: path)
        try checkSession()
        if state.pendingHash != digest || state.pendingID == nil {
            state.pendingID = UUID().uuidString.lowercased()
        }
        state.pendingHash = digest
        state.pendingFiles = manifest
        try JSONEncoder().encode(state).write(to: stateFile, options: .atomic)
        _ = try await commit(path, state, stateFile)
    }

    private func upload(_ files: [AudienceFile], path: String) async throws {
        let entries: [[String: Any]] = files.map { ["path": $0.path, "sha256": $0.hash, "size": $0.data.count] }
        let response = try await api(path + "/uploads", ["files": entries])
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
            guard response.statusCode == 200 else { throw AccountError.server(response.statusCode) }
        }
    }

    private func commit(_ path: String, _ state: Publication, _ stateFile: URL) async throws -> Publication {
        guard let id = state.pendingID, let manifest = state.pendingFiles, let digest = state.pendingHash else {
            throw CoreError.failed("이전 게시 요청을 확인할 수 없습니다.")
        }
        let result = try await api(path + "/versions", ["baseRev": state.revision, "requestId": id, "files": manifest])
        guard let rev = result["rev"] as? Int, rev == state.revision + 1,
              let vid = result["vid"] as? String, !vid.isEmpty else { throw AuthError.malformed }
        let committed = Publication(revision: rev, publishedHash: digest)
        try JSONEncoder().encode(committed).write(to: stateFile, options: .atomic)
        outcomeUnknown = false
        return committed
    }
}
