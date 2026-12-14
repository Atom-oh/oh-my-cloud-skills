import CryptoKit
import Foundation

func sha256Hex(_ text: String) -> String { sha256Hex(Data(text.utf8)) }
func sha256Hex(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

struct Slide: Codable, Equatable {
    var title: String
    var body: String
    var notes: String
    /// The source file the slide came from, relative to the imported folder; empty when unknown.
    var file: String = ""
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

    /// A deck presented from its published URL: presentation-only, nothing stored locally.
    init(remote url: URL, title: String, pageHash: String, slides: [Slide]) {
        id = "url:" + sha256Hex(url.absoluteString)
        self.title = title
        generation = String(pageHash.prefix(32))
        entry = url
        self.slides = slides
        sizes = [:]
        editable = false
        version = 0
        remote = url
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
                  file: $0["file"] as? String ?? "")
        }
        self.sizes = d["sizes"] as? [String: Int] ?? [:]
        self.editable = d["editable"] as? Bool == true
        self.version = d["version"] as? Int ?? 0
        self.notice = (d["notice"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        self.origin = d["origin"] as? String ?? ""
        self.edited = d["edited"] as? Bool == true
    }
}

struct RecentItem: Equatable {
    var id: String
    var title: String
    var touched: Date
}
