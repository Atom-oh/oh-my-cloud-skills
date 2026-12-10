import Foundation

/// Speaker-note edits for decks the app cannot write back (a built HTML deck or a URL), kept in
/// this Mac like the browser presenter keeps them in localStorage. The authored note is never
/// changed. Each edit remembers the slide's title and the note it replaced, and applies only while
/// the slide at that position still has both. A rebuilt deck that moves slides therefore drops
/// the edit instead of showing it on another slide, unless the slide that moved into the position
/// has the same title and the same authored note (for example two untitled slides without notes).
enum NoteOverrides {
    static var store: UserDefaults = .standard
    private static let key = "noteOverrides"

    /// The deck's identity: the page address without query or fragment, the built HTML file it
    /// was imported from (each import is a new working copy), or else the working copy.
    static func deckKey(_ deck: Deck) -> String {
        if let url = deck.remote, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            parts.query = nil; parts.fragment = nil
            return "url:" + (parts.string ?? url.absoluteString)
        }
        if !deck.origin.isEmpty { return "file:" + deck.origin }
        return "deck:" + deck.id
    }

    private static var entries: [String: [String: [String]]] {
        get { store.dictionary(forKey: key) as? [String: [String: [String]]] ?? [:] }
        set { store.set(newValue, forKey: key) }
    }

    private static func authored(_ deck: Deck, _ index: Int) -> String? {
        deck.slides.indices.contains(index) ? deck.slides[index].notes : nil
    }

    /// The note to show and present: the edit when one applies, else the authored note.
    /// Entries are [authored note, edit, slide title]; an entry saved before titles were kept has
    /// only the first two and still matches by note alone.
    static func text(for deck: Deck, at index: Int) -> String {
        guard let original = authored(deck, index) else { return "" }
        if let entry = entries[deckKey(deck)]?[String(index)], entry.count >= 2, entry[0] == original,
           entry.count == 2 || entry[2] == deck.slides[index].title { return entry[1] }
        return original
    }

    static func isEdited(_ deck: Deck, at index: Int) -> Bool {
        authored(deck, index).map { text(for: deck, at: index) != $0 } ?? false
    }

    /// Store `text` as the note of slide `index`; nil or the authored text removes the edit.
    static func set(_ text: String?, for deck: Deck, at index: Int) {
        guard let original = authored(deck, index) else { return }
        var decks = entries
        var slides = decks[deckKey(deck)] ?? [:]
        if let text = text, text != original { slides[String(index)] = [original, text, deck.slides[index].title] }
        else { slides.removeValue(forKey: String(index)) }
        decks[deckKey(deck)] = slides.isEmpty ? nil : slides
        entries = decks
    }

    /// The deck's slides with the edits applied, for the presenter window.
    static func slides(of deck: Deck) -> [Slide] {
        deck.slides.indices.map { var slide = deck.slides[$0]; slide.notes = text(for: deck, at: $0); return slide }
    }
}
