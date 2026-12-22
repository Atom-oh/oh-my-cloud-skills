/// One slide's edits before they are saved: body, notes and the text size for this slide or
/// the whole deck.
struct EditBuffer: Equatable {
    let index: Int
    private let savedBody: String, savedNotes: String
    private let sizes: [String: Int]
    var body: String
    var notes: String
    var size: String
    /// A page deck: the slide's text nodes, as loaded and as edited.
    let isPage: Bool
    /// The page's saved text can be written back to its HTML file (not for a fetched copy).
    let writesOrigin: Bool
    let isHTML: Bool
    let textNodes: [PageText]
    var texts: [String]
    /// Rows whose element collapses line breaks (as WebKit reported for the stage): a line break
    /// typed into one is saved inside a span that shows it (htmledit::BREAKS_OPEN).
    var wrapsBreaks: Set<Int> = []
    /// The slide's body as saved, which the stage shows.
    var savedBodyText: String { savedBody }
    /// Switching scope shows that scope's saved size, unless the user already typed a new one.
    var allSlides = false {
        didSet { if size == savedSize(all: oldValue) { size = savedSize(all: allSlides) } }
    }

    init(deck: Deck, index: Int) {
        self.index = index
        let slide = deck.slides.indices.contains(index) ? deck.slides[index] : Slide(title: "", body: "", notes: "")
        savedBody = slide.body
        savedNotes = slide.notes
        sizes = deck.sizes
        body = slide.body
        notes = slide.notes
        size = sizes[String(index)].map(String.init) ?? ""
        isPage = deck.isPage
        writesOrigin = deck.writesOrigin
        isHTML = deck.supportsPresentationAssist
        textNodes = slide.texts
        texts = slide.texts.map(\.text)
    }

    /// The changed text nodes, as the core's page save takes them. A field may give a CRLF node
    /// back with LF line breaks; that alone is not an edit.
    var textEdits: [[String: Any]] {
        zip(textNodes.indices, zip(textNodes, texts)).compactMap { index, pair in
            Self.sameText(pair.0.text, pair.1) ? nil
                : ["node": index, "text": pair.1, "was": pair.0.text, "breaks": wrapsBreaks.contains(index)]
        }
    }

    private static func sameText(_ a: String, _ b: String) -> Bool {
        func lf(_ s: String) -> String { s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n") }
        return a == b || lf(a) == lf(b)
    }

    private func savedSize(all: Bool) -> String { sizes[all ? "all" : String(index)].map(String.init) ?? "" }

    var notesEdited: Bool { notes != savedNotes }
    var isEdited: Bool {
        body != savedBody || notes != savedNotes || size != savedSize(all: allSlides) || !textEdits.isEmpty
    }

    func validationError() -> String? {
        let trimmed = size.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return nil }
        if let value = Int(trimmed), (10...96).contains(value) { return nil }
        return "글자 크기는 10~96px 사이의 정수입니다."
    }
}
