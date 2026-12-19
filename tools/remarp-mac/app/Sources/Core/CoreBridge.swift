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

    static func call(_ op: String, _ args: [String: Any]) async throws -> Any {
        var request = args
        request["op"] = op
        let body = try JSONSerialization.data(withJSONObject: request)
        let text = String(decoding: body, as: UTF8.self)
        return try await withCheckedThrowingContinuation { continuation in
            (op == "agent" || op == "animate" || op == "presentationAssist" ? agentQueue : queue).async {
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
