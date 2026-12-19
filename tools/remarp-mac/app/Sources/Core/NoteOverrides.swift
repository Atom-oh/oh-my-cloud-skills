import Foundation

protocol NoteOverrideStore: AnyObject {
    func object(forKey key: String) -> Any?
    func set(_ value: Any?, forKey key: String)
    func removeObject(forKey key: String)
}

extension UserDefaults: NoteOverrideStore {}

/// Speaker-note edits for decks the app cannot write back (a built HTML deck or a URL), kept in
/// this Mac like the browser presenter keeps them in localStorage. The authored note is never
/// changed. Each edit remembers the slide's title and the note it replaced, and applies only while
/// the slide at that position still has both. A rebuilt deck that moves slides therefore drops
/// the edit instead of showing it on another slide, unless the slide that moved into the position
/// has the same title and the same authored note (for example two untitled slides without notes).
enum NoteOverrides {
    static var store: NoteOverrideStore = UserDefaults.standard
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
        get { store.object(forKey: key) as? [String: [String: [String]]] ?? [:] }
        set { store.set(newValue, forKey: key) }
    }

    private static func authored(_ deck: Deck, _ index: Int) -> String? {
        deck.slides.indices.contains(index) ? deck.slides[index].notes : nil
    }

    // A suggestion belongs only to the selected working copy, even if another
    // copy shares the same origin. Keep any earlier manual override underneath.
    struct Assistance: Codable {
        let title: String
        let authored: String
        var notes: String
        let cards: [String]
        let advance: Bool

        func card(at step: Int) -> String? {
            cards.isEmpty ? nil : cards[max(0, min(step, cards.count - 1))]
        }
    }

    private static func assistKey(_ deck: Deck, _ index: Int) -> String {
        "presentationAssist.\(deck.id).\(index)"
    }

    static func assistance(for deck: Deck, at index: Int) -> Assistance? {
        guard deck.supportsPresentationAssist, let original = authored(deck, index),
              let data = store.object(forKey: assistKey(deck, index)) as? Data,
              let value = try? JSONDecoder().decode(Assistance.self, from: data),
              value.title == deck.slides[index].title, value.authored == original else { return nil }
        return value
    }

    static func apply(_ proposal: PresentationAssist.Proposal, for deck: Deck, advance: Bool) {
        let index = proposal.input.index
        guard deck.id == proposal.input.deckID, deck.generation == proposal.input.generation,
              deck.supportsPresentationAssist, let original = authored(deck, index), proposal.error == nil,
              text(for: deck, at: index) == proposal.input.notes else { return }
        let value = Assistance(title: deck.slides[index].title, authored: original, notes: proposal.notes,
                               cards: proposal.cards, advance: advance)
        store.set(try? JSONEncoder().encode(value), forKey: assistKey(deck, index))
    }

    /// The note to show and present: the edit when one applies, else the authored note.
    /// Entries are [authored note, edit, slide title]; an entry saved before titles were kept has
    /// only the first two and still matches by note alone.
    static func text(for deck: Deck, at index: Int) -> String {
        assistance(for: deck, at: index)?.notes ?? unassistedText(for: deck, at: index)
    }

    /// A draft exported from the page should not inherit its private presentation aids.
    static func unassistedText(for deck: Deck, at index: Int) -> String {
        guard let original = authored(deck, index) else { return "" }
        if let entry = entries[deckKey(deck)]?[String(index)], entry.count >= 2, entry[0] == original,
           entry.count == 2 || entry[2] == deck.slides[index].title { return entry[1] }
        return original
    }

    static func isEdited(_ deck: Deck, at index: Int) -> Bool {
        assistance(for: deck, at: index) != nil || (authored(deck, index).map { text(for: deck, at: index) != $0 } ?? false)
    }

    /// Store `text` as the note of slide `index`; nil or the authored text removes the edit.
    static func set(_ text: String?, for deck: Deck, at index: Int) {
        guard let original = authored(deck, index) else { return }
        if var value = assistance(for: deck, at: index) {
            if let text = text {
                value.notes = text
                store.set(try? JSONEncoder().encode(value), forKey: assistKey(deck, index))
            } else {
                store.removeObject(forKey: assistKey(deck, index))
            }
            return
        }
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
