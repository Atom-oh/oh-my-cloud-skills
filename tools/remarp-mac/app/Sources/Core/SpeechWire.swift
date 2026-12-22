import Foundation

/// Amazon Transcribe's streaming messages: one event-stream frame in each WebSocket message. The
/// address is signed by the platform; the frames themselves are not.
enum SpeechWire {
    struct Frame: Equatable { var headers: [String: String], payload: Data }

    /// A piece of sound; an empty one ends the stream.
    static func audio(_ sound: Data) -> Data {
        frame([(":content-type", "application/octet-stream"), (":event-type", "AudioEvent"), (":message-type", "event")], sound)
    }

    static func frame(_ headers: [(String, String)], _ payload: Data) -> Data {
        var head = Data()
        for (name, value) in headers {
            head.append(UInt8(name.utf8.count))
            head.append(contentsOf: name.utf8)
            head.append(7) // a string
            head.append(contentsOf: [UInt8(value.utf8.count >> 8), UInt8(value.utf8.count & 0xFF)])
            head.append(contentsOf: value.utf8)
        }
        var out = Data()
        func append(_ number: UInt32) { withUnsafeBytes(of: number.bigEndian) { out.append(contentsOf: $0) } }
        append(UInt32(16 + head.count + payload.count))
        append(UInt32(head.count))
        append(checksum(out))
        out.append(head)
        out.append(payload)
        append(checksum(out))
        return out
    }

    /// Nil when it is cut, damaged or not such a frame.
    static func parse(_ message: Data) -> Frame? {
        let bytes = [UInt8](message)
        func number(_ at: Int) -> Int { bytes[at..<at + 4].reduce(0) { $0 << 8 | Int($1) } }
        guard bytes.count >= 16, number(0) == bytes.count, number(4) <= bytes.count - 16,
              number(8) == Int(checksum(bytes[..<8])), number(bytes.count - 4) == Int(checksum(bytes[..<(bytes.count - 4)])) else { return nil }
        let end = 12 + number(4)
        var at = 12, headers: [String: String] = [:]
        while at < end {
            let name = at + 1 + Int(bytes[at])
            // Transcribe sends only strings.
            guard name + 3 <= end, bytes[name] == 7 else { return nil }
            let value = name + 3, next = value + Int(bytes[name + 1]) << 8 + Int(bytes[name + 2])
            guard next <= end else { return nil }
            headers[String(decoding: bytes[(at + 1)..<name], as: UTF8.self)] = String(decoding: bytes[value..<next], as: UTF8.self)
            at = next
        }
        return Frame(headers: headers, payload: Data(bytes[end..<(bytes.count - 4)]))
    }

    /// What one message says. An error's own text is never used: it can hold the signed address.
    static func segments(_ message: Data) throws -> [SpeechSegment] {
        guard let frame = parse(message) else { throw TranslationProblem.network }
        guard frame.headers[":message-type"] == "event" else {
            throw frame.headers[":exception-type"] == "LimitExceededException" ? TranslationProblem.busy : .network
        }
        guard frame.headers[":event-type"] == "TranscriptEvent",
              let object = (try? JSONSerialization.jsonObject(with: frame.payload)) as? [String: Any],
              let results = (object["Transcript"] as? [String: Any])?["Results"] as? [[String: Any]] else { return [] }
        return results.compactMap { result in
            let best = (result["Alternatives"] as? [[String: Any]])?.first
            guard let id = result["ResultId"] as? String, let text = best?["Transcript"] as? String else { return nil }
            var words: [SpeechSegment.Word] = []
            for item in best?["Items"] as? [[String: Any]] ?? [] {
                guard let content = item["Content"] as? String else { continue }
                if item["Type"] as? String != "punctuation" { words.append(.init(text: content, start: number(item["StartTime"]))) }
                else if !words.isEmpty { words[words.count - 1].text += content }
            }
            return SpeechSegment(id: id, text: text, isFinal: result["IsPartial"] as? Bool == false, language: result["LanguageCode"] as? String,
                                 start: number(result["StartTime"]), end: number(result["EndTime"]), words: words)
        }
    }
    private static func number(_ value: Any?) -> Double { (value as? NSNumber)?.doubleValue ?? 0 }

    /// What Whisper's server says. It speaks JSON and takes the sound without a frame.
    enum Whisper: Equatable {
        case ready, tokenAccepted, draft, sentence(String, start: Double, end: Double)
        case refused(String), closed, other
    }
    static func whisper(_ message: Data) -> Whisper? {
        guard let object = (try? JSONSerialization.jsonObject(with: message)) as? [String: Any], let type = object["type"] as? String else { return nil }
        switch type {
        case "ready": return .ready
        case "token_ok": return .tokenAccepted
        case "partial": return .draft
        case "final":
            let start = number(object["start"]), end = number(object["end"])
            guard let text = object["text"] as? String, start >= 0, end > start else { return nil }
            return .sentence(text.trimmingCharacters(in: .whitespacesAndNewlines), start: start, end: end)
        case "refused": return .refused(object["reason"] as? String ?? "")
        case "closed", "expired", "overloaded": return .closed
        default: return .other
        }
    }
    static func json(_ object: [String: Any]) -> String {
        (try? JSONSerialization.data(withJSONObject: object)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    /// CRC-32 as zlib computes it.
    static func checksum(_ bytes: some Sequence<UInt8>) -> UInt32 {
        var sum = ~UInt32(0)
        table.withUnsafeBufferPointer { table in
            for byte in bytes { sum = sum >> 8 ^ table[Int((sum ^ UInt32(byte)) & 0xFF)] }
        }
        return ~sum
    }
    private static let table: [UInt32] = (0..<256).map { index in
        (0..<8).reduce(UInt32(index)) { value, _ in value >> 1 ^ (value & 1 == 1 ? 0xEDB8_8320 : 0) }
    }
}

/// The platform's answers about live translation.
enum SpeechAPI {
    /// Why it refused, from the code only.
    static func problem(_ status: Int, _ body: Data) -> TranslationProblem {
        let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        switch (status, object?["code"] as? String) {
        case (401, _): return .signInRequired
        case (403, _): return .notAllowed
        // Its routes never answer 404: this server does not have them yet.
        case (404, _): return .unavailable
        case (_, "unsupported_language_pair"): return .language
        case (_, "too_many_sessions"): return .tooManySessions
        case (_, "limit_reached"): return .limited(when(object?["resetsAt"]))
        case (_, "temporarily_unavailable"): return .busy
        default: return .network
        }
    }

    /// Why the status answer says that it cannot start now.
    static func problem(in status: Data, for languages: TranslationLanguages) -> TranslationProblem? {
        guard let object = (try? JSONSerialization.jsonObject(with: status)) as? [String: Any] else { return .network }
        let known = object["languages"] as? [String] ?? [], both = object["auto"] as? [String] ?? []
        guard languages.twoWay ? Set(both) == ["ko", "en"] : known.contains(languages.source) && known.contains(languages.target) else { return .language }
        let limits = object["limits"] as? [String: Any] ?? [:], used = object["used"] as? [String: Any] ?? [:]
        for (count, limit) in [("sessions", "sessionsPerDay"), ("audioSeconds", "audioSecondsPerDay"), ("characters", "charactersPerDay")] {
            if let count = (used[count] as? NSNumber)?.doubleValue, let limit = (limits[limit] as? NSNumber)?.doubleValue, count >= limit {
                return .limited(when(object["resetsAt"]))
            }
        }
        if let open = object["open"] as? [Any], let limit = (limits["openSessions"] as? NSNumber)?.intValue, open.count >= limit { return .tooManySessions }
        return nil
    }

    /// Whether the server can recognize Korean with Whisper. Nil when this is no status answer.
    static func offersWhisper(_ status: Data) -> Bool? {
        guard let object = (try? JSONSerialization.jsonObject(with: status)) as? [String: Any] else { return nil }
        return ((object["whisper"] as? [String: Any])?["languages"] as? [String])?.contains("ko") ?? false
    }

    static func longestText(in status: Data) -> Int? {
        let object = (try? JSONSerialization.jsonObject(with: status)) as? [String: Any]
        let longest = ((object?["limits"] as? [String: Any])?["charactersPerRequest"] as? NSNumber)?.intValue ?? 0
        return longest > 0 ? longest : nil
    }

    /// The text in pieces of at most `longest` code points, cut after a sentence if there is one,
    /// else at a space.
    static func pieces(_ text: String, longest: Int) -> [String] {
        var rest = Array(text.unicodeScalars), out: [String] = []
        func add(_ part: ArraySlice<Unicode.Scalar>) {
            let piece = String(String.UnicodeScalarView(part)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !piece.isEmpty { out.append(piece) }
        }
        while rest.count > longest {
            let part = rest[..<longest]
            let end = part.lastIndex { ".?!。？！".unicodeScalars.contains($0) } ?? part.lastIndex(of: " ") ?? longest - 1
            add(rest[...end])
            rest.removeSubrange(...end)
        }
        add(rest[...])
        return out
    }

    private static func when(_ seconds: Any?) -> String? {
        guard let seconds = (seconds as? NSNumber)?.doubleValue else { return nil }
        let format = DateFormatter()
        format.locale = Locale(identifier: "ko_KR")
        format.dateFormat = "M월 d일 a h:mm"
        return format.string(from: Date(timeIntervalSince1970: seconds))
    }
}
