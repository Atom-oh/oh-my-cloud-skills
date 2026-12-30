import Foundation

/// Why live translation is not running, in words that say what to do next.
enum TranslationProblem: Error, Equatable {
    case systemTooOld, microphoneDenied, noAudio
    case signInRequired, notAllowed, limited(String?), tooManySessions, language
    case network, blocked, busy, translation, unavailable
    /// It ended by itself, which is not a fault.
    case silence, sleep

    var message: String {
        switch self {
        case .systemTooOld: return "실시간 번역은 macOS 14.2 이상에서 사용할 수 있습니다."
        case .microphoneDenied: return "마이크 권한이 꺼져 있습니다. 시스템 설정 ▸ 개인정보 보호 및 보안 ▸ 마이크에서 Slidory를 켠 뒤 다시 켜세요."
        case .noAudio: return "마이크나 시스템 소리를 들을 수 없습니다. 소리 입력 장치를 확인한 뒤 다시 켜세요."
        case .signInRequired: return "실시간 번역은 플랫폼에 로그인해야 쓸 수 있습니다. 로그인한 뒤 다시 켜세요."
        case .notAllowed: return "이 계정은 실시간 번역을 사용할 수 없습니다. 관리자에게 문의하세요."
        case .limited(let until): return "실시간 번역 사용 한도를 모두 썼습니다." + (until.map { " \($0)부터 다시 쓸 수 있습니다." } ?? " 나중에 다시 켜세요.")
        case .tooManySessions: return "이 계정으로 이미 실시간 번역을 쓰고 있습니다. 다른 Mac에서 끈 뒤 다시 켜세요."
        case .language: return "선택한 언어 조합은 지원하지 않습니다. 다른 언어를 고르세요."
        case .network: return "음성 인식 서버에 연결하지 못했습니다. 네트워크를 확인한 뒤 다시 켜세요."
        case .blocked: return "로그인 서버와는 연결되지만 음성 인식 서버(포트 8443)에 연결하지 못했습니다. 회사나 손님용 네트워크가 막았을 수 있습니다. 휴대폰 핫스팟 같은 다른 네트워크에서 다시 켜세요."
        case .busy: return "실시간 번역 서버가 잠시 바쁩니다. 잠시 뒤 다시 켜세요."
        case .translation: return "번역이 계속 실패해 껐습니다. 잠시 뒤 다시 켜세요."
        case .unavailable: return "실시간 번역 서버를 아직 사용할 수 없습니다."
        case .silence: return "10분 동안 말이 없어 번역이 꺼졌습니다. 필요하면 다시 켜세요."
        case .sleep: return "Mac이 잠자기에 들어가 번역이 꺼졌습니다. 필요하면 다시 켜세요."
        }
    }

    var endedByItself: Bool { self == .silence || self == .sleep }
    /// Worth connecting again without asking anyone.
    var temporary: Bool { self == .network || self == .busy }
}

/// What the speaker says and what the captions show. `auto` listens for Korean and English and
/// captions each in the other one, so it has no separate translation language.
struct TranslationLanguages: Equatable {
    static let auto = "auto"
    static let sources = [auto, "ko", "en", "ja", "zh"], targets = ["ko", "en", "ja", "zh"]

    private(set) var source = Self.auto
    private(set) var target = "en"

    init() {}
    init(source: String, target: String) {
        if Self.targets.contains(target) { self.target = target }
        if Self.sources.contains(source) { choose(source: source) }
    }

    var twoWay: Bool { source == Self.auto }

    /// The language that was not chosen gives way when both are the same.
    mutating func choose(source new: String) {
        let old = source
        source = new
        if new == target { target = [old, "ko", "en"].first { $0 != Self.auto && $0 != new } ?? "en" }
    }
    mutating func choose(target new: String) {
        let old = target
        target = new
        if source == new { source = old }
    }

    /// The language a caption is shown in, for speech in `spoken`.
    func caption(for spoken: String) -> String { twoWay ? (spoken == "ko" ? "en" : "ko") : target }

    /// The language of a recognized sentence: what the recognizer says, else its script.
    func spoken(_ text: String, recognized: String?) -> String {
        guard twoWay else { return source }
        if let code = recognized?.split(separator: "-").first.map({ $0.lowercased() }), code == "ko" || code == "en" { return code }
        return text.unicodeScalars.contains { (0xAC00...0xD7A3).contains($0.value) } ? "ko" : "en"
    }

    static func name(_ code: String) -> String {
        switch code {
        case auto: return "자동 (한국어 ↔ 영어)"
        case "ko": return "한국어"
        case "en": return "영어"
        case "ja": return "일본어"
        case "zh": return "중국어"
        default: return code
        }
    }
    var title: String { twoWay ? "한국어 ↔ 영어" : "\(Self.name(source)) → \(Self.name(target))" }
}

/// What the recognizer heard: one sentence, revised until it is final.
struct SpeechSegment: Equatable {
    struct Word: Equatable { var text: String, start: Double }
    var id: String, text: String, isFinal: Bool, language: String?
    /// Seconds of the sound, and the words with their punctuation.
    var start = 0.0, end = 0.0, words: [Word] = []

    /// Only sounds of hesitation, which are not worth a caption.
    var isFiller: Bool {
        let words = text.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        return words.allSatisfy { $0.range(of: "^(어+|음+|아+|으음+|u+h+|u+m+|e+r+|h+m+)$", options: .regularExpression) != nil }
    }
}

struct CaptionLine: Equatable { var id: String, text: String }

/// Which lines are on screen: the last two, each for as long as it takes to read.
struct CaptionTrack {
    private var known: [String: (text: String, since: TimeInterval)] = [:]

    static func hold(_ text: String) -> TimeInterval { min(max(3 + Double(text.count) * 0.07, 4), 12) }

    mutating func update(_ lines: [CaptionLine], now: TimeInterval) -> [String] {
        var next: [String: (text: String, since: TimeInterval)] = [:]
        for line in lines {
            let before = known[line.id]
            next[line.id] = before?.text == line.text ? before : (line.text, now)
        }
        known = next
        return lines.suffix(2).filter { line in
            guard let shown = next[line.id] else { return false }
            return now - shown.since < Self.hold(line.text)
        }.map(\.text)
    }
}
