import AppKit
import WebKit

@MainActor final class Studio: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let window = makeWindow("remarp", 1160, 760)
    let status = label("발표 HTML, Remarp 원본 또는 공유 URL을 여세요.")
    let slide = NSPopUpButton(), provider = NSPopUpButton(), noteSize = NSPopUpButton()
    let mode = NSPopUpButton()
    let ribbonTabs = NSSegmentedControl()
    let ribbonContent = NSStackView()
    var ribbonGroups: [NSView] = []
    var editorPane: NSView?
    var pendingOpen: String?
    var ready = false
    let scope = NSPopUpButton(), size = NSTextField(), body = NSTextView(), notes = NSTextView()
    let preview = DeckView(), host = LocalHost()
    var doc: Object = [:], selected = 0, busy = false
    var session: Presentation?
    var keys: [String: String] = [:]
    var controls: [NSControl] = []
    var slides: [Object] { doc["slides"] as? [Object] ?? [] }
    var editable: Bool { doc["editable"] as? Bool == true }
    var sizes: [String: Int] { doc["sizes"] as? [String: Int] ?? [:] }
    var sizeKey: String { scope.indexOfSelectedItem == 1 ? "all" : String(selected) }
    var edited: Bool {
        guard editable, slides.indices.contains(selected) else { return false }
        let item = slides[selected]
        return body.string != item["body"] as? String || notes.string != item["notes"] as? String ||
            size.stringValue != (sizes[sizeKey].map(String.init) ?? "")
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        UserDefaults.standard.register(defaults: ["noteSize": 20])
        installMenuBar()
        provider.addItems(withTitles: ["Claude", "Codex", "Kiro"])
        mode.addItems(withTitles: ["자동 발표자 모드", "전체 화면만"])
        scope.addItems(withTitles: ["이 슬라이드", "전체 덱"])
        scope.target = self; scope.action = #selector(changeScope)
        size.placeholderString = "기본값"
        size.widthAnchor.constraint(equalToConstant: 65).isActive = true
        noteSize.addItems(withTitles: ["14","16","18","20","24","28","32","40"])
        noteSize.selectItem(withTitle: String(UserDefaults.standard.integer(forKey: "noteSize")))
        noteSize.target = self; noteSize.action = #selector(changeNoteSize)
        slide.target = self; slide.action = #selector(changeSlide)
        slide.widthAnchor.constraint(lessThanOrEqualToConstant: 340).isActive = true
        let actions = makeRibbon()
        let bodyBox = editorBox(body, height: 140), notesBox = editorBox(notes, height: 70)
        body.allowsUndo = true
        notes.allowsUndo = true
        let editor = stack([slide, label("슬라이드 원본"), bodyBox, label("발표자 노트"), notesBox], vertical: true)
        editorPane = editor
        for box in [bodyBox, notesBox] { box.widthAnchor.constraint(equalTo: editor.widthAnchor).isActive = true }
        let split = NSSplitView()
        split.isVertical = true; split.dividerStyle = .thin
        split.addArrangedSubview(editor); split.addArrangedSubview(preview)
        editor.widthAnchor.constraint(greaterThanOrEqualToConstant: 410).isActive = true
        preview.widthAnchor.constraint(greaterThanOrEqualToConstant: 300).isActive = true
        let page = stack([actions, split, status], vertical: true)
        actions.widthAnchor.constraint(equalTo: page.widthAnchor).isActive = true
        split.widthAnchor.constraint(equalTo: page.widthAnchor).isActive = true
        controls += [mode, scope, size, noteSize, provider, slide]
        window.minSize = NSSize(width: 890, height: 620)
        window.delegate = self
        install(page, in: window)
        window.makeKeyAndOrderFront(nil)
        split.setPosition(450, ofDividerAt: 0)
        NSApp.activate(ignoringOtherApps: true)
        changeNoteSize()
        ready = true
        summary()
        if let path = pendingOpen {
            pendingOpen = nil
            openPath(path)
        } else if let id = UserDefaults.standard.string(forKey: "last") {
            rpc(["op":"open","id":id]) { self.display($0) }
        }
    }
    func button(_ title: String, _ action: Selector) -> NSButton {
        let b = NSButton(title: title, target: self, action: action)
        controls.append(b); return b
    }
    func rpc(_ req: Object, _ completed: @escaping (Any) -> Void) {
        guard !busy else { return }
        busy = true; controls.forEach { $0.isEnabled = false }
        body.isEditable = false; notes.isEditable = false
        status.stringValue = "처리 중…"
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try helper(req) }
            DispatchQueue.main.async {
                self.busy = false; self.refreshCommands()
                self.body.isEditable = self.editable; self.notes.isEditable = self.editable
                self.summary()
                switch result {
                case .success(let reply): completed(reply)
                case .failure(let error): _ = alert("작업을 완료하지 못했습니다", error.localizedDescription)
                }
                if !self.busy, let path = self.pendingOpen {
                    self.pendingOpen = nil
                    self.openPath(path)
                }
            }
        }
    }
    func summary() {
        refreshCommands()
        if doc["localHTML"] as? Bool == true {
            status.stringValue = "HTML 발표용 작업본"
            return
        }
        let version = doc["version"] as? Int ?? 0
        let state = doc["dirty"] as? Bool == true ? "게시 전 변경 있음" : "공유본과 동일"
        status.stringValue = doc.isEmpty ? "발표 HTML, Remarp 원본 또는 공유 URL을 여세요." :
            "\(doc["title"] as? String ?? "")   ·   \(editable ? "편집 가능" : "청중용")   ·   v\(version)   ·   \(state)"
    }
    func display(_ value: Any, index: Int = 0) {
        guard let d = value as? Object, let file = d["entry"] as? String else { return }
        doc = d
        window.title = (d["title"] as? String ?? "발표") + " — remarp"
        editorPane?.isHidden = !editable
        UserDefaults.standard.set(d["id"], forKey: "last")
        slide.removeAllItems()
        for (i, s) in slides.enumerated() { slide.addItem(withTitle: "\(i+1)  \(s["title"] as? String ?? "")") }
        selected = min(index, max(0, slides.count - 1))
        preview.onReady = { [weak self] in self?.goPreview() }
        do { preview.open(try host.address(for: URL(fileURLWithPath:file))) }
        catch { _ = alert("미리보기를 열 수 없습니다.", error.localizedDescription) }
        fill(); summary()
    }
    func goPreview() {
        preview.evaluateJavaScript("deck.hideSidebar()")
        if slides.indices.contains(selected) { preview.evaluateJavaScript("deck.showSlide(\(selected),false)") }
    }
    func fill() {
        body.isEditable = editable; notes.isEditable = editable
        body.string = slides.indices.contains(selected) ? slides[selected]["body"] as? String ?? "" : ""
        notes.string = slides.indices.contains(selected) ? slides[selected]["notes"] as? String ?? "" : ""
        if slides.indices.contains(selected) { slide.selectItem(at: selected) }
        showSize()
    }
    var displayedSize = ""
    @objc func changeScope() {
        if size.stringValue == displayedSize { showSize() }
        else { displayedSize = sizes[sizeKey].map(String.init) ?? "" }
    }
    @objc func showSize() { displayedSize = sizes[sizeKey].map(String.init) ?? ""; size.stringValue = displayedSize }
    @objc func changeNoteSize() {
        let value = Int(noteSize.titleOfSelectedItem ?? "20") ?? 20
        UserDefaults.standard.set(value, forKey: "noteSize")
        notes.font = .systemFont(ofSize: CGFloat(value))
    }
    func afterSave(_ action: @escaping () -> Void) {
        guard edited else { action(); return }
        if !size.stringValue.isEmpty, !(10...96).contains(Int(size.stringValue) ?? 0) {
            _ = alert("글자 크기는 10~96px 사이의 정수입니다."); return
        }
        let index = selected
        var req = base("save")
        req.merge(["index":index, "body":body.string, "notes":notes.string, "size":size.stringValue,
                   "all":scope.indexOfSelectedItem == 1]) { _, new in new }
        rpc(req) { self.display($0, index: index); action() }
    }
    func base(_ op: String) -> Object {
        ["op":op,"id":doc["id"] ?? "", "generation":doc["generation"] ?? ""]
    }
    @objc func revertBuffer() {
        if edited && alert("저장 전 편집을 되돌릴까요?", ok:"되돌리기",cancel:true) { fill() }
    }
    @objc func saveButton() { afterSave {} }
    @objc func changeSlide() {
        let target = slide.indexOfSelectedItem
        slide.selectItem(at: selected)
        afterSave { self.selected = target; self.fill(); self.goPreview(); self.refreshCommands() }
    }
    @objc func importFile() {
        afterSave {
            let panel = NSOpenPanel()
            panel.canChooseFiles = true; panel.canChooseDirectories = true
            panel.message = "발표 HTML, Remarp Markdown 또는 프로젝트 폴더를 선택하세요."
            if panel.runModal() == .OK, let path = panel.url?.path {
                self.rpc(["op":"import","path":path]) { self.display($0) }
            }
        }
    }
    func openPath(_ path: String) {
        afterSave { self.rpc(["op":"import","path":path]) { self.display($0) } }
    }
    func application(_ sender: NSApplication, openFile filename: String) -> Bool {
        guard ["html", "htm"].contains(URL(fileURLWithPath: filename).pathExtension.lowercased()) else { return false }
        guard session == nil, pendingOpen == nil else { return false }
        if !ready || busy { pendingOpen = filename; return true }
        openPath(filename)
        return true
    }
    @objc func openSource() {
        if let path = doc["sourcePath"] as? String, !path.isEmpty { openPath(path) }
    }
    @objc func openURL() {
        afterSave {
            guard let input = fields("공유 URL 열기", [("발표 주소","",false),("편집 키 (선택)","",true)], ok:"열기") else { return }
            let a = NSAlert()
            a.messageText = "어떤 작업본을 열까요?"
            a.addButton(withTitle:"로컬 우선"); a.addButton(withTitle:"최신 공유본 새로 받기"); a.addButton(withTitle:"취소")
            let choice = a.runModal()
            if choice == .alertThirdButtonReturn { return }
            self.rpc(["op":"download","url":input[0],"key":input[1],"fresh":choice == .alertSecondButtonReturn]) {
                self.display($0)
                if !input[1].isEmpty, let url = self.doc["url"] as? String { self.keys[url] = input[1] }
            }
        }
    }
    @objc func recent() {
        afterSave {
            self.rpc(["op":"recent"]) { value in
                guard let items = value as? [Object], !items.isEmpty else { _ = alert("최근 작업본이 없습니다."); return }
                let a = NSAlert(), list = NSPopUpButton()
                a.messageText = "최근 작업본"
                for item in items {
                    let id = item["id"] as? String ?? ""
                    list.addItem(withTitle: "\(item["title"] as? String ?? "")  ·  \(id.prefix(7))")
                }
                a.accessoryView = list; a.addButton(withTitle:"열기"); a.addButton(withTitle:"취소")
                if a.runModal() == .alertFirstButtonReturn {
                    self.rpc(["op":"open","id":items[list.indexOfSelectedItem]["id"] ?? ""]) { self.display($0) }
                }
            }
        }
    }
    @objc func publish() {
        guard editable else { _ = alert("편집 가능한 덱을 먼저 여세요."); return }
        afterSave {
            let url = self.doc["url"] as? String ?? ""
            var rows = [("발표 URL", url.isEmpty ? "http://127.0.0.1:8787/d/my-talk/" : url, false),
                        ("이 덱의 편집 키",self.keys[url] ?? "",true)]
            if url.isEmpty { rows.append(("서비스 생성 키","",true)) }
            guard let input = fields("공유본 업데이트", rows, ok:"게시"),
                  !input[1].isEmpty else { return }
            var req = self.base("publish")
            req["url"] = input[0]; req["key"] = input[1]; req["create"] = input.count == 3 ? input[2] : ""
            self.rpc(req) {
                self.display($0, index:self.selected)
                let link = self.doc["url"] as? String ?? input[0]
                self.keys[link] = input[1]
                if alert("게시했습니다", link, ok:"링크 복사", cancel:true) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(link, forType:.string)
                }
            }
        }
    }
    @objc func present() { beginShow(at: 0) }
    @objc func presentCurrent() {
        if editable { beginShow(at: selected); return }
        let generation = doc["generation"] as? String
        preview.evaluateJavaScript("deck.currentSlide") { [weak self] result, _ in
            guard let self = self, let index = result as? Int, !self.busy, self.session == nil,
                  generation == self.doc["generation"] as? String else { return }
            self.beginShow(at: index)
        }
    }
    func beginShow(at index: Int) {
        guard let _ = doc["entry"] as? String else { return }
        afterSave {
            guard let file = self.doc["entry"] as? String else { return }
            let local = URL(fileURLWithPath:file)
            let address: URL
            do { address = try self.host.address(for:local) }
            catch { _ = alert("발표를 시작할 수 없습니다.", error.localizedDescription); return }
            self.window.orderOut(nil)
            self.session = Presentation(file: local, address: address, slides:self.slides) { [weak self] in
                guard let self = self else { return }
                self.session = nil; self.window.makeKeyAndOrderFront(nil)
                if self.editable, self.doc["dirty"] as? Bool == true,
                   alert("공유 페이지에 변경을 반영할까요?", "로컬 작업본은 저장되어 있습니다.", ok:"게시 설정", cancel:true) {
                    self.publish()
                }
            }
            self.session?.presenterEnabled = self.mode.indexOfSelectedItem == 0
            self.session?.start(at: index)
        }
    }
    @objc func agentSettings() {
        let name = provider.titleOfSelectedItem ?? "Claude"
        let defaults = UserDefaults.standard
        guard let input = fields("\(name) 설정", [("CLI 절대 경로", defaults.string(forKey:name+"Path") ?? "",false),
                                                  ("모델 (선택)", defaults.string(forKey:name+"Model") ?? "",false)], ok:"저장") else { return }
        defaults.set(input[0],forKey:name+"Path"); defaults.set(input[1],forKey:name+"Model")
    }
    @objc func suggest() {
        guard editable else { return }
        let name = provider.titleOfSelectedItem ?? "Claude"
        let defaults = UserDefaults.standard
        guard let path = defaults.string(forKey:name+"Path"), !path.isEmpty else { agentSettings(); return }
        let a = NSAlert()
        a.messageText = "\(name) 수정 제안"
        a.addButton(withTitle:"본문"); a.addButton(withTitle:"노트"); a.addButton(withTitle:"취소")
        let choice = a.runModal()
        guard choice != .alertThirdButtonReturn else { return }
        let target = choice == .alertFirstButtonReturn ? body : notes
        guard let input = fields("수정 요청", [("선택한 내용과 함께 에이전트에 전달할 지시","",false)], ok:"제안 받기") else { return }
        rpc(["op":"agent","provider":name,"executable":path,"model":defaults.string(forKey:name+"Model") ?? "",
             "instruction":input[0],"body":target.string,"target":choice == .alertFirstButtonReturn ? "body":"notes"]) { value in
            guard let suggestion = value as? String else { return }
            let review = NSAlert(), text = NSTextView()
            review.messageText = "수정 제안 검토"
            let box = editorBox(text,height:220)
            box.frame.size = NSSize(width:520,height:300)
            text.string = suggestion
            review.accessoryView = box
            review.addButton(withTitle:"작업본에 적용"); review.addButton(withTitle:"취소")
            if review.runModal() == .alertFirstButtonReturn { target.string = text.string; self.saveButton() }
        }
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool { NSApp.terminate(nil); return false }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if busy { return .terminateCancel }
        if edited {
            afterSave { NSApp.terminate(nil) }
            return .terminateCancel
        }
        return .terminateNow
    }
}
