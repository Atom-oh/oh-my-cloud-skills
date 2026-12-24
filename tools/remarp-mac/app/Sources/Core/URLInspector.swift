import Foundation

/// The result of checking a deck URL: a deck to present, or why not, plus warnings and info.
struct Inspection {
    var deck: Deck?
    var errors: [String] = []
    var warnings: [String] = []
    var info: [String] = []
}

/// Checks a published deck URL before it is presented live. Swift does the network access; the
/// core reads slides, notes and references from the fetched page.
enum URLInspector {
    static let pageLimit = 20 << 20
    static let pageTimeout: TimeInterval = 20
    static let resourceTimeout: TimeInterval = 10
    static let parallel = 8

    /// https anywhere; http only to this Mac.
    static func allowed(_ url: URL) -> Bool {
        switch url.scheme?.lowercased() {
        case "https": return url.host != nil
        case "http": return ["localhost", "127.0.0.1", "::1"].contains(url.host?.lowercased() ?? "")
        default: return false
        }
    }

    /// The address without its fragment; the query (for example ?theme=dark) stays.
    static func withoutFragment(_ url: URL) -> URL {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return url }
        parts.fragment = nil
        return parts.url ?? url
    }

    private static func session(_ timeout: TimeInterval) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }

    static func inspect(_ input: URL) async -> Inspection {
        var result = Inspection()
        let url = withoutFragment(input)
        guard allowed(url) else {
            result.errors.append("https 주소만 열 수 있습니다. http는 이 Mac 안의 주소(localhost)만 됩니다.")
            return result
        }
        let data: Data, response: URLResponse
        do {
            guard let page = try await download(url) else {
                result.errors.append("페이지가 너무 큽니다 (최대 20 MB).")
                return result
            }
            (data, response) = page
        } catch {
            result.errors.append("페이지를 불러오지 못했습니다: \(error.localizedDescription)")
            return result
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            result.errors.append("페이지가 응답하지 않습니다 (HTTP \(status)).")
            return result
        }
        let final = withoutFragment(response.url ?? url)
        guard allowed(final) else {
            result.errors.append("허용되지 않는 주소로 이동했습니다: \(final.absoluteString)")
            return result
        }
        let mime = response.mimeType?.lowercased() ?? ""
        guard mime.contains("html") else {
            result.errors.append("HTML 페이지가 아닙니다 (\(mime.isEmpty ? "형식 모름" : mime)).")
            return result
        }
        let text = String(decoding: data, as: UTF8.self)
        guard let page = try? await CoreBridge.call("read_html", ["text": text]) as? [String: Any] else {
            result.errors.append("페이지를 읽지 못했습니다.")
            return result
        }
        var slides = (page["slides"] as? [[String: Any]] ?? []).map {
            Slide(title: $0["title"] as? String ?? "", body: "", notes: $0["notes"] as? String ?? "", hidden: $0["hidden"] as? Bool == true)
        }
        // A deck Remarp did not build: the adapter finds its slides at the address itself.
        if page["remarp"] as? Bool != true {
            guard let found = await ForeignSlides.find(at: final) else {
                result.errors.append(ForeignSlides.refusal)
                return result
            }
            slides = found.slides
        }
        guard !slides.isEmpty else {
            result.errors.append("발표할 슬라이드가 없습니다.")
            return result
        }
        let local = page["local"] as? [String] ?? []
        result.warnings = await missing(local, from: final)
        let withNotes = slides.filter { !$0.notes.isEmpty }.count
        result.info.append("슬라이드 \(slides.count)장, 노트가 있는 장 \(withNotes)장")
        let remote = (page["remote"] as? [String] ?? []).count
        if remote > 0 { result.info.append("다른 사이트의 리소스 \(remote)개(글꼴 등)는 확인하지 않았습니다.") }
        result.info.append("발표하는 동안 인터넷 연결이 필요합니다.")
        result.deck = Deck(remote: final, title: title(of: text) ?? final.lastPathComponent,
                           pageHash: sha256Hex(data), slides: slides, remarp: page["remarp"] as? Bool == true && page["v1"] as? Bool != true)
        return result
    }

    /// The page, or nil once it passes `pageLimit`: the download stops there instead of reading
    /// the whole body first. `delegate` can refuse a redirect.
    static func download(_ url: URL, limit: Int = pageLimit, delegate: URLSessionTaskDelegate? = nil) async throws -> (Data, URLResponse)? {
        // A session stays in memory until it is invalidated, and one import makes many downloads.
        let own = session(pageTimeout)
        defer { own.finishTasksAndInvalidate() }
        let (bytes, response) = try await own.bytes(from: url, delegate: delegate)
        if response.expectedContentLength > Int64(limit) { bytes.task.cancel(); return nil }
        var data = Data()
        data.reserveCapacity(max(0, min(Int(response.expectedContentLength), limit)))
        var chunk = [UInt8](); chunk.reserveCapacity(65_536)
        for try await byte in bytes {
            chunk.append(byte)
            if chunk.count == 65_536 { data.append(contentsOf: chunk); chunk.removeAll(keepingCapacity: true) }
            if data.count + chunk.count > limit { bytes.task.cancel(); return nil }
        }
        data.append(contentsOf: chunk)
        return (data, response)
    }

    /// Warnings for referenced files that do not answer 2xx.
    private static func missing(_ refs: [String], from page: URL) async -> [String] {
        let probe = session(resourceTimeout)
        var warnings: [(String, String)] = []
        await withTaskGroup(of: (String, String?).self) { group in
            var queue = refs[...]
            func next() {
                guard let ref = queue.popFirst() else { return }
                group.addTask { (ref, await problem(ref, page, probe)) }
            }
            for _ in 0..<parallel { next() }
            for await (ref, problem) in group {
                if let problem = problem { warnings.append((ref, problem)) }
                next()
            }
        }
        return warnings.sorted { $0.0 < $1.0 }.map { "리소스를 불러올 수 없습니다: \($0.0) (\($0.1))" }
    }

    private static func problem(_ ref: String, _ page: URL, _ probe: URLSession) async -> String? {
        let encoded = ref.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? ref
        guard let target = URL(string: encoded, relativeTo: page)?.absoluteURL else { return "주소가 잘못됨" }
        var request = URLRequest(url: target)
        request.httpMethod = "HEAD"
        do {
            var (_, response) = try await probe.data(for: request)
            var status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 405 || status == 501 {
                request.httpMethod = "GET"
                (_, response) = try await probe.data(for: request)
                status = (response as? HTTPURLResponse)?.statusCode ?? 0
            }
            return (200..<300).contains(status) ? nil : "HTTP \(status)"
        } catch {
            return error.localizedDescription
        }
    }

    private static func title(of html: String) -> String? {
        guard let start = html.range(of: "<title>", options: .caseInsensitive),
              let end = html.range(of: "</title>", options: .caseInsensitive, range: start.upperBound..<html.endIndex)
        else { return nil }
        let text = html[start.upperBound..<end.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}
