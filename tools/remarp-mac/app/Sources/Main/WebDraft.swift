import Foundation

/// The dashboard stores plain text and one private note for the whole deck.
struct WebDraft: Decodable {
    let ownerSub: String
    let slug: String
    let revision: Int
    let updatedAt: String
    let title: String
    let text: String
    let notes: String

    static func scope(_ base: URL, _ owner: String) -> String {
        sha256Hex(base.absoluteString + "\n" + owner)
    }

    // Foundation and the Rust core can use different spellings for macOS temporary paths.
    private static func normalized(_ path: String) -> String {
        if path.hasPrefix("/private/var/") || path.hasPrefix("/private/tmp/") {
            return String(path.dropFirst("/private".count))
        }
        return path
    }

    static func root(in support: URL) -> String {
        normalized(support.resolvingSymlinksInPath().appendingPathComponent("studio.reactive.presenter/WebDrafts").path) + "/"
    }

    static func ownerScope(of origin: String, under root: String) -> String? {
        let path = normalized(origin)
        guard path.hasPrefix(root) else { return nil }
        return path.dropFirst(root.count).split(separator: "/").first.map(String.init)
    }

    /// Expiry can interrupt typing. Keep edits in the same local store as private notes,
    /// keyed to this exact account, working copy and saved generation.
    private static func editKey(_ deck: Deck) -> String {
        "webDraftEdits." + sha256Hex(deck.origin + "\n" + deck.id + "\n" + deck.generation)
    }

    static func preserveEdits(_ buffer: EditBuffer?, for deck: Deck) {
        guard let buffer, buffer.isPage, !buffer.textEdits.isEmpty else { return }
        let edit: [String: Any] = ["index": buffer.index, "texts": buffer.texts, "breaks": Array(buffer.wrapsBreaks)]
        NoteOverrides.store.set(edit, forKey: editKey(deck))
    }

    static func resumeEdits(for deck: Deck) -> EditBuffer? {
        let key = editKey(deck)
        guard let edit = NoteOverrides.store.object(forKey: key) as? [String: Any],
              let index = edit["index"] as? Int, deck.slides.indices.contains(index),
              let texts = edit["texts"] as? [String], texts.count == deck.slides[index].texts.count else { return nil }
        var buffer = EditBuffer(deck: deck, index: index)
        buffer.texts = texts
        buffer.wrapsBreaks = Set(edit["breaks"] as? [Int] ?? [])
        NoteOverrides.store.removeObject(forKey: key)
        return buffer
    }

    /// Match the dashboard's line delimiter. Escape every field before it enters HTML.
    /// Notes live in NoteOverrides, never in the audience bundle.
    func page() throws -> String {
        func escape(_ value: String) -> String {
            value.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
        }
        guard text.utf8.count + notes.utf8.count <= 350_000 else { throw AuthError.malformed }
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var sections = [""]
        for line in normalized.components(separatedBy: "\n") {
            if line.hasPrefix("---") && line.dropFirst(3).allSatisfy(\.isWhitespace) {
                sections.append("")
            } else {
                sections[sections.count - 1] += line + "\n"
            }
        }
        let slides = sections.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard (1...300).contains(slides.count) else { throw CoreError.failed("초안에 1~300장의 내용이 필요합니다.") }
        let body = slides.enumerated().map { index, slide in
            let lines = slide.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            let heading = escape(String(lines[0]))
            let paragraph = lines.count > 1 ? "<p>" + escape(String(lines[1])) + "</p>" : ""
            let active = index == 0 ? " active" : ""
            return """
            <div class="slide\(active)" data-remarp-id="s\(index)"><h2>\(heading)</h2>\(paragraph)</div>
            """
        }.joined(separator: "\n")
        return """
        <!doctype html><html lang="ko" data-remarp-web-draft><head><meta charset="utf-8"><meta name="generator" content="remarp">
        <title>\(escape(title))</title><style>
        body{margin:0;color:#f5f7fb;background:#11172b;font:2.4vw/1.5 system-ui}
        .slide{display:none;box-sizing:border-box;height:100vh;padding:7vw;overflow:auto;overflow-wrap:anywhere}
        .slide.active{display:flex;flex-direction:column;justify-content:center}
        h2{font-size:1.8em;margin:0 0 .5em}p{white-space:pre-wrap;margin:0}
        </style></head><body><div class="slide-deck">\(body)</div></body></html>
        """
    }

    func stage(base: URL, support: URL) throws -> URL {
        let bytes = Data(try page().utf8)
        let version = "\(revision)-" + sha256Hex(updatedAt + "\n" + sha256Hex(bytes) + "\n" + notes)
        let manager = FileManager.default
        var folder = support
        for part in ["studio.reactive.presenter", "WebDrafts", Self.scope(base, ownerSub), sha256Hex(slug), version] {
            folder.appendPathComponent(part, isDirectory: true)
            try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let info = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard info.isDirectory == true, info.isSymbolicLink == false else { throw DeckStoreError.conflict }
        }
        guard (try? PublishTarget(slug: slug, customer: nil)) != nil else { throw AuthError.malformed }
        let file = folder.appendingPathComponent("\(slug)-v\(revision).html")
        if !manager.fileExists(atPath: file.path) {
            let temporary = folder.appendingPathComponent(UUID().uuidString)
            defer { try? manager.removeItem(at: temporary) }
            try bytes.write(to: temporary, options: .withoutOverwriting)
            do { try manager.moveItem(at: temporary, to: file) }
            catch CocoaError.fileWriteFileExists { /* A concurrent import won. Verify its bytes below. */ }
        }
        guard try file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false,
              try Data(contentsOf: file) == bytes else {
            throw CoreError.failed("기존 초안 원본이 수정되었습니다. 최근 항목에서 작업본을 확인하세요.")
        }
        return file
    }
}
