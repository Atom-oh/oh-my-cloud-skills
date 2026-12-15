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
    let textNodes: [PageText]
    var texts: [String]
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
        textNodes = slide.texts
        texts = slide.texts.map(\.text)
    }

    /// The changed text nodes, as the core's page save takes them.
    var textEdits: [[String: Any]] {
        zip(textNodes.indices, zip(textNodes, texts)).compactMap { index, pair in
            pair.0.text == pair.1 ? nil : ["node": index, "text": pair.1, "was": pair.0.text]
        }
    }

    private func savedSize(all: Bool) -> String { sizes[all ? "all" : String(index)].map(String.init) ?? "" }

    var notesEdited: Bool { notes != savedNotes }
    var isEdited: Bool {
        body != savedBody || notes != savedNotes || size != savedSize(all: allSlides) || texts != textNodes.map(\.text)
    }

    func validationError() -> String? {
        let trimmed = size.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return nil }
        if let value = Int(trimmed), (10...96).contains(value) { return nil }
        return "글자 크기는 10~96px 사이의 정수입니다."
    }
}
