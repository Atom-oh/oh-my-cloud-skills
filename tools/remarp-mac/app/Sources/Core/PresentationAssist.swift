import Foundation

extension Deck {
    /// v1 imports predating the document importer have an HTML source but no kind.
    var supportsPresentationAssist: Bool {
        remote == nil && !slides.isEmpty && (isPage || isDocumentHTML || isRemarpHTML || kind == "foreign"
            || slides.first?.file == "index.html")
    }
}

struct PresentationAssist {
    struct Input {
        let deckID: String
        let generation: String
        let index: Int
        let title: String
        let text: String
        let notes: String
        let usesPDFText: Bool

        init(deck: Deck, index: Int, title: String, text: String) {
            deckID = deck.id
            generation = deck.generation
            self.index = index
            self.title = title
            let slide = deck.slides[index]
            usesPDFText = deck.isDocumentHTML && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !slide.documentText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            self.text = usesPDFText ? slide.documentText : text
            notes = NoteOverrides.text(for: deck, at: index)
        }

        var hasContent: Bool {
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }

        /// Match core/src/assist.rs clip() so the user can review the limits before sending.
        var willBeShortened: Bool {
            func exceeds(_ value: String, _ limit: Int) -> Bool {
                value.replacingOccurrences(of: "\r\n", with: "\n").unicodeScalars.count > limit
            }
            return exceeds(title, 300) || exceeds(text, 12_000) || exceeds(notes, 8_000)
        }
    }

    static func validAPIModel(_ id: String) -> Bool {
        id.range(of: "^claude-[a-z0-9][a-z0-9.-]{0,99}$", options: .regularExpression) != nil
    }

    struct Options {
        let backend: String
        let executable: String
        let model: String
        let instruction: String
    }

    struct Proposal {
        let input: Input
        let notes: String
        let cards: [String]
        let error: String?

        var selectedByDefault: Bool {
            error == nil && input.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    /// Ask sequentially. The bridge cannot recall an in-flight request, so cancellation
    /// drops the reply and prevents dispatching even one more slide.
    @MainActor static func run(_ inputs: [Input], total: Int, options: Options,
                               current: () -> Bool, progress: (Int, Int) -> Void,
                               call: (String, [String: Any]) async throws -> Any = CoreBridge.call) async -> [Proposal] {
        var results: [Proposal] = []
        for input in inputs where input.hasContent {
            guard !Task.isCancelled, current() else { return [] }
            progress(results.count, input.index)
            do {
                let raw = try await call("presentationAssist", [
                    "backend": options.backend, "executable": options.executable, "model": options.model,
                    "instruction": options.instruction, "index": input.index, "total": total,
                    "title": input.title, "text": input.text, "notes": input.notes
                ])
                guard let reply = raw as? [String: Any], let notes = reply["notes"] as? String,
                      !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      let cards = reply["cards"] as? [String], (1...12).contains(cards.count),
                      cards.count == notes.components(separatedBy: "↓").count,
                      cards.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
                    throw CoreError.failed("발표 노트와 단계별 키워드 카드 형식을 확인하세요.")
                }
                results.append(Proposal(input: input, notes: notes, cards: cards, error: nil))
            } catch {
                results.append(Proposal(input: input, notes: "", cards: [], error: error.localizedDescription))
            }
        }
        guard !Task.isCancelled, current() else { return [] }
        return results
    }
}
