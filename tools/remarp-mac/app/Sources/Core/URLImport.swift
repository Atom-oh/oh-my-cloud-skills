import Foundation

/// A deck opened by web address, copied into a working copy that keeps its design. Swift does the
/// network access with the URL check's limits (`URLInspector.download`). The core decides what to
/// fetch, enforces the size and count caps, holds the files in a private staging folder under
/// their relative paths, and stages the page like a local HTML import (core `Library::import_url`).
/// Only the page's own origin is fetched; other sites are counted, never requested.
enum URLImport {
    /// Follows a redirect only within its own origin, so a page or file that moved to another
    /// site is never requested there.
    private final class SameOriginRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            guard let from = task.originalRequest?.url, let to = request.url, URLImport.sameOrigin(from, to) else {
                completionHandler(nil)
                return
            }
            completionHandler(request)
        }
    }

    /// Rounds of "fetch what the core still asks for": each round reaches one more level of
    /// stylesheets imported by stylesheets.
    static let rounds = 8
    static let parallel = 8

    /// The core's staged import, ready for `DeckStore.importFetched`, and what it left out.
    struct Staged {
        var reply: Any
        var warnings: [String]
    }

    /// One referenced file as fetched.
    enum Outcome {
        case data(Data)
        case failed(String)
        case tooLarge
    }

    /// Scheme, host and port: an address on another origin is never fetched.
    static func sameOrigin(_ a: URL, _ b: URL) -> Bool {
        func port(_ url: URL) -> Int? { url.port ?? (url.scheme?.lowercased() == "https" ? 443 : url.scheme?.lowercased() == "http" ? 80 : nil) }
        return a.scheme?.lowercased() == b.scheme?.lowercased() && a.host?.lowercased() == b.host?.lowercased() && port(a) == port(b)
    }

    /// Fetch the page at `page` and the same-origin files it refers to, and stage the copy.
    static func fetch(_ page: URL, title: String) async throws -> Staged {
        let url = URLInspector.withoutFragment(page)
        guard URLInspector.allowed(url) else {
            throw CoreError.failed("https 주소만 가져올 수 있습니다. http는 이 Mac 안의 주소(localhost)만 됩니다.")
        }
        guard let (data, response) = try await URLInspector.download(url, delegate: SameOriginRedirects()) else {
            throw CoreError.failed("페이지가 너무 큽니다 (최대 20 MB).")
        }
        let http = response as? HTTPURLResponse
        if let status = http?.statusCode, (300..<400).contains(status) {
            throw CoreError.failed("페이지가 다른 사이트로 이동했습니다: \(http?.value(forHTTPHeaderField: "Location") ?? "주소 모름")")
        }
        guard let status = http?.statusCode, status == 200 else {
            throw CoreError.failed("페이지가 응답하지 않습니다 (HTTP \(http?.statusCode ?? 0)).")
        }
        let base = URLInspector.withoutFragment(response.url ?? url)
        guard URLInspector.allowed(base), sameOrigin(base, url) else {
            throw CoreError.failed("페이지가 다른 사이트로 이동했습니다: \(base.absoluteString)")
        }
        guard response.mimeType?.lowercased().contains("html") == true else {
            throw CoreError.failed("HTML 페이지가 아닙니다 (\(response.mimeType ?? "형식 모름")).")
        }
        let fetchedAt = ISO8601DateFormatter().string(from: Date())
        guard var plan = try await CoreBridge.call("import_url_begin", ["url": base.absoluteString, "page": data.base64EncodedString()]) as? [String: Any],
              let staging = plan["staging"] as? String else { throw CoreError.failed("코어 응답을 읽지 못했습니다.") }
        do {
            let limit = (plan["limits"] as? [String: Any])?["file"] as? Int ?? URLInspector.pageLimit
            var failed: [String: String] = [:]
            for _ in 0..<rounds {
                let wanted = (plan["fetch"] as? [String] ?? []).filter { failed[$0] == nil }
                if wanted.isEmpty { break }
                try await fetchAll(wanted, base: base, limit: limit) { path, outcome in
                    switch outcome {
                    case .data(let bytes):
                        let stored = try await CoreBridge.call("import_url_put", ["staging": staging, "path": path, "data": bytes.base64EncodedString()]) as? Bool
                        if stored == false { failed[path] = "대소문자만 다른 파일이 이미 있음" }
                    case .failed(let reason):
                        failed[path] = reason
                    case .tooLarge:
                        throw CoreError.failed("리소스가 너무 큽니다 (파일마다 최대 \(limit >> 20) MB): \(path)")
                    }
                }
                plan = try await CoreBridge.call("import_url_plan", ["staging": staging, "failed": Array(failed.keys)]) as? [String: Any] ?? [:]
            }
            for path in plan["fetch"] as? [String] ?? [] where failed[path] == nil {
                failed[path] = "참조가 \(rounds)단계보다 깊음"
            }
            var request: [String: Any] = [
                "staging": staging, "url": base.absoluteString, "title": title, "fetched_at": fetchedAt,
                "failed": failed.keys.sorted().map { ["path": $0, "reason": failed[$0] ?? ""] },
            ]
            if let etag = http?.value(forHTTPHeaderField: "ETag") { request["etag"] = etag }
            if let modified = http?.value(forHTTPHeaderField: "Last-Modified") { request["last_modified"] = modified }
            let reply = try await CoreBridge.call("import_url", request)
            return Staged(reply: reply, warnings: (reply as? [String: Any])?["warnings"] as? [String] ?? [])
        } catch {
            _ = try? await CoreBridge.call("import_url_discard", ["staging": staging])
            throw error
        }
    }

    /// Fetch `paths` (relative to `base`, at most `parallel` at a time) and hand each to `store`
    /// as it arrives, so at most a few files are held in memory. The first error stops the rest.
    private static func fetchAll(_ paths: [String], base: URL, limit: Int,
                                 store: (String, Outcome) async throws -> Void) async throws {
        try await withThrowingTaskGroup(of: (String, Outcome).self) { group in
            var queue = paths[...]
            func next() {
                guard let path = queue.popFirst() else { return }
                group.addTask { (path, await get(path, base: base, limit: limit)) }
            }
            for _ in 0..<parallel { next() }
            for try await (path, outcome) in group {
                do {
                    try await store(path, outcome)
                } catch {
                    group.cancelAll()
                    throw error
                }
                next()
            }
        }
    }

    /// GET one referenced file. A file on another origin (also after a redirect), an error status
    /// or a failed request is reported with its reason; the import continues without it.
    static func get(_ path: String, base: URL, limit: Int) async -> Outcome {
        let encoded = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
        guard let target = URL(string: encoded, relativeTo: base)?.absoluteURL, sameOrigin(target, base) else {
            return .failed("주소가 잘못됨")
        }
        do {
            guard let (data, response) = try await URLInspector.download(target, limit: limit, delegate: SameOriginRedirects()) else { return .tooLarge }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if (300..<400).contains(status) { return .failed("다른 사이트로 이동함") }
            guard (200..<300).contains(status) else { return .failed("HTTP \(status)") }
            guard let final = response.url, sameOrigin(final, base) else { return .failed("다른 사이트로 이동함") }
            return .data(data)
        } catch {
            return .failed(error.localizedDescription)
        }
    }
}
