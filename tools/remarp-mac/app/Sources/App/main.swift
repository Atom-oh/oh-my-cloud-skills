import AppKit

// Top-level code runs on the main thread; Swift 6 compilers want the isolation explicit.
MainActor.assumeIsolated {
    let application = NSApplication.shared
    let delegate = AppDelegate()
    application.delegate = delegate
    application.setActivationPolicy(.regular)
    application.run()
}
