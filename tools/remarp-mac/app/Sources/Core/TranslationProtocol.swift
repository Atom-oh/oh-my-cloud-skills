import Foundation

/// Why live translation is not running, in words that say what to do next.
indirect enum TranslationProblem: Error, Equatable {
    case systemTooOld, notInstalled, notRunning, notReady, loginRequired, permission, recording, interpreting, busy
    case updateNeeded, language, noAnswer, stopUnconfirmed
    /// A new start failed while it is still not known whether the session before it stopped.
    case unconfirmedStart(TranslationProblem)
    /// TTOBAK refused, with its own explanation.
    case refused(String)
    /// It ran and then ended without a request from here, with TTOBAK's reason if it gave one.
    case ended(String?)
    /// A start that was given up, and a stop of a session that is not running.
    case cancelled, notInterpreting

    var message: String {
        switch self {
        case .systemTooOld: return "실시간 번역은 macOS 14.2 이상에서 사용할 수 있습니다."
        case .notInstalled: return "TTOBAK이 설치되어 있지 않습니다. TTOBAK Mac 앱을 설치하고 로그인한 뒤 다시 켜세요."
        case .notRunning: return "TTOBAK이 실행 중이 아닙니다. TTOBAK을 열고 로그인한 뒤 다시 켜세요."
        case .notReady: return "TTOBAK이 아직 준비되지 않았습니다. TTOBAK 화면이 열린 뒤 다시 켜세요."
        case .loginRequired: return "TTOBAK에 로그인되어 있지 않습니다. TTOBAK에서 로그인한 뒤 다시 켜세요."
        case .permission: return "TTOBAK에 마이크 또는 시스템 오디오 권한이 없습니다. TTOBAK을 열어 권한을 허용한 뒤 다시 켜세요."
        case .recording: return "TTOBAK이 녹음하거나 녹음을 저장하는 중에는 번역을 켤 수 없습니다. 끝난 뒤 다시 켜세요."
        case .interpreting: return "TTOBAK에서 이미 통역 중입니다. TTOBAK에서 통역을 끈 뒤 다시 켜세요."
        case .busy: return "TTOBAK이 다른 작업을 하는 중이거나 확인 창이 열려 있습니다. TTOBAK을 확인한 뒤 다시 켜세요."
        case .updateNeeded: return "설치된 TTOBAK이 슬라이드 자막을 지원하지 않습니다. TTOBAK을 최신 버전으로 업데이트하고 다시 여세요."
        case .language: return "TTOBAK이 선택한 언어 조합을 지원하지 않습니다. 다른 언어를 고르세요."
        case .noAnswer: return "TTOBAK이 응답하지 않습니다. TTOBAK을 확인한 뒤 다시 켜세요."
        case .stopUnconfirmed: return "번역이 꺼졌는지 확인하지 못했습니다. 보통 30초 안에 저절로 꺼집니다. TTOBAK에서 통역이 꺼졌는지 확인하세요."
        case .unconfirmedStart(let problem):
            return problem.message + " 앞서 끈 번역이 실제로 꺼졌는지도 확인하지 못했으니 TTOBAK에서 확인하세요."
        case .refused(let reason):
            // The socket's own messages are English; the page's are Korean and name the cause.
            let korean = reason.unicodeScalars.contains { (0xAC00...0xD7A3).contains($0.value) }
            return "TTOBAK이 번역을 시작하지 못했습니다." + (korean ? " " + reason.prefix(160) : " 잠시 뒤 다시 켜 보고, 계속되면 TTOBAK을 확인하세요.")
        case .ended("silence"): return "10분 동안 말이 없어 번역이 꺼졌습니다. 필요하면 다시 켜세요."
        case .ended("idle"): return "Remarp가 30초 동안 자막을 가져오지 못해 번역이 꺼졌습니다. 필요하면 다시 켜세요."
        case .ended("sleep"): return "Mac이 잠자기에 들어가 번역이 꺼졌습니다."
        case .ended("recording"): return "TTOBAK이 녹음을 시작해 번역이 꺼졌습니다."
        case .ended("network"): return "연결이 끊어져 번역이 꺼졌습니다. 네트워크를 확인한 뒤 다시 켜세요."
        // No reason, or one this version does not know: signing out, for example.
        case .ended: return "번역이 꺼졌습니다. 필요하면 다시 켜세요."
        case .cancelled: return "번역을 켜는 중에 취소했습니다."
        case .notInterpreting: return "번역이 켜져 있지 않습니다."
        }
    }
}

/// What the speaker says and what the captions show. `auto` listens for Korean and English and
/// captions each in the other one, so it has no separate translation language.
struct TranslationLanguages: Equatable {
    static let auto = "auto"
    static let sources = [auto, "ko", "en"], targets = ["en", "ko"]

    private(set) var source = Self.auto
    private(set) var target = "en"

    init() {}
    init(source: String, target: String) {
        self.target = target
        choose(source: source)
    }

    var twoWay: Bool { source == Self.auto }

    /// Not the same language twice, and TTOBAK takes Japanese or Chinese, never both.
    static func pairs(_ source: String, _ target: String) -> Bool {
        source != target && Set([source, target]) != ["ja", "zh"]
    }

    /// The language that was not chosen gives way when the two do not go together.
    mutating func choose(source new: String) {
        let old = source
        source = new
        guard new != Self.auto, !Self.pairs(new, target) else { return }
        target = [old, "ko", "en"].first { $0 != Self.auto && Self.pairs(new, $0) } ?? "en"
    }
    mutating func choose(target new: String) {
        let old = target
        target = new
        guard !twoWay, !Self.pairs(source, new) else { return }
        source = [old, "ko", "en"].first { Self.pairs($0, new) } ?? Self.auto
    }

    static func name(_ code: String) -> String {
        switch code {
        case auto: return "자동 (한국어 ↔ 영어)"
        case "ko": return "한국어"
        case "en": return "영어"
        case "ja": return "일본어"
        case "zh": return "중국어"
        default: return Locale(identifier: "ko").localizedString(forLanguageCode: code) ?? code
        }
    }
    var title: String { twoWay ? "한국어 ↔ 영어" : "\(Self.name(source)) → \(Self.name(target))" }

    /// The `interpret` parameters. TTOBAK's own caption windows stay closed and its window stays
    /// behind. `languages` is what earlier protocol versions require.
    var request: [String: Any] {
        ["languages": twoWay ? ["ko", "en"] : [target], "quiet": true, "overlay": false,
         "sourceLang": source, "targetLang": twoWay ? Self.auto : target]
    }
}

/// TTOBAK's control protocol: one JSON line to its local socket, one JSON line back.
enum TtobakWire {
    /// What `status` must list before `interpret` is sent. An older TTOBAK ignores fields it does
    /// not know: it would answer ok, come to the front and open its own caption windows.
    static let features: Set<String> = ["interpret_quiet", "interpret_languages", "interpret_captions"]

    static func line(_ action: String, _ fields: [String: Any] = [:]) -> Data {
        var object = fields
        object["v"] = 1
        object["id"] = UUID().uuidString
        object["action"] = action
        var data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
        data.append(0x0A)
        return data
    }

    /// `interpret_stop` for one session. Without `session` TTOBAK would stop whatever is running,
    /// so there is no other way to ask for it here.
    static func stop(_ session: String) -> Data { line("interpret_stop", ["session": session]) }

    /// The `data` of a successful reply, or the problem it reports.
    static func data(from reply: Data) throws -> [String: Any] {
        guard let object = (try? JSONSerialization.jsonObject(with: reply)) as? [String: Any],
              let ok = object["ok"] as? Bool else { throw TranslationProblem.noAnswer }
        if ok { return object["data"] as? [String: Any] ?? [:] }
        let error = object["error"] as? [String: Any]
        throw problem(error?["code"] as? String ?? "", error?["message"] as? String ?? "")
    }

    static func problem(_ code: String, _ message: String) -> TranslationProblem {
        switch code {
        case "login_required": return .loginRequired
        case "app_not_ready": return .notReady
        case "permission_required": return .permission
        case "busy": return .busy
        case "timeout": return .noAnswer
        // The features were checked first, so a refused request is its choice of languages.
        case "bad_request": return .language
        case "unsupported_feature", "unsupported_version", "captions_unsupported": return .updateNeeded
        case "not_interpreting": return .notInterpreting
        default: return .refused(message)
        }
    }

    /// The part of `status` that decides whether translation can start.
    struct Status: Equatable {
        /// Why it cannot start now, the first thing to fix first.
        var problem: TranslationProblem?
        var sources: [String]?, targets: [String]?

        init(_ data: [String: Any]) {
            let listed = Set(data["features"] as? [String] ?? [])
            let working = Set(data["updateBusyReasons"] as? [String] ?? [])
            let recording = (data["native"] as? [String: Any])?["recording"] as? Bool == true
            let languages = data["interpretLanguages"] as? [String: Any]
            sources = (languages?["source"] as? [String]).flatMap { $0.isEmpty ? nil : $0 }
            targets = (languages?["target"] as? [String]).flatMap { $0.isEmpty ? nil : $0 }
            if !TtobakWire.features.isSubset(of: listed) { problem = .updateNeeded }
            else if data["signedIn"] as? Bool == nil { problem = .notReady }
            else if data["signedIn"] as? Bool == false { problem = .loginRequired }
            else if recording || !working.isDisjoint(with: ["recording", "notes", "finalizing", "uploading", "preparing"]) { problem = .recording }
            else if working.contains("interpreting") { problem = .interpreting }
        }

        func offers(_ languages: TranslationLanguages) -> Bool {
            sources?.contains(languages.source) != false && (languages.twoWay || targets?.contains(languages.target) != false)
        }
    }

    /// One reply to `captions`: the running session's last lines, oldest first.
    struct Captions: Equatable {
        struct Line: Equatable { var id: String, text: String }
        var active: Bool, reconnecting: Bool
        /// The session has ended, rather than not being reported yet.
        var over: Bool
        var lines: [Line]
        var stopped: String?, session: String?

        init(_ data: [String: Any]) {
            active = data["active"] as? Bool == true
            reconnecting = data["phase"] as? String == "reconnecting"
            over = !active && (data["phase"] as? String == "stopped" || data["stopped"] is String)
            stopped = data["stopped"] as? String
            session = data["session"] as? String
            // Only the translation is shown. It equals the original when the speaker already used
            // the caption language.
            lines = (data["lines"] as? [[String: Any]] ?? []).suffix(8).compactMap { line in
                guard let id = line["id"] as? String, let raw = line["translated"] as? String else { return nil }
                let text = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                return text.isEmpty ? nil : Line(id: id, text: String(text.prefix(600)))
            }
        }
    }
}

/// Which lines are on screen: the last two, each for as long as it takes to read.
struct CaptionTrack {
    private var known: [String: (text: String, since: TimeInterval)] = [:]

    static func hold(_ text: String) -> TimeInterval { min(max(3 + Double(text.count) * 0.07, 4), 12) }

    mutating func update(_ lines: [TtobakWire.Captions.Line], now: TimeInterval) -> [String] {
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
