import Foundation

/// Finder launches rarely inherit the user's terminal PATH. Probe executable files
/// directly, without starting a shell or running a provider during discovery.
struct AgentCLI {
    let home: URL
    let searchPath: String
    let systemDirectories: [String]

    /// How many entries of `~/.nvm/versions/node` are looked at.
    static let maxNodeVersions = 200

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser,
         searchPath: String = ProcessInfo.processInfo.environment["PATH"] ?? "",
         systemDirectories: [String] = ["/opt/homebrew/bin", "/usr/local/bin"]) {
        self.home = home
        self.searchPath = searchPath
        self.systemDirectories = systemDirectories
    }

    static func isExecutable(_ path: String) -> Bool {
        guard path.hasPrefix("/"), !path.utf8.contains(0) else { return false }
        let manager = FileManager.default
        let target = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        guard manager.isExecutableFile(atPath: path),
              let values = try? target.resourceValues(forKeys: [.isRegularFileKey]) else { return false }
        return values.isRegularFile == true
    }

    static func command(for provider: String) -> String? {
        switch provider {
        case "Claude": return "claude"
        case "Codex": return "codex"
        case "Kiro": return "kiro-cli"
        default: return nil
        }
    }

    /// `MAJOR.MINOR.PATCH` of an nvm folder name such as `v20.11.1`; anything else is not a version.
    static func nodeVersion(_ name: String) -> [UInt64]? {
        let text = name.hasPrefix("v") ? name.dropFirst() : Substring(name)
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        var version: [UInt64] = []
        for part in parts {
            guard !part.isEmpty, part.unicodeScalars.allSatisfy({ ("0"..."9").contains($0) }),
                  let number = UInt64(part) else { return nil }
            version.append(number)
        }
        return version
    }

    /// The `bin` folders of the node versions nvm installed, newest first. Only the folder is
    /// read; nvm's own scripts are not run.
    func nodeVersionDirectories() -> [String] {
        let root = home.appendingPathComponent(".nvm/versions/node", isDirectory: true)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return names.prefix(Self.maxNodeVersions)
            .compactMap { name in Self.nodeVersion(name).map { (version: $0, name: name) } }
            .sorted { $1.version.lexicographicallyPrecedes($0.version) }
            .map { root.appendingPathComponent($0.name).appendingPathComponent("bin").path }
    }

    /// Every file `find` tries, in order: the user's own links, Homebrew, the earlier Claude
    /// installer, npm's global folder, nvm's node versions (newest first), then absolute PATH
    /// entries.
    func candidates(_ provider: String) -> [String] {
        guard let command = Self.command(for: provider) else { return [] }
        var directories = [home.appendingPathComponent(".local/bin").path]
        if provider == "Codex" {
            directories.append(home.appendingPathComponent(".codex/packages/standalone/current/bin").path)
        }
        directories += systemDirectories
        var files = directories.map { URL(fileURLWithPath: $0, isDirectory: true).appendingPathComponent(command).path }
        if provider == "Claude" {
            files.append(home.appendingPathComponent(".claude/local/claude").path)
        }
        let later = [home.appendingPathComponent(".npm-global/bin").path] + nodeVersionDirectories()
            + searchPath.split(separator: ":").filter { $0.hasPrefix("/") }.map(String.init)
        files += later.map { URL(fileURLWithPath: $0, isDirectory: true).appendingPathComponent(command).path }
        var visited = Set<String>()
        return files.filter { visited.insert($0).inserted }
    }

    /// Looked up again on every request, so a reinstall or an update that moves the files is
    /// picked up. The stable link is kept: the installer may replace its target at the next update.
    func find(_ provider: String) -> String? {
        candidates(provider).first(where: Self.isExecutable)
    }

    /// A manually chosen executable wins while it can still be run.
    func resolve(_ provider: String, override: String) -> String? {
        if Self.isExecutable(override) { return override }
        return find(provider)
    }

    /// Where the file picker opens: the folder of a CLI found now, otherwise the first folder an
    /// installer usually uses that exists, otherwise the home folder.
    func suggestedDirectory(for provider: String) -> URL {
        if let found = find(provider) {
            return URL(fileURLWithPath: found).deletingLastPathComponent()
        }
        let usual = [home.appendingPathComponent(".local/bin").path] + systemDirectories
            + [home.appendingPathComponent(".npm-global/bin").path]
        for path in usual {
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue {
                return URL(fileURLWithPath: path, isDirectory: true)
            }
        }
        return home
    }
}
