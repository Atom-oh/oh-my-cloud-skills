import Foundation

// The bundle keeps the file name remarp.app; macOS must still show it as Slidory (build.sh).
guard CommandLine.arguments.count == 2 else {
    print("usage: name-check <remarp.app>")
    exit(2)
}
let shown = FileManager.default.displayName(atPath: CommandLine.arguments[1])
guard shown.hasPrefix("Slidory") else {
    print("bundle check: macOS shows \(shown), not Slidory")
    exit(1)
}
print("bundle check: macOS shows the app as Slidory")
