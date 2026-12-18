import Foundation

/// CLI discovery against fake installs in a temporary home. Nothing found is ever run.
func checkAgentCLI() throws {
    let manager = FileManager.default
    let home = manager.temporaryDirectory.appendingPathComponent("CLI check " + UUID().uuidString)
    defer { try? manager.removeItem(at: home) }
    func executable(_ relative: String) throws -> URL {
        let url = home.appendingPathComponent(relative)
        try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\nexit 1\n".utf8).write(to: url)
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url
    }
    let brew = home.appendingPathComponent("homebrew/bin")
    let finder = AgentCLI(home: home, searchPath: ":.:relative/bin", systemDirectories: [brew.path])
    check(finder.find("Claude") == nil, "missing CLI and relative PATH entries are ignored")
    check(finder.suggestedDirectory(for: "Claude").standardizedFileURL == home.standardizedFileURL,
          "with no install folder the picker opens in the home folder")

    // nvm folders: only MAJOR.MINOR.PATCH names, compared as numbers, newest first.
    check(AgentCLI.nodeVersion("v20.11.1") == [20, 11, 1] && AgentCLI.nodeVersion("18.2.0") == [18, 2, 0],
          "nvm version names parse")
    let invalid = ["system", "v20", "v1.2.3.4", "v1.2.3-rc.1", "v1..3", "vv1.2.3", "v99999999999999999999.0.0", "v-1.2.3", "v١.2.3", ""]
    check(invalid.allSatisfy { AgentCLI.nodeVersion($0) == nil }, "other nvm folder names are ignored")
    let nvm = home.appendingPathComponent(".nvm/versions/node")
    for name in ["v9.11.2", "v20.9.0", "v18.2.0", "v20.11.1", "v22.1.0", "system", "v20"] {
        try manager.createDirectory(at: nvm.appendingPathComponent(name + "/bin"), withIntermediateDirectories: true)
    }
    check(finder.nodeVersionDirectories() == ["v22.1.0", "v20.11.1", "v20.9.0", "v18.2.0", "v9.11.2"]
              .map { nvm.appendingPathComponent($0 + "/bin").path },
          "nvm versions sort by number, not by name")
    let older = try executable(".nvm/versions/node/v9.11.2/bin/claude")
    check(finder.find("Claude") == older.path, "an nvm install is found without a PATH entry")
    let middle = try executable(".nvm/versions/node/v20.9.0/bin/claude")
    check(finder.find("Claude") == middle.path, "v20.9.0 comes before v9.11.2")
    let newest = try executable(".nvm/versions/node/v20.11.1/bin/claude")
    check(finder.find("Claude") == newest.path,
          "v20.11.1 comes before v20.9.0, and v22.1.0 without the CLI is skipped")
    _ = try executable(".nvm/versions/node/system/bin/claude")
    check(finder.find("Claude") == newest.path, "a non-version nvm folder is not used")

    let npm = try executable(".npm-global/bin/claude")
    check(finder.find("Claude") == npm.path, "npm's global folder comes before nvm")
    let legacy = try executable(".claude/local/claude")
    check(finder.find("Claude") == legacy.path, "the earlier Claude installer comes before npm")
    check(AgentCLI(home: home, searchPath: "", systemDirectories: []).find("Codex") == nil,
          "the earlier Claude installer is only for Claude")
    let fallback = try executable("homebrew/bin/claude")
    check(finder.find("Claude") == fallback.path, "Homebrew comes before the earlier Claude installer")
    let local = try executable(".local/bin/claude")
    let version = try executable("versions/claude-1")
    try manager.removeItem(at: local)
    try manager.createSymbolicLink(at: local, withDestinationURL: version)
    check(finder.find("Claude") == local.path, "Finder finds the stable user link ahead of Homebrew")
    check(finder.suggestedDirectory(for: "Claude").path == local.deletingLastPathComponent().path,
          "the picker opens in the found CLI's folder")
    check(finder.resolve("Claude", override: fallback.path) == fallback.path, "a valid manual setting wins")
    try manager.removeItem(at: version)
    check(finder.resolve("Claude", override: local.path) == fallback.path,
          "a stale link is looked up again and falls back to Homebrew")
    let updated = try executable("versions/claude-2")
    try manager.removeItem(at: local)
    try manager.createSymbolicLink(at: local, withDestinationURL: updated)
    check(finder.resolve("Claude", override: "") == local.path, "an updated link is found on the next request")
    try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fallback.path)
    try manager.removeItem(at: local)
    check(finder.find("Claude") == legacy.path, "a non-executable file is ignored")
    check(!AgentCLI.isExecutable(brew.path), "a directory is not a CLI")
    check(finder.suggestedDirectory(for: "Kiro").path == home.appendingPathComponent(".local/bin").path,
          "with nothing found the picker opens in ~/.local/bin")

    // More nvm entries than any cap would keep, valid and not, in the folder's own order: all
    // valid versions are kept and sorted, and the only install (in the oldest) is found.
    let crowded = home.appendingPathComponent("crowded")
    let crowdedNVM = crowded.appendingPathComponent(".nvm/versions/node")
    var versions = (0..<260).map { "v\($0 % 13).\($0 / 13).\($0 % 7)" }
    versions += (0..<120).map { "not-a-version-\($0)" } + ["v0.0.1"]
    for name in versions {
        try manager.createDirectory(at: crowdedNVM.appendingPathComponent(name + "/bin"), withIntermediateDirectories: true)
    }
    for name in versions where AgentCLI.nodeVersion(name) == nil {
        _ = try executable("crowded/.nvm/versions/node/\(name)/bin/codex")
    }
    let oldest = try executable("crowded/.nvm/versions/node/v0.0.1/bin/codex")
    let many = AgentCLI(home: crowded, searchPath: "", systemDirectories: [])
    let expected = versions.compactMap(AgentCLI.nodeVersion).sorted { $1.lexicographicallyPrecedes($0) }
    let listed = many.nodeVersionDirectories().map {
        AgentCLI.nodeVersion(URL(fileURLWithPath: $0).deletingLastPathComponent().lastPathComponent) ?? []
    }
    check(listed.count == 261 && listed == expected, "every valid nvm version is kept and sorted, however many there are")
    check(many.find("Codex") == oldest.path, "the only nvm install is found among hundreds of entries")

    let codex = try executable(".codex/packages/standalone/current/bin/codex")
    check(finder.find("Codex") == codex.path, "standalone Codex works without a PATH entry")
    _ = try executable(".local/bin/kirocrew")
    check(finder.find("Kiro") == nil, "unrelated apps do not match Kiro")
    let kiro = try executable(".local/bin/kiro-cli")
    check(finder.find("Kiro") == kiro.path, "Kiro uses kiro-cli")
    let custom = try executable("my bin/claude")
    let terminal = AgentCLI(home: brew, searchPath: custom.deletingLastPathComponent().path, systemDirectories: [])
    check(terminal.find("Claude") == custom.path, "absolute PATH entries support spaces")
    check(terminal.find("Unknown") == nil && terminal.candidates("Unknown").isEmpty,
          "only supported providers are discovered")
}
