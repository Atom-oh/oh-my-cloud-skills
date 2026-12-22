import Foundation

/// Which recognizer's sentences become captions when Whisper helps with Korean. Every time is in
/// seconds on one clock: the sound recorded since the captions started. Transcribe hears the whole
/// talk; Whisper takes over at the end of one of its sentences and gives back at the start of
/// English or when it fails. So each stretch of speech is captioned by one of the two, once.
struct SpeechJoin {
    /// Korean and English both ways: Whisper writes English as Korean, so Transcribe has the say.
    let twoWay: Bool
    /// Whisper gives the captions.
    private(set) var whispering = false
    /// Transcribe is being connected again, so Whisper's sentences do not wait for it.
    private(set) var alone = false
    /// The end of what Whisper captioned, or where it took over.
    private var shown = 0.0
    /// Transcribe's last finished sentences, and the one it is working on.
    private var kept: [SpeechSegment] = [], draft: SpeechSegment?
    /// Whisper's sentences that Transcribe has not confirmed as Korean yet, with their arrival.
    private var waiting: [(sentence: SpeechSegment, since: TimeInterval)] = []

    /// Whisper's times include up to 0.2 seconds of quiet on each side.
    static let slack = 0.4
    /// Old sound that Whisper may be sent at once, and how long a sentence waits to be confirmed.
    static let reach = 5.0, patience = 6.0

    init(twoWay: Bool) { self.twoWay = twoWay }

    /// Long enough to tell the language: a single word is often labelled wrongly.
    static func isEnough(_ sentence: SpeechSegment) -> Bool { sentence.words.count >= 2 || sentence.end - sentence.start >= 1.2 }
    func isKorean(_ sentence: SpeechSegment) -> Bool {
        !twoWay || TranslationLanguages().spoken(sentence.text, recognized: sentence.language) == "ko"
    }
    /// Nil when it is too short to tell.
    func korean(_ sentence: SpeechSegment) -> Bool? { !twoWay || Self.isEnough(sentence) ? isKorean(sentence) : nil }

    /// What Transcribe heard. `leave`: English is spoken, so Whisper has to stop.
    mutating func transcribe(_ heard: [SpeechSegment], clock: Double) -> (captions: [SpeechSegment], leave: Bool) {
        var out: [SpeechSegment] = [], leave = false
        for sentence in heard {
            guard sentence.isFinal else { draft = sentence; out.append(sentence); continue }
            draft = nil
            alone = false
            kept.append(sentence)
            kept.removeAll { $0.end < clock - 40 }
            if !whispering {
                if let rest = rest(of: sentence) { out.append(rest) }
            } else if korean(sentence) == false {
                out += giveBack(at: sentence.start)
                leave = true
            } else { out += confirmed() }
        }
        return (out, leave)
    }

    /// Whether Whisper can take over now: at the end of the sentence that Transcribe just finished,
    /// if the sound since then is short enough to send again. Returns that time.
    mutating func takeOver(clock: Double) -> Double? {
        guard !whispering, draft == nil, let last = kept.last, korean(last) == true, clock - last.end <= Self.reach else { return nil }
        whispering = true
        shown = max(shown, last.end)
        return shown
    }

    /// A finished sentence of Whisper. An empty one says that nothing was said there.
    mutating func whisper(_ sentence: SpeechSegment, now: TimeInterval) -> [SpeechSegment] {
        guard whispering, sentence.end > shown, sentence.end > waiting.last?.sentence.end ?? 0 else { return [] }
        waiting.append((sentence, now))
        return confirmed()
    }

    /// Transcribe is lost: what waits for it is shown now.
    mutating func transcribeLost() -> [SpeechSegment] {
        alone = true
        return confirmed()
    }

    /// Sentences that have waited long enough.
    mutating func due(now: TimeInterval, patience: TimeInterval = SpeechJoin.patience) -> (captions: [SpeechSegment], leave: Bool) {
        var out: [SpeechSegment] = []
        while let first = waiting.first, now - first.since >= patience {
            if let draft, korean(draft) == false, draft.start < first.sentence.end { return (out + giveBack(at: draft.start), true) }
            out += next()
        }
        return (out, false)
    }

    /// Transcribe gives the captions again, from what Whisper did not finish.
    mutating func giveBack() -> [SpeechSegment] {
        guard whispering else { return [] }
        whispering = false
        waiting = []
        return kept.compactMap { rest(of: $0) }
    }
    private mutating func giveBack(at start: Double) -> [SpeechSegment] {
        var out: [SpeechSegment] = []
        while let first = waiting.first, first.sentence.end <= start + Self.slack { out += next() }
        return out + giveBack()
    }

    private mutating func confirmed() -> [SpeechSegment] {
        var out: [SpeechSegment] = []
        let heard = kept.last?.end ?? 0
        while let first = waiting.first, alone || !twoWay || heard >= first.sentence.end - Self.slack { out += next() }
        return out
    }
    private mutating func next() -> [SpeechSegment] {
        let sentence = waiting.removeFirst().sentence
        shown = sentence.end
        return sentence.text.isEmpty ? [] : [sentence]
    }

    /// The part of Transcribe's sentence that Whisper has not captioned.
    private func rest(of sentence: SpeechSegment) -> SpeechSegment? {
        guard sentence.start < shown, sentence.end > 0 else { return sentence }
        let words = sentence.words.filter { $0.start >= shown }
        guard !words.isEmpty else { return nil }
        var rest = sentence
        rest.words = words
        rest.start = words[0].start
        rest.text = words.map(\.text).joined(separator: " ")
        return rest
    }
}
