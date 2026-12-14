import AppKit

// Top-level code runs on the main thread; Swift 6 compilers want the isolation explicit.
MainActor.assumeIsolated {
    #if UPDATE_TEST
    // Sparkle relaunches via Launch Services, which drops the launching shell's environment.
    let testID = Bundle.main.bundleIdentifier ?? ""
    precondition(testID.range(of: #"^studio\.reactive\.presenter\.test\.[a-f0-9]{32}$"#,
                              options: .regularExpression) != nil)
    // Keep the first manual launch available for menu checks before Sparkle schedules a poll.
    if Bundle.main.object(forInfoDictionaryKey: "UpdateTestMarker") == nil,
       UserDefaults.standard.object(forKey: "SULastCheckTime") == nil {
        UserDefaults.standard.set(Date(), forKey: "SULastCheckTime")
    }
    let library = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("TestLibrary")
    precondition(setenv("REMARP_LIBRARY", library.path, 1) == 0)
    let configured = URL(fileURLWithPath: String(cString: getenv("REMARP_LIBRARY")))
    precondition(configured.path == library.path)
    try! FileManager.default.createDirectory(at: configured, withIntermediateDirectories: true)
    let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as! String
    try! Data().write(to: configured.appendingPathComponent("launch-" + build))
    #endif
    let application = NSApplication.shared
    let delegate = AppDelegate()
    application.delegate = delegate
    application.setActivationPolicy(.regular)
    application.run()
}
