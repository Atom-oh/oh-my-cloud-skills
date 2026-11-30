import AppKit

@main
struct RemarpApp {
    @MainActor static func main() {
        let application = NSApplication.shared
        application.setActivationPolicy(.regular)
        let studio = Studio()
        application.delegate = studio
        withExtendedLifetime(studio) { application.run() }
    }
}
