import Foundation

/// User preferences kept in UserDefaults.
enum Settings {
    private static var defaults: UserDefaults { .standard }

    /// Speaker-note text sizes offered by the notes pane and the presenter window.
    static let noteSizes = [14, 16, 18, 20, 24, 28, 32, 40, 48, 56]

    static var noteSize: Int {
        get { let v = defaults.integer(forKey: "noteSize"); return v == 0 ? 20 : v }
        set { defaults.set(newValue, forKey: "noteSize") }
    }

    static func steppedNoteSize(_ current: Int, by step: Int) -> Int {
        let index = noteSizes.firstIndex { $0 >= current } ?? noteSizes.count - 1
        return noteSizes[min(max(index + step, 0), noteSizes.count - 1)]
    }

    static var lastDeckID: String? {
        get { defaults.string(forKey: "lastDeckID") }
        set { defaults.set(newValue, forKey: "lastDeckID") }
    }

    /// The languages of live translation. Whether it is on is never stored.
    static var translationLanguages: TranslationLanguages {
        get {
            guard let source = defaults.string(forKey: "translationSource"),
                  let target = defaults.string(forKey: "translationTarget") else { return TranslationLanguages() }
            return TranslationLanguages(source: source, target: target)
        }
        set {
            defaults.set(newValue.source, forKey: "translationSource")
            defaults.set(newValue.target, forKey: "translationTarget")
        }
    }

    /// Translation sessions the platform may still hold for this user, with when they end by
    /// themselves (Unix seconds). A crash, sleep or a lost network leaves one behind.
    static var translationSessions: [String: Double] {
        get { defaults.dictionary(forKey: "translationSessions") as? [String: Double] ?? [:] }
        set { defaults.set(newValue.isEmpty ? nil : newValue, forKey: "translationSessions") }
    }

    /// Deck URLs presented recently, newest first (at most 12).
    struct RecentURL { var url: URL; var title: String; var touched: Date }

    static var recentURLs: [RecentURL] {
        (defaults.array(forKey: "recentURLs") as? [[String: Any]] ?? []).compactMap {
            guard let text = $0["url"] as? String, let url = URL(string: text) else { return nil }
            return RecentURL(url: url, title: $0["title"] as? String ?? text,
                             touched: Date(timeIntervalSince1970: $0["touched"] as? Double ?? 0))
        }
    }

    static func addRecentURL(_ url: URL, title: String) {
        var list = recentURLs.filter { $0.url != url }
        list.insert(RecentURL(url: url, title: title, touched: Date()), at: 0)
        defaults.set(list.prefix(12).map { ["url": $0.url.absoluteString, "title": $0.title,
                                            "touched": $0.touched.timeIntervalSince1970] }, forKey: "recentURLs")
    }

    static let defaultPlatformBaseURL = URL(string: "https://presentation.atomai.click")!

    /// The platform's address; a stored value that is not allowed is ignored.
    static var platformBaseURL: URL {
        guard let text = defaults.string(forKey: "platformBaseURL"), let url = URL(string: text),
              isAllowedPlatformBaseURL(url) else { return defaultPlatformBaseURL }
        return url
    }

    /// Setters cannot throw, so this is a function; a refused URL leaves the old value.
    static func setPlatformBaseURL(_ url: URL) throws {
        guard isAllowedPlatformBaseURL(url) else { throw AuthError.insecureBaseURL }
        defaults.set(url.absoluteString, forKey: "platformBaseURL")
    }

    private static func isAllowedPlatformBaseURL(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased(), !host.isEmpty else { return false }
        switch url.scheme?.lowercased() {
        case "https": return true
        case "http": return host == "localhost" || host == "127.0.0.1"
        default: return false
        }
    }

    static let providers = ["Claude", "Codex", "Kiro"]

    static func agentPathOverride(_ provider: String) -> String { defaults.string(forKey: provider + "Path") ?? "" }
    static func agentPath(_ provider: String) -> String {
        AgentCLI().resolve(provider, override: agentPathOverride(provider)) ?? ""
    }
    static func setAgentPath(_ path: String, for provider: String) { defaults.set(path, forKey: provider + "Path") }
    static func agentModel(_ provider: String) -> String { defaults.string(forKey: provider + "Model") ?? "" }
    static func setAgentModel(_ model: String, for provider: String) { defaults.set(model, forKey: provider + "Model") }
}
