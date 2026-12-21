import Foundation

enum CoreError: LocalizedError {
    case failed(String)
    var errorDescription: String? {
        switch self { case .failed(let message): return message }
    }
}

/// The Rust core, called in process. Requests run one at a time on a background queue, so a
/// long build never blocks the main thread.
enum CoreBridge {
    private static let queue = DispatchQueue(label: "remarp.core", qos: .userInitiated)
    /// AI CLI calls (`agent`, `animate`) can take minutes; they run beside the library calls,
    /// not in front of them.
    private static let agentQueue = DispatchQueue(label: "remarp.core.agents", qos: .userInitiated, attributes: .concurrent)
    /// The pre-publish check reads the audience folder for up to 20 s while the destination sheet
    /// is open; it runs beside the library calls that sheet and the rest of the app make. It is
    /// concurrent, so a check left over from a cancelled publish never delays the next one.
    private static let checkQueue = DispatchQueue(label: "remarp.core.check", qos: .userInitiated, attributes: .concurrent)

    static func call(_ op: String, _ args: [String: Any]) async throws -> Any {
        var request = args
        request["op"] = op
        let body = try JSONSerialization.data(withJSONObject: request)
        let text = String(decoding: body, as: UTF8.self)
        return try await withCheckedThrowingContinuation { continuation in
            let lane = op == "agent" || op == "animate" || op == "presentationAssist" ? agentQueue
                : op == "publish_check" ? checkQueue : queue
            lane.async {
                guard let raw = remarp_call(text) else {
                    continuation.resume(throwing: CoreError.failed("코어가 응답하지 않았습니다.")); return
                }
                let reply = String(cString: raw)
                remarp_free(raw)
                guard let object = try? JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any] else {
                    continuation.resume(throwing: CoreError.failed("코어 응답을 읽지 못했습니다.")); return
                }
                if object["ok"] as? Bool == true {
                    continuation.resume(returning: object["result"] ?? NSNull())
                } else {
                    continuation.resume(throwing: CoreError.failed(object["error"] as? String ?? "알 수 없는 오류"))
                }
            }
        }
    }
}
