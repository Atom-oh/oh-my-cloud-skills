import Foundation

/// A text node of a built Remarp page, edited in place (see core/src/htmledit.rs). `editable` is
/// false when the node holds a character reference the app could not write back unchanged.
struct PageText: Codable, Equatable {
    var text: String
    var editable: Bool
    /// The element the text sits in, such as `h2` or `span.t`.
    var label: String
    /// Why a read-only text cannot be edited (an HTML page Remarp did not build); empty otherwise.
    var reason: String = ""
}

struct Slide: Codable, Equatable {
    var title: String
    var body: String
    var notes: String
    /// The source file the slide came from, relative to the imported folder; empty when unknown.
    var file: String = ""
    /// For a page deck: the slide's text nodes in document order.
    var texts: [PageText] = []
    /// For a PDF slide of a document-html copy that still shows its original page image: the text
    /// PDFKit extracted from that page. The page shows it only inside the image, so this is the
    /// text the editor (and an AI request) can read. It is kept in the working copy only, never
    /// written to the page, the notes or a published bundle, and the core drops it for good once
    /// the slide no longer shows the page image. Empty for a PPTX slide and for every other deck.
    var documentText: String = ""
    /// Skipped while presenting, in a published copy and in a PDF; its content stays in the page.
    /// Kept in the deck's own source (`@hidden` or `data-hidden`), so it is not encoded here.
    var hidden = false

    // documentText is left out on purpose: a Slide encoded anywhere never carries the page text.
    private enum CodingKeys: String, CodingKey { case title, body, notes, file, texts }
}

/// Where a working copy fetched from a web address came from (core `Library::import_url`):
/// the page address, when it was fetched, the response's ETag and Last-Modified, and the SHA-256
/// of the page bytes. Such a copy has no original file: it is never written back or read again.
struct FetchedSource: Equatable {
    var url: URL
    var fetchedAt: String
    var etag: String?
    var lastModified: String?
    var pageSHA256: String

    init?(_ value: Any?) {
        guard let d = value as? [String: Any], let text = d["url"] as? String, let url = URL(string: text) else { return nil }
        self.url = url
        fetchedAt = d["fetched_at"] as? String ?? ""
        etag = d["etag"] as? String
        lastModified = d["last_modified"] as? String
        pageSHA256 = d["page_sha256"] as? String ?? ""
    }
}

/// A working copy as the core describes it.
struct Deck: Equatable {
    var id: String
    var title: String
    var generation: String
    var entry: URL
    var slides: [Slide]
    var sizes: [String: Int]
    var editable: Bool
    var version: Int
    var notice: String?
    /// For a deck presented from a URL: the page address (query kept, fragment dropped).
    var remote: URL?
    /// The file or folder this working copy was imported from; empty for older copies.
    var origin: String = ""
    /// Saved in the app since the last import or reload, so a reload replaces those edits.
    var edited = false
    /// What the core imported: "page" (a built Remarp HTML edited in place), "remarp-html" (a
    /// built Remarp HTML presented as it is), "remarp-url" (one presented from its address),
    /// "html" (an HTML page not made with Remarp, its static text edited in place), "foreign" (one
    /// presented as it is), "document-html" (a PPTX or PDF rendered into a v1 page and edited as
    /// that page's HTML), or empty (a Markdown source, a v1 page imported from a file, a Markdown
    /// draft converted from a document or a page, or a copy made before kinds were recorded).
    /// Test the flags below, not the literal.
    var kind = ""
    /// Why a built Remarp HTML is presented as built instead of edited in place.
    var reason = ""
    /// The title the import or the source gave the copy (the original file's name, or a v1 page's
    /// title). `title` is the working copy's own name when the user renamed it; the original file
    /// keeps its name either way.
    var sourceTitle = ""
    /// The user gave this working copy its own name (파일 ▸ 이름 변경…).
    var named = false
    /// For a working copy fetched from a web address: where it came from. Nil otherwise.
    var source: FetchedSource?
    /// The copy's page came from a web address (possibly someone else's), not a file on this Mac.
    var isFetched: Bool { source != nil }
    /// A page deck whose saved text can be written back to the HTML file it came from.
    var writesOrigin: Bool { isPage && !isFetched }
    /// A working copy kept on this Mac, which can be renamed; a deck presented from a URL cannot.
    var canRename: Bool { remote == nil && !id.hasPrefix("url:") }

    /// The HTML page is the original: its text nodes are edited and written back.
    var isPage: Bool { kind == "page" || kind == "html" }
    /// An HTML page not made with Remarp, edited in place. It can still become a draft.
    var isForeignPage: Bool { kind == "html" }
    /// A PPTX or PDF imported as a v1 page: its slides are edited as HTML (the v1 path), its notes
    /// stay in the working copy, and it has no original to read again or write back.
    var isDocumentHTML: Bool { kind == "document-html" }
    /// Slides of this copy can be hidden (DeckStore.setHidden): it is editable and its slide runtime
    /// skips a hidden slide. The core decides, by what the copy is made of, and says why not.
    var canHideSlides: Bool { remote == nil && hideRefusal == nil }
    var hideRefusal: String?
    /// The slide a presentation asked to start at `index` starts with: that one, or when it is
    /// hidden the next shown one, else the one before.
    func shownSlide(from index: Int) -> Int {
        guard slides.indices.contains(index) else { return 0 }
        return slides.indices[index...].first { !slides[$0].hidden } ?? slides.indices[..<index].last { !slides[$0].hidden } ?? index
    }

    /// Built by Remarp: a draft conversion would replace its markup with plain text.
    var isRemarpHTML: Bool { ["page", "remarp-html", "remarp-url"].contains(kind) }
    /// Note edits go into the deck's source. A page deck keeps its notes in the deck's script,
    /// so its note edits stay on this Mac (NoteOverrides), as for a deck presented as built.
    var writesNotes: Bool { editable && !isPage }

    /// A deck presented from its published URL: presentation-only, nothing stored locally.
    init(remote url: URL, title: String, pageHash: String, slides: [Slide], remarp: Bool = false) {
        id = "url:" + sha256Hex(url.absoluteString)
        self.title = title
        generation = String(pageHash.prefix(32))
        entry = url
        self.slides = slides
        sizes = [:]
        editable = false
        version = 0
        remote = url
        kind = remarp ? "remarp-url" : ""
    }

    init(_ value: Any) throws {
        guard let d = value as? [String: Any], let id = d["id"] as? String, let generation = d["generation"] as? String,
              let entry = d["entry"] as? String else { throw CoreError.failed("작업본 정보를 읽지 못했습니다.") }
        self.id = id
        self.title = d["title"] as? String ?? ""
        self.generation = generation
        self.entry = URL(fileURLWithPath: entry)
        self.slides = (d["slides"] as? [[String: Any]] ?? []).map {
            Slide(title: $0["title"] as? String ?? "", body: $0["body"] as? String ?? "", notes: $0["notes"] as? String ?? "",
                  file: $0["file"] as? String ?? "",
                  texts: ($0["texts"] as? [[String: Any]] ?? []).map {
                      PageText(text: $0["text"] as? String ?? "", editable: $0["editable"] as? Bool == true, label: $0["label"] as? String ?? "",
                               reason: $0["reason"] as? String ?? "")
                  },
                  documentText: $0["document_text"] as? String ?? "", hidden: $0["hidden"] as? Bool == true)
        }
        self.sizes = d["sizes"] as? [String: Int] ?? [:]
        self.editable = d["editable"] as? Bool == true
        self.hideRefusal = d["hide_refusal"] as? String
        self.version = d["version"] as? Int ?? 0
        self.notice = (d["notice"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        self.origin = d["origin"] as? String ?? ""
        self.edited = d["edited"] as? Bool == true
        self.kind = d["kind"] as? String ?? ""
        self.reason = d["reason"] as? String ?? ""
        self.sourceTitle = d["source_title"] as? String ?? ""
        self.named = d["named"] as? Bool == true
        self.source = FetchedSource(d["source"])
    }
}

struct RecentItem: Equatable {
    var id: String
    var title: String
    var touched: Date
    /// For a working copy: the title its import gave it, and the file or folder it came from.
    var sourceTitle = ""
    var origin = ""
    var author: String? = nil
}
