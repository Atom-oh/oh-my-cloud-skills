import AppKit

extension NSToolbarItem.Identifier {
    static let home = Self("remarp.home")
    static let importDeck = Self("remarp.import")
    static let recent = Self("remarp.recent")
    static let myDecks = Self("remarp.myDecks")
    static let publishDeck = Self("remarp.publishDeck")
    static let openURL = Self("remarp.openURL")
    static let reload = Self("remarp.reload")
    static let editor = Self("remarp.editor")
    static let presenterMode = Self("remarp.presenterMode")
    static let translation = Self("remarp.translation")
    static let phone = Self("remarp.phone")
    static let present = Self("remarp.present")
}

/// The unified toolbar. Its items send `DeckActions` down the responder chain.
@MainActor final class MainToolbar: NSObject, NSToolbarDelegate {
    static let deckActions: Set<NSToolbarItem.Identifier> = [.phone, .present, .publishDeck, .myDecks, .reload, .editor, .home]
    let toolbar = NSToolbar(identifier: "remarp.main")
    let recentMenu = NSMenu(title: "최근 작업본")
    let presenterMode = NSPopUpButton()
    private(set) var editorItem: NSToolbarItem?
    /// Set before the toolbar is shown.
    var translation: TranslationControls?

    override init() {
        super.init()
        toolbar.delegate = self
        toolbar.displayMode = .iconAndLabel
        toolbar.allowsUserCustomization = false
        presenterMode.addItems(withTitles: ["자동 발표자 모드", "전체 화면만", "창 두 개로 발표"])
        presenterMode.selectItem(at: UserDefaults.standard.bool(forKey: "presenterOff") ? 1 : modeWithPresenter)
        presenterMode.toolTip = "자동: 모니터가 둘이면 발표자 화면을 함께 열고, 하나면 슬라이드를 전체 화면으로 시작합니다 (P로 발표자 화면 전환). 전체 화면만: 슬라이드만 엽니다. 창 두 개: 모니터가 하나일 때 슬라이드 창과 노트 창을 나란히 엽니다. 화면을 공유할 때는 ‘슬라이드’ 창만 고르세요."
        presenterMode.target = self
        presenterMode.action = #selector(modeChanged)
    }

    /// Whether Present opens the presenter window on the other display. With one display the slide
    /// starts full screen either way, and P opens the presenter view.
    var presenterEnabled: Bool { presenterMode.indexOfSelectedItem != 1 }
    /// Whether Present on one display opens the slide and the notes in two windows.
    var twoWindows: Bool { presenterMode.indexOfSelectedItem == 2 }
    /// The mode 발표자 화면 사용 turns on: the last one that was not 전체 화면만.
    private var modeWithPresenter: Int { UserDefaults.standard.bool(forKey: "presenterWindows") ? 2 : 0 }
    @objc func modeChanged() {
        UserDefaults.standard.set(!presenterEnabled, forKey: "presenterOff")
        if presenterEnabled { UserDefaults.standard.set(twoWindows, forKey: "presenterWindows") }
    }
    func togglePresenter() {
        presenterMode.selectItem(at: presenterEnabled ? 1 : modeWithPresenter)
        modeChanged()
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .home, .importDeck, .myDecks, .publishDeck, .openURL, .recent, .reload, .flexibleSpace, .editor, .presenterMode, .translation, .phone, .present]
    }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar) + [.space]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch id {
        case .home:
            return button(id, "홈", "house", #selector(DeckActions.goHome(_:)), "홈으로 돌아가기 (⇧⌘H). 편집한 내용은 먼저 저장합니다.")
        case .importDeck:
            return button(id, "가져오기", "plus", #selector(DeckActions.importDeck(_:)), "원본, 빌드한 HTML 또는 프로젝트 폴더 가져오기 (⌘O)")
        case .myDecks:
            return button(id, "내 발표자료", "rectangle.stack", #selector(DeckActions.myDecks(_:)), "홈의 내 서버 발표자료 목록에서 게시한 자료를 바로 가져와 엽니다")
        case .publishDeck:
            return button(id, "게시", "square.and.arrow.up", #selector(DeckActions.publishDraft(_:)), "현재 발표자료 게시")
        case .openURL:
            return button(id, "URL 열기", "link", #selector(DeckActions.openURL(_:)), "웹에 올린 덱의 주소로 발표 (⇧⌘O)")
        case .reload:
            return button(id, "새로고침", "arrow.clockwise", #selector(DeckActions.reloadDeck(_:)), "원본 파일을 다시 읽어 지금 슬라이드에서 다시 열기 (⌘R)")
        case .recent:
            let item = NSMenuToolbarItem(itemIdentifier: id)
            item.label = "최근 작업본"
            item.image = NSImage(systemSymbolName: "clock", accessibilityDescription: "최근 작업본")
            item.menu = recentMenu
            item.showsIndicator = true
            return item
        case .editor:
            let item = button(id, "편집", "sidebar.right", #selector(DeckActions.toggleEditor(_:)), "편집 패널 보이기/숨기기 (⌥⌘I)")
            editorItem = item
            return item
        case .presenterMode:
            let item = NSToolbarItem(itemIdentifier: id)
            item.label = "발표 방식"
            item.view = presenterMode
            return item
        case .translation:
            guard let translation else { return nil }
            let item = NSToolbarItem(itemIdentifier: id)
            item.paletteLabel = "실시간 번역" // no label: the checkbox carries the name
            item.view = translation.row()
            // In the overflow menu of a narrow window.
            let menu = NSMenuItem(title: "실시간 번역", action: #selector(AppDelegate.toggleTranslation(_:)), keyEquivalent: "")
            item.menuFormRepresentation = menu
            // It has to be in view wherever 발표 시작 is.
            item.visibilityPriority = .high
            return item
        case .phone:
            let item = button(id, "휴대폰 연결", "iphone", #selector(DeckActions.connectPhone(_:)),
                              "발표 전에 QR 코드로 연결합니다. 다른 네트워크에서는 Mac에서 플랫폼 로그인이 필요합니다.")
            item.visibilityPriority = .high
            return item
        case .present:
            let item = button(id, "발표 시작", "play.fill", #selector(DeckActions.present(_:)), "선택한 서버 자료 또는 현재 슬라이드부터 발표 (⌥⌘P). 처음부터는 ⇧⌥⌘P")
            item.visibilityPriority = .high
            return item
        default:
            return nil
        }
    }

    private func button(_ id: NSToolbarItem.Identifier, _ label: String, _ symbol: String, _ action: Selector,
                        _ tip: String) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: id)
        item.label = label
        item.paletteLabel = label
        item.toolTip = tip
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        item.isBordered = true
        item.action = action
        return item
    }
}
