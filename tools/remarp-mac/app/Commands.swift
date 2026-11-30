import AppKit

@MainActor
extension Studio: NSMenuItemValidation {
    // Route menus and ribbon buttons to the same actions and document state.
    func commandEnabled(_ action: Selector?) -> Bool {
        guard let action = action, !busy else { return false }
        switch action {
        case #selector(endShow), #selector(pauseShow): return session != nil
        case #selector(swapScreens): return session?.presenter.isVisible == true
        default: break
        }
        guard session == nil else { return false }
        switch action {
        case #selector(present), #selector(presentCurrent): return !doc.isEmpty
        case #selector(saveButton), #selector(revertBuffer), #selector(publish), #selector(suggest),
             #selector(insertSlide), #selector(focusBody), #selector(focusNotes), #selector(focusSize): return editable
        case #selector(openSource): return !(doc["sourcePath"] as? String ?? "").isEmpty
        case #selector(previousSlide): return !doc.isEmpty && (!editable || selected > 0)
        case #selector(nextSlide): return !doc.isEmpty && (!editable || selected + 1 < slides.count)
        default: return true
        }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(pauseShow) {
            item.title = session?.clock.paused == true ? "타이머 계속" : "타이머 일시정지"
        }
        return commandEnabled(item.action)
    }

    func refreshCommands() {
        for control in controls {
            if control === size || control === scope || control === slide {
                control.isEnabled = editable && !busy
            } else if control is NSPopUpButton {
                control.isEnabled = !busy
            } else if control is NSButton {
                control.isEnabled = commandEnabled(control.action)
            } else {
                control.isEnabled = !busy
            }
        }
    }

    func installMenuBar() {
        let bar = NSMenu()
        func menu(_ title: String) -> NSMenu {
            let child = NSMenu(title: title)
            let item = NSMenuItem()
            item.title = title; item.submenu = child
            bar.addItem(item)
            return child
        }
        func add(_ parent: NSMenu, _ title: String, _ action: Selector, _ key: String = "",
                 _ modifiers: NSEvent.ModifierFlags = [.command], responder: Bool = false) {
            let item = parent.addItem(withTitle: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            if !responder { item.target = self }
        }
        let app = menu("remarp")
        add(app, "remarp에 관하여", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), responder: true)
        app.addItem(.separator())
        add(app, "remarp 가리기", #selector(NSApplication.hide(_:)), "h", responder: true)
        add(app, "remarp 종료", #selector(NSApplication.terminate(_:)), "q", responder: true)

        let file = menu("파일")
        add(file, "새 프레젠테이션…", #selector(newDeck), "n")
        add(file, "발표 파일 열기…", #selector(importFile), "o")
        add(file, "공유 URL 열기…", #selector(openURL), "o", [.command, .shift])
        add(file, "최근 작업본…", #selector(recent))
        add(file, "연결된 Remarp 원본 편집", #selector(openSource))
        file.addItem(.separator())
        add(file, "로컬 저장", #selector(saveButton), "s")
        add(file, "저장 전 변경 되돌리기…", #selector(revertBuffer))
        add(file, "공유본 업데이트…", #selector(publish))

        let edit = menu("편집")
        for (name, selector, key, shift) in [
            ("실행 취소", "undo:", "z", false), ("다시 실행", "redo:", "z", true),
            ("오려두기", "cut:", "x", false), ("복사", "copy:", "c", false),
            ("붙여넣기", "paste:", "v", false), ("전체 선택", "selectAll:", "a", false)
        ] {
            add(edit, name, Selector(selector), key, shift ? [.command, .shift] : [.command], responder: true)
        }
        edit.addItem(.separator())
        add(edit, "새 슬라이드 삽입", #selector(insertSlide), "m", [.command, .shift])
        add(edit, "슬라이드 본문 편집", #selector(focusBody))
        add(edit, "발표자 노트 편집", #selector(focusNotes))

        let format = menu("서식")
        add(format, "본문 글자 크기…", #selector(focusSize))
        add(format, "노트 읽기 크기…", #selector(chooseNoteSize))

        let show = menu("슬라이드 쇼")
        add(show, "처음부터 발표", #selector(present), "\r")
        add(show, "현재 슬라이드부터 발표", #selector(presentCurrent), "\r", [.command, .shift])
        show.addItem(.separator())
        add(show, "이전 슬라이드", #selector(previousSlide), "[")
        add(show, "다음 슬라이드", #selector(nextSlide), "]")
        show.addItem(.separator())
        add(show, "화면 맞바꾸기", #selector(swapScreens))
        add(show, "타이머 일시정지", #selector(pauseShow))
        add(show, "발표 종료", #selector(endShow))

        let ai = menu("AI")
        add(ai, "에이전트 선택…", #selector(chooseProvider))
        add(ai, "선택한 에이전트 설정…", #selector(agentSettings))
        add(ai, "본문 또는 노트 수정 제안…", #selector(suggest))
        let windows = menu("윈도우")
        add(windows, "최소화", #selector(NSWindow.performMiniaturize(_:)), "m", responder: true)
        add(windows, "확대/축소", #selector(NSWindow.performZoom(_:)), responder: true)
        NSApp.windowsMenu = windows
        NSApp.mainMenu = bar
    }

    func makeRibbon() -> NSView {
        func iconButton(_ title: String, _ symbol: String, _ action: Selector) -> NSButton {
            let b = button(title, action)
            b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            b.imagePosition = .imageLeading
            b.bezelStyle = .rounded
            return b
        }
        func divider() -> NSBox {
            let box = NSBox()
            box.boxType = .separator
            box.widthAnchor.constraint(equalToConstant: 1).isActive = true
            box.heightAnchor.constraint(equalToConstant: 22).isActive = true
            return box
        }
        let home = stack([
            iconButton("새 문서", "doc.badge.plus", #selector(newDeck)),
            iconButton("열기…", "folder", #selector(importFile)),
            iconButton("URL 열기…", "link", #selector(openURL)),
            iconButton("최근 작업본", "clock", #selector(recent)), divider(),
            iconButton("새 슬라이드", "rectangle.badge.plus", #selector(insertSlide)),
            iconButton("원본 편집", "doc.text", #selector(openSource)),
            iconButton("저장", "square.and.arrow.down", #selector(saveButton)),
            iconButton("공유본 업데이트", "square.and.arrow.up", #selector(publish))
        ])
        let format = stack([label("본문 크기 (px)"), size, scope, divider(), label("노트 읽기 크기"), noteSize])
        let show = stack([
            mode, divider(), iconButton("현재 장부터 발표", "play.rectangle", #selector(presentCurrent)),
            iconButton("이전 장", "chevron.left", #selector(previousSlide)),
            iconButton("다음 장", "chevron.right", #selector(nextSlide))
        ])
        let agents = stack([label("에이전트"), provider,
                            iconButton("설정…", "gearshape", #selector(agentSettings)), divider(),
                            iconButton("수정 제안…", "text.bubble", #selector(suggest))])
        ribbonGroups = [home, format, show, agents]
        let names = ["홈", "서식", "슬라이드 쇼", "AI"]
        ribbonTabs.segmentCount = names.count
        ribbonTabs.trackingMode = .selectOne
        for (i, name) in names.enumerated() {
            ribbonTabs.setLabel(name, forSegment: i)
            ribbonTabs.setWidth(i == 2 ? 106 : 78, forSegment: i)
        }
        ribbonTabs.target = self; ribbonTabs.action = #selector(changeRibbon)
        ribbonTabs.selectedSegment = 0
        ribbonTabs.setAccessibilityLabel("작업 탭")
        let play = iconButton("발표 시작", "play.fill", #selector(present))
        play.toolTip = "처음부터 발표 (⌘↩)"
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let top = stack([ribbonTabs, spacer, play])
        ribbonContent.orientation = .horizontal
        ribbonContent.heightAnchor.constraint(greaterThanOrEqualToConstant: 34).isActive = true
        let line = NSBox()
        line.boxType = .separator
        let ribbon = stack([top, ribbonContent, line], vertical: true)
        top.widthAnchor.constraint(equalTo: ribbon.widthAnchor).isActive = true
        line.widthAnchor.constraint(equalTo: ribbon.widthAnchor).isActive = true
        selectTab(0)
        return ribbon
    }

    func selectTab(_ index: Int) {
        guard ribbonGroups.indices.contains(index) else { return }
        ribbonTabs.selectedSegment = index
        for view in ribbonContent.arrangedSubviews {
            ribbonContent.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        ribbonContent.addArrangedSubview(ribbonGroups[index])
    }
    @objc func newDeck() {
        afterSave {
            guard let input = fields("새 프레젠테이션", [("제목", "새 프레젠테이션", false)], ok: "만들기") else { return }
            self.rpc(["op":"new", "title":input[0]]) { self.display($0) }
        }
    }
    @objc func insertSlide() {
        afterSave {
            let index = self.selected
            var request = self.base("insert")
            request["index"] = index
            self.rpc(request) { self.display($0, index: index + 1); self.focusBody() }
        }
    }
    @objc func changeRibbon() { selectTab(ribbonTabs.selectedSegment) }
    @objc func focusSize() { selectTab(1); window.makeFirstResponder(size); size.selectText(nil) }
    @objc func chooseNoteSize() { selectTab(1); noteSize.performClick(nil) }
    @objc func chooseProvider() { selectTab(3); provider.performClick(nil) }
    @objc func focusBody() { window.makeFirstResponder(body) }
    @objc func focusNotes() { window.makeFirstResponder(notes) }
    @objc func pauseShow() { session?.toggle() }
    @objc func swapScreens() { session?.exchange() }
    @objc func endShow() { session?.stop() }
    @objc func previousSlide() { stepPreview(-1) }
    @objc func nextSlide() { stepPreview(1) }
    func stepPreview(_ direction: Int) {
        if editable {
            let index = selected + direction
            guard slides.indices.contains(index) else { return }
            afterSave { self.selected = index; self.fill(); self.goPreview(); self.refreshCommands() }
        } else {
            preview.evaluateJavaScript(direction > 0 ? "deck.next()" : "deck.prev()")
        }
    }
}
