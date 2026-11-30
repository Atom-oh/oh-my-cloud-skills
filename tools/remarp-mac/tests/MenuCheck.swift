import AppKit

@main struct MenuCheck {
    @MainActor static func main() {
        _ = NSApplication.shared
        let studio = Studio()
        studio.installMenuBar()
        let ribbon = studio.makeRibbon()
        precondition(ribbon.subviews.count > 0 && studio.ribbonTabs.segmentCount == 4)
        let file = NSApp.mainMenu!.item(withTitle: "파일")!.submenu!
        let open = file.item(withTitle: "발표 파일 열기…")!
        precondition(open.keyEquivalent == "o" && studio.validateMenuItem(open))
        let save = file.item(withTitle: "로컬 저장")!
        precondition(!studio.validateMenuItem(save))
        studio.doc = ["entry":"index.html", "localHTML":true, "sourcePath":"deck.md"]
        precondition(studio.commandEnabled(#selector(Studio.present)))
        precondition(studio.commandEnabled(#selector(Studio.openSource)) && !studio.validateMenuItem(save))
        studio.doc = ["editable":true]
        precondition(studio.validateMenuItem(save) && studio.commandEnabled(#selector(Studio.insertSlide)))
        studio.selectTab(2)
        precondition(studio.ribbonContent.arrangedSubviews.first === studio.ribbonGroups[2])
        studio.busy = true
        precondition(!studio.validateMenuItem(open) && !studio.validateMenuItem(save))
        print("Menu and ribbon checks passed")
    }
}
