import AppKit

/// Actions the menu sends down the responder chain. The main window controller implements them.
@MainActor @objc protocol DeckActions {
    func assistPresentation(_ sender: Any?)
    func rebuildDraft(_ sender: Any?)
    func myDecks(_ sender: Any?)
    func renameDeck(_ sender: Any?)
    func publishDraft(_ sender: Any?)
    func importDeck(_ sender: Any?)
    func goHome(_ sender: Any?)
    func openRecentDeck(_ sender: Any?)
    func connectPhone(_ sender: Any?)
    func present(_ sender: Any?)
    func presentPublication(_ sender: Any?)
    func presentFromStart(_ sender: Any?)
    func toggleSlideHidden(_ sender: Any?)
    func togglePresenterView(_ sender: Any?)
    func toggleEditor(_ sender: Any?)
    func largerNotes(_ sender: Any?)
    func smallerNotes(_ sender: Any?)
    func showAgentSettings(_ sender: Any?)
    func manageCustomers(_ sender: Any?)
    func signIn(_ sender: Any?)
    func signOut(_ sender: Any?)
    func accountInfo(_ sender: Any?)
    func saveSlide(_ sender: Any?)
    func openURL(_ sender: Any?)
    func reloadDeck(_ sender: Any?)
}

@MainActor enum MainMenu {
    /// The File ▸ Open Recent submenu, refilled by the main window controller.
    static let recent = NSMenu(title: "최근 작업본")

    static func build() -> NSMenu {
        let bar = NSMenu()
        bar.addItem(submenu(NSMenu(title: "Slidory"), [
            item("Slidory에 관하여", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
            .separator(),
            item("AI 설정…", #selector(DeckActions.showAgentSettings(_:)), ","),
            item("플랫폼에 로그인…", #selector(DeckActions.signIn(_:))),
            item("고객 설정…", #selector(DeckActions.manageCustomers(_:))),
            item("로그아웃", #selector(DeckActions.signOut(_:))),
            signedInItem(),
            .separator(),
            item("Slidory 가리기", #selector(NSApplication.hide(_:)), "h"),
            item("Slidory 종료", #selector(NSApplication.terminate(_:)), "q"),
        ]))
        let recentItem = NSMenuItem(title: "최근 작업본", action: nil, keyEquivalent: "")
        recentItem.submenu = recent
        bar.addItem(submenu(NSMenu(title: "파일"), [
            item("홈으로", #selector(DeckActions.goHome(_:)), "H"),
            .separator(),
            item("가져오기…", #selector(DeckActions.importDeck(_:)), "o"),
            item("URL 열기…", #selector(DeckActions.openURL(_:)), "O"),
            item("내 발표자료", #selector(DeckActions.myDecks(_:))),
            recentItem,
            item("이름 변경…", #selector(DeckActions.renameDeck(_:))),
            item("편집 가능한 사본 만들기…", #selector(DeckActions.rebuildDraft(_:))),
            item("초안 게시…", #selector(DeckActions.publishDraft(_:))),
            item("원본에서 새로고침", #selector(DeckActions.reloadDeck(_:)), "r"),
            .separator(),
            item("저장", #selector(DeckActions.saveSlide(_:)), "s"),
            item("닫기", #selector(NSWindow.performClose(_:)), "w"),
        ]))
        bar.addItem(submenu(NSMenu(title: "편집"), [
            item("실행 취소", Selector(("undo:")), "z"),
            item("실행 복귀", Selector(("redo:")), "Z"),
            .separator(),
            item("오려두기", #selector(NSText.cut(_:)), "x"),
            item("복사", #selector(NSText.copy(_:)), "c"),
            item("붙여넣기", #selector(NSText.paste(_:)), "v"),
            item("전체 선택", #selector(NSText.selectAll(_:)), "a"),
        ]))
        bar.addItem(submenu(NSMenu(title: "보기"), [
            item("사이드바 보기", #selector(NSSplitViewController.toggleSidebar(_:)), "s", [.command, .control]),
            item("편집 패널 보기", #selector(DeckActions.toggleEditor(_:)), "i", [.command, .option]),
            .separator(),
            item("노트 글자 크게", #selector(DeckActions.largerNotes(_:)), "="),
            item("노트 글자 작게", #selector(DeckActions.smallerNotes(_:)), "-"),
        ]))
        bar.addItem(submenu(NSMenu(title: "재생"), [
            item("Claude로 발표 보완…", #selector(DeckActions.assistPresentation(_:))),
            item("슬라이드 숨기기", #selector(DeckActions.toggleSlideHidden(_:))),
            .separator(),
            item("선택한 서버 자료를 앱에서 발표", #selector(DeckActions.presentPublication(_:)), "\r", [.command, .option]),
            item("현재 슬라이드부터 발표", #selector(DeckActions.present(_:)), "p", [.command, .option]),
            item("처음부터 발표", #selector(DeckActions.presentFromStart(_:)), "p", [.command, .option, .shift]),
            item("발표자 화면 사용", #selector(DeckActions.togglePresenterView(_:))),
            item("실시간 번역", #selector(AppDelegate.toggleTranslation(_:)), "t", [.command, .option]),
            .separator(),
            item("휴대폰 연결 (인터넷 중계)…", #selector(AppDelegate.showPhoneRelay(_:))),
            item("휴대폰 연결 (같은 네트워크)…", #selector(AppDelegate.showPhoneRemote(_:))),
        ]))
        let window = NSMenu(title: "윈도우")
        bar.addItem(submenu(window, [
            item("최소화", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("확대/축소", #selector(NSWindow.performZoom(_:))),
        ]))
        NSApp.windowsMenu = window
        let help = NSMenu(title: "도움말")
        bar.addItem(submenu(help, []))
        NSApp.helpMenu = help
        return bar
    }

    /// Informational and always disabled; the window controller shows it only while signed in.
    private static func signedInItem() -> NSMenuItem {
        let info = item("로그인됨", #selector(DeckActions.accountInfo(_:)))
        info.isHidden = true
        return info
    }

    private static func item(_ title: String, _ action: Selector, _ key: String = "",
                             _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        return item
    }

    private static func submenu(_ menu: NSMenu, _ items: [NSMenuItem]) -> NSMenuItem {
        items.forEach(menu.addItem)
        let holder = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
        holder.submenu = menu
        return holder
    }
}
