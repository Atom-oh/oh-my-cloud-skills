@main struct UpdateChannelCheck {
    static func main() {
        let root = "https://github.com/Atom-oh/oh-my-cloud-skills/releases/download/"
        precondition(UpdateChannel.expectedArchive(feed: root + "remarp-stable/appcast.xml", version: "0.3.1")
            == root + "remarp-v0.3.1/remarp-macos-arm64.zip")
        precondition(UpdateChannel.expectedArchive(feed: root + "remarp-personal/appcast.xml", version: "0.3.2")
            == root + "remarp-personal-v0.3.2/remarp-macos-arm64.zip")
        for feed in [nil, "", root + "remarp-stable/appcast.xml?x", "http://127.0.0.1:1/appcast.xml",
                     root + "remarp-personal/../remarp-stable/appcast.xml"] {
            precondition(UpdateChannel.expectedArchive(feed: feed, version: "0.3.1") == nil)
        }
        print("Update channels passed")
    }
}
