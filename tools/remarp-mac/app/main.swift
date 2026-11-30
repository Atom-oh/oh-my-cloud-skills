import AppKit

let application = NSApplication.shared
application.setActivationPolicy(.regular)
let studio = Studio()
application.delegate = studio
application.run()
