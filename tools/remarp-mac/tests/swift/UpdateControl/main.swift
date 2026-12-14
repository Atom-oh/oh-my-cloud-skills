// Synthetic same-name control. Register as a real, normally terminable macOS application.
import AppKit

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    DispatchQueue.main.async {
        let running = NSRunningApplication.current
        precondition(running.bundleIdentifier == Bundle.main.bundleIdentifier)
        precondition(running.bundleURL?.lastPathComponent == "Remarp Update Test.app")
        print("\(running.processIdentifier) \(running.bundleIdentifier!)")
        fflush(stdout)
    }
    app.run()
}
