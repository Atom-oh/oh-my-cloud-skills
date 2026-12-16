/// Where an update feed's archives may come from. Each feed maps to one tag family, so a signed
/// item from one channel cannot point an app at another channel's release.
enum UpdateChannel {
    static let releases = "https://github.com/Atom-oh/oh-my-cloud-skills/releases/download/"
    static let archive = "remarp-macos-arm64.zip"
    /// SUFeedURL -> tag prefix. scripts/appcast.py CHANNELS and the installers pin the same pairs.
    static let tagPrefixes = [
        releases + "remarp-stable/appcast.xml": "remarp-v",
        releases + "remarp-personal/appcast.xml": "remarp-personal-v",
    ]

    /// The only download address an update to `version` may use; nil for an unknown feed.
    static func expectedArchive(feed: String?, version: String) -> String? {
        guard let feed, let prefix = tagPrefixes[feed] else { return nil }
        return releases + prefix + version + "/" + archive
    }
}
