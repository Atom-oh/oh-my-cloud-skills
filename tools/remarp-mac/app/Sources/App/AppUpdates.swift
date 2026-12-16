#if canImport(Sparkle)
import AppKit
import Sparkle

@MainActor final class AppUpdates: NSObject, SPUUpdaterDelegate, NSMenuItemValidation {
    private let canRestart: () -> Bool
    private lazy var controller = SPUStandardUpdaterController(
        startingUpdater: true, updaterDelegate: self, userDriverDelegate: nil
    )

    init(canRestart: @escaping () -> Bool) {
        self.canRestart = canRestart
        super.init()
        guard let menu = NSApp.mainMenu?.items.first?.submenu else { return }
        menu.insertItem(withTitle: "업데이트 확인…", action: #selector(check), keyEquivalent: "", at: 1).target = self
        menu.insertItem(withTitle: "업데이트 자동 설치", action: #selector(toggle), keyEquivalent: "", at: 2).target = self
        _ = controller
        #if UPDATE_TEST
        if let marker = Bundle.main.object(forInfoDictionaryKey: "UpdateTestMarker") as? String {
            // The build the test feed offers; the installer phase starts one build later.
            let target = Bundle.main.object(forInfoDictionaryKey: "UpdateTestFinalBuild") as? String ?? "2"
            if Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String == target {
                precondition(controller.updater.automaticallyDownloadsUpdates,
                             "Sparkle restart lost the session's automatic installation setting")
                FileManager.default.createFile(atPath: marker, contents: Data("restarted".utf8))
                DispatchQueue.main.async { NSApp.terminate(nil) }
            } else {
                let option = menu.items[2]
                controller.updater.automaticallyDownloadsUpdates = false
                for enabled in [true, false, true] {
                    menu.performActionForItem(at: 2)
                    precondition(validateMenuItem(option))
                    precondition(option.state == (enabled ? .on : .off))
                }
                controller.updater.checkForUpdatesInBackground()
            }
        }
        #endif
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(toggle) {
            item.state = controller.updater.automaticallyDownloadsUpdates ? .on : .off
            return true
        }
        return canRestart() && controller.updater.canCheckForUpdates
    }

    @objc private func check() { controller.checkForUpdates(nil) }
    @objc private func toggle() { controller.updater.automaticallyDownloadsUpdates.toggle() }

    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        guard canRestart() else { throw CocoaError(.userCancelled) }
    }

    func updater(_ updater: SPUUpdater, shouldProceedWithUpdate item: SUAppcastItem,
                 updateCheck: SPUUpdateCheck) throws {
        let version = item.displayVersionString
        let installed = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let feed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String
        #if UPDATE_TEST
        let loopback = feed?.hasPrefix("http://127.0.0.1:") == true
        let expected: String? = loopback
            ? String(feed!.dropLast("appcast.xml".count)) + UpdateChannel.archive
            : UpdateChannel.expectedArchive(feed: feed, version: version)
        #else
        let expected = UpdateChannel.expectedArchive(feed: feed, version: version)
        #endif
        guard canRestart(), let installed, let expected,
              version.range(of: #"^[0-9]+\.[0-9]+\.[0-9]+$"#, options: .regularExpression) != nil,
              version.compare(installed, options: .numeric) == .orderedDescending,
              item.fileURL?.absoluteString == expected else { throw CocoaError(.userCancelled) }
    }

    func updaterShouldRelaunchApplication(_ updater: SPUUpdater) -> Bool { canRestart() }

    #if UPDATE_TEST
    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                 immediateInstallationBlock install: @escaping () -> Void) -> Bool {
        guard Bundle.main.object(forInfoDictionaryKey: "UpdateTestMarker") != nil else { return false }
        DispatchQueue.main.async { install() }
        return true
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        guard let path = Bundle.main.object(forInfoDictionaryKey: "UpdateTestMarker") as? String else { return }
        FileManager.default.createFile(atPath: path, contents: Data("aborted: \(error)".utf8))
        DispatchQueue.main.async { NSApp.terminate(nil) }
    }
    #endif
}
#endif
