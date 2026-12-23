import AppKit
import WebKit
import CoreGraphics
import Darwin

class AudienceWindow: NSWindow {
    override var canBecomeKey: Bool { true }

    convenience init(on target: NSScreen?) {
        // The screen initializer takes local coordinates. setFrame uses global coordinates.
        self.init(contentRect: NSRect(origin: .zero, size: target?.frame.size ?? .zero),
                  styleMask: .borderless, backing: .buffered, defer: false, screen: target)
        if let target { setFrame(target.frame, display: false) }
    }

    static let windowStyle: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable]

    /// A normal window for the slide, beside the notes on one display. A video call can share it alone.
    convenience init(windowOn target: NSScreen) {
        self.init(contentRect: NSRect(x: 0, y: 0, width: 640, height: 360),
                  styleMask: Self.windowStyle, backing: .buffered, defer: false, screen: target)
    }

    /// Whether this is the normal window, not the one that covers a display.
    var windowed: Bool { styleMask.contains(.titled) }

    func replacement(on target: NSScreen) -> AudienceWindow { AudienceWindow(on: target) }

    func install(_ player: DeckView) {
        isReleasedWhenClosed = false
        backgroundColor = .black
        if windowed {
            title = "슬라이드"
            // As a tab of one window, the notes would be in the window the audience sees.
            tabbingMode = .disallowed
            collectionBehavior = [.managed, .fullScreenNone]
            contentAspectRatio = NSSize(width: 16, height: 9)
            contentMinSize = NSSize(width: 240, height: 135)
            contentView = player
            return
        }
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        contentView = player
    }

    /// AppKit can still report a visible window on an inactive desktop. Only query our window.
    var windowInfo: [String: Any]? {
        guard let id = CGWindowID(exactly: windowNumber), id != kCGNullWindowID else { return nil }
        let info = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]]
        return info?.first
    }

    var reportedOnScreen: Bool? {
        // An unavailable record is inconclusive. An off-screen record can omit the flag.
        guard let info = windowInfo else { return nil }
        return info[kCGWindowIsOnscreen as String] as? Bool ?? false
    }
}

@MainActor final class PresentationController: NSObject, NSWindowDelegate {
    private(set) var audience: AudienceWindow
    private var audienceDisplay: CGDirectDisplayID?
    private var swappedDisplay: CGDirectDisplayID?
    private var audienceCheck: Task<Void, Never>?
    let presenter = makeWindow("발표자", 860, 620)
    let player: DeckView, next: DeckView
    let current = PenPad(), box = NotesBox(), time = label("00:00:00", 26), position = label("")
    var notes: NotesView { box.notes }
    let cue = label("", 15), sizeLabel = label("")
    let previews = NSSplitView(), split = NSSplitView()
    let entry: URL, address: URL
    var slides: [Slide]
    var assistance: [Int: NoteOverrides.Assistance] = [:]
    /// A note edited here: the main window saves it (source or an edit on this Mac).
    var onEditNote: ((Int, String?) -> Void)?
    var clock = SessionClock()
    var timer: Timer?, monitor: Any?
    var presenterEnabled = true
    /// With one display, show the slide and the notes in two windows instead of a full-screen slide.
    var twoWindows = false
    /// The slide the session opens on.
    var startSlide = 0
    var lease: FileHandle?
    var swap = false, busy = false, capturing = false
    var slideIndex = -1, nextIndex = -2, nextLoaded = false
    var presses = 0 // ↓/→ presses on this slide, when the deck does not report its step
    private var typedNumber = "", typedAt = Date.distantPast
    var finish: (() -> Void)?
    var ended = false
    /// The phone remote, while it is on (재생 ▸ 휴대폰 연결). Off by default.
    private(set) var remote: PhoneRemote?
    /// Keeps the display awake from start() until stop().
    private(set) var awake: DisplayAwake?
    /// The audience screen is black (B, or the phone's 화면 가리기).
    private(set) var blackout = false
    let blank = NSView()
    /// Live translation, when the app offers it: its captions lie on the slide.
    let translation: LiveTranslation?
    let captionView = CaptionView()
    private var translationState = LiveTranslation.State.off
    /// How to leave or open the presenter view, for a moment at a full-screen start.
    let hint = StageHint()
    static var hintSeconds = 5.0
    private var hintEnd: Task<Void, Never>?
    static var displayReader = DisplayReader()
    private let remoteLabel = label("")
    private(set) var translationControls: TranslationControls?
    var deckTitle = ""
    private var phoneCard: String?
    private var total = 0, cueInfo: [String: Any]?
    var noteSize: Int { Settings.noteSize }
    let pause = NSButton()
    // Pen tools, in the deck's DeckPen mode names. Segment 0 turns the pen off.
    let penModes = [("끄기", ""), ("레이저", "laser"), ("펜", "pen"), ("형광펜", "highlighter"),
                    ("지우개", "eraser"), ("돋보기", "magnifier")]
    let penTool = NSSegmentedControl(), penColor = NSSegmentedControl()
    var penPalette = ["#e53935", "#fdd835", "#43a047", "#1e88e5", "#ffffff", "#000000"]
    // The app's own pen (InkLayer.swift), for a deck without the Remarp deck pen.
    var usesNativePen = false, framesBusy = false, nativeColor = 0
    var nativeInk: InkModel?, inkView: InkView?, inkTimer: Timer?, inkTick = 0
    var cueHeld: Date?
    init(entry: URL, address: URL, slides: [Slide], audience suppliedWindow: AudienceWindow? = nil,
         viewerStore: WKWebsiteDataStore? = nil, translation: LiveTranslation? = nil, finish: @escaping () -> Void) {
        player = DeckView(presenting: true, viewerStore: viewerStore)
        next = DeckView(presenting: true, viewerStore: viewerStore)
        let displays = Self.displays()
        let target = displays?.external ?? displays?.home
        self.translation = translation
        audience = suppliedWindow ?? AudienceWindow(on: target)
        audienceDisplay = target.map(Self.displayID)
        self.entry = entry; self.address = address; self.slides = slides; self.finish = finish
        super.init()
        audience.install(player)
        presenter.delegate = self
        presenter.minSize = WindowPair.notesSize
        presenter.tabbingMode = .disallowed
        // Current | next: a second divider sets how wide each preview is; both positions are remembered.
        previews.isVertical = true; previews.dividerStyle = .thick
        previews.addArrangedSubview(current); previews.addArrangedSubview(next)
        previews.autosaveName = "remarp.presenter.previews"
        for view in [current, next] as [NSView] {
            view.widthAnchor.constraint(greaterThanOrEqualToConstant: 120).isActive = true
        }
        current.onPen = { [weak self] action, x, y in self?.pen(action, x, y) }
        let slidesPane = NSView(), caption = label("현재 슬라이드  /  다음 슬라이드"), tools = penToolbar()
        for view in [caption, tools, previews] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            slidesPane.addSubview(view)
        }
        NSLayoutConstraint.activate([
            caption.leadingAnchor.constraint(equalTo: slidesPane.leadingAnchor),
            caption.centerYAnchor.constraint(equalTo: tools.centerYAnchor),
            tools.leadingAnchor.constraint(equalTo: caption.trailingAnchor, constant: 16),
            tools.trailingAnchor.constraint(lessThanOrEqualTo: slidesPane.trailingAnchor),
            tools.topAnchor.constraint(equalTo: slidesPane.topAnchor, constant: 4),
            previews.topAnchor.constraint(equalTo: tools.bottomAnchor, constant: 6),
            previews.leadingAnchor.constraint(equalTo: slidesPane.leadingAnchor),
            previews.trailingAnchor.constraint(equalTo: slidesPane.trailingAnchor),
            previews.bottomAnchor.constraint(equalTo: slidesPane.bottomAnchor, constant: -4),
            previews.heightAnchor.constraint(greaterThanOrEqualToConstant: 100),
        ])
        // Drag the divider to trade slide previews for note space; the position is remembered.
        split.isVertical = false; split.dividerStyle = .thick
        split.addArrangedSubview(slidesPane)
        split.addArrangedSubview(pane("발표자 노트", box, least: 60, accessory: box.controls))
        box.onSave = { [weak self] index, text in
            guard let self = self, self.slides.indices.contains(index) else { return }
            self.slides[index].notes = text
            if index == self.slideIndex { self.showNotes(index) }
            self.onEditNote?(index, text)
            self.remoteChanged()
        }
        split.autosaveName = "remarp.presenter.split"
        let prev = NSButton(title: "이전", target: self, action: #selector(previous))
        let forward = NSButton(title: "다음", target: self, action: #selector(advance))
        pause.title = "일시정지"; pause.target = self; pause.action = #selector(toggle)
        let switcher = NSButton(title: "화면 맞바꾸기", target: self, action: #selector(exchange))
        let chrome = NSButton(title: "덱 메뉴 숨김 (⌘F)", target: self, action: #selector(toggleStage))
        let close = NSButton(title: "발표 종료", target: self, action: #selector(stop))
        let phone = NSButton(title: "휴대폰 리모컨…", target: self, action: #selector(openRemote))
        phone.toolTip = "휴대폰 연결을 엽니다. 기본은 인터넷 중계이며 재생 메뉴에서 같은 네트워크를 선택할 수 있습니다."
        let black = NSButton(title: "화면 가리기 (B)", target: self, action: #selector(toggleBlackout))
        let smaller = NSButton(title: "A−", target: self, action: #selector(smallerNotes))
        let larger = NSButton(title: "A+", target: self, action: #selector(largerNotes))
        smaller.toolTip = "노트 글자 작게 (⌘−)"; larger.toolTip = "노트 글자 크게 (⌘+)"
        // Explicit constraints: the split view takes all height the rows leave, so its divider can move.
        let top = stack([time, position, pause, label("   노트 글자"), smaller, sizeLabel, larger])
        translationControls = translation.map { TranslationControls($0) }
        let translate: [NSView] = translationControls.map { [$0.check, $0.languages] } ?? []
        let fixed: [NSView] = [prev, forward, switcher, chrome, black, phone, close] + translate
        let buttons = stack(fixed + [remoteLabel])
        for row in [top, buttons] { row.setHuggingPriority(.required, for: .vertical) }
        // In a narrow window the labels shorten and the buttons that have a key give way.
        buttons.setClippingResistancePriority(.defaultLow, for: .horizontal)
        let optional: [NSView] = [chrome, black] + translate.reversed() // the first leaves first
        // Counted here: with the translation switch in the row, the stack view's own choice does not
        // bring a button back when the window widens again. Its visibility priorities also change
        // what is hidden, so the language menu would show while translation is off.
        let content = WidthView(), menu = translationControls?.languages
        content.widthChanged = { [weak buttons, weak translation] width in
            guard let buttons else { return }
            let unused = translation?.isOn == true ? nil : menu
            let leaving = yielding(fixed.filter { $0 !== unused }, spacing: buttons.spacing, in: width - 32,
                                   first: optional.filter { $0 !== unused })
            for view in optional {
                let hidden = view === unused || leaving.contains(view)
                if view.isHidden != hidden { view.isHidden = hidden }
            }
        }
        translationControls?.updated = { [weak content] in content?.changed() }
        for view in [caption, cue, remoteLabel] { view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
        split.setContentHuggingPriority(.init(1), for: .vertical)
        presenter.contentView = content
        for view in [top, split, buttons, cue] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
            view.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16).isActive = true
            view.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -16).isActive = true
        }
        NSLayoutConstraint.activate([
            split.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            top.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            split.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 10),
            buttons.topAnchor.constraint(equalTo: split.bottomAnchor, constant: 10),
            cue.topAnchor.constraint(equalTo: buttons.bottomAnchor, constant: 6),
            cue.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14),
        ])
        showNoteSize()
        blank.wantsLayer = true
        blank.layer?.backgroundColor = NSColor.black.cgColor
        blank.autoresizingMask = [.width, .height]
        remoteLabel.textColor = .labelColor
        remoteLabel.isHidden = true // a hidden view leaves the row's layout alone until the remote is on
    }
    func penToolbar() -> NSView {
        penTool.segmentCount = penModes.count
        for (i, mode) in penModes.enumerated() { penTool.setLabel(mode.0, forSegment: i) }
        penTool.selectedSegment = 0
        penTool.target = self; penTool.action = #selector(choosePenTool)
        penTool.toolTip = "현재 슬라이드 미리보기에 그리면 청중 화면에 그려집니다 (O 펜, I 형광펜, U 지우개, Y 돋보기, C 지우기, Esc 끄기)"
        penColor.segmentCount = penPalette.count
        penColor.trackingMode = .selectOne
        penColor.target = self; penColor.action = #selector(choosePenColor)
        paintSwatches()
        let clear = NSButton(title: "모두 지우기", target: self, action: #selector(clearInk))
        let name = label("펜"), row = stack([name, penTool, penColor, clear])
        row.setHuggingPriority(.required, for: .vertical)
        giveWay(in: row, [clear, name])
        return row
    }
    func paintSwatches() {
        for (i, hex) in penPalette.enumerated() where i < penColor.segmentCount {
            let color = NSColor(hex: hex) ?? .systemRed
            penColor.setImage(NSImage(size: NSSize(width: 14, height: 14), flipped: false) { rect in
                color.setFill(); NSColor.gray.setStroke()
                let dot = NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)); dot.fill(); dot.stroke(); return true
            }, forSegment: i)
            penColor.setWidth(26, forSegment: i)
        }
    }
    /// Call the deck's pen through app/presenter.js and mirror its state in the toolbar.
    func pen(_ action: String, _ a: Any = NSNull(), _ b: Any = NSNull()) {
        if usesNativePen { nativePen(action, a, b); return }
        player.callAsyncJavaScript("return window.__remarpPresenter ? __remarpPresenter.pen(action, a, b) : null",
                                   arguments: ["action": action, "a": a, "b": b], in: nil, in: .page) { [weak self] result in
            guard let self = self, !self.ended else { return }
            let reply = (try? result.get()) as? [String: Any]
            // The loaded deck has no deck pen (an HTML page made by another tool): the app draws the
            // ink itself from now on.
            if reply?["none"] as? Bool == true {
                if ["mode", "color", "clear", "off"].contains(action) { self.usesNativePen = true; self.nativePen(action, a, b) }
                return
            }
            // No answer: the deck is still loading. The next press asks again.
            guard let state = reply else {
                if action == "mode" { self.flashCue("덱이 아직 열리는 중이라 펜을 켜지 못했습니다. 잠시 후 다시 누르세요.") }
                self.showPen(active: false, mode: "", color: 0)
                return
            }
            if let palette = state["palette"] as? [String], !palette.isEmpty, palette != self.penPalette {
                self.penPalette = palette; self.penColor.segmentCount = palette.count; self.paintSwatches()
            }
            self.showPen(active: state["active"] as? Bool == true, mode: state["mode"] as? String ?? "",
                         color: state["color"] as? Int ?? 0)
        }
        if action == "up" { capture(after: 0.15) } // show the deck's ink without waiting for the timer
    }
    func showPen(active: Bool, mode: String, color: Int) {
        penTool.selectedSegment = active ? (penModes.firstIndex { $0.1 == mode } ?? 0) : 0
        penColor.selectedSegment = color
        current.penOn = active
        current.drawsInk = mode != "eraser" && mode != "magnifier"
        current.inkColor = penPalette.indices.contains(color) ? NSColor(hex: penPalette[color]) ?? .systemRed : .systemRed
        current.needsDisplay = true
    }
    @objc func choosePenTool() {
        let mode = penModes[max(penTool.selectedSegment, 0)].1
        if mode.isEmpty { pen("off") } else { pen("mode", mode) }
    }
    @objc func choosePenColor() { pen("color", penColor.selectedSegment) }
    @objc func clearInk() { pen("clear") }
    func capture(after delay: TimeInterval = 0) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            // The live preview needs no snapshot.
            guard let self = self, !self.ended, !self.capturing, self.current.liveView == nil else { return }
            self.capturing = true
            let config = WKSnapshotConfiguration()
            config.snapshotWidth = 880
            self.player.takeSnapshot(with: config) { [weak self] image, _ in
                self?.current.image = image; self?.capturing = false
            }
        }
    }
    /// A split pane: a caption above content that fills the rest of the pane.
    func pane(_ caption: String, _ body: NSView, least: CGFloat, accessory: NSView? = nil) -> NSView {
        let box = NSView(), title: NSView = accessory.map { stack([label(caption), $0]) } ?? label(caption)
        for view in [title, body] {
            view.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(view)
        }
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: box.topAnchor, constant: 6),
            title.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            body.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 6),
            body.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            body.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            body.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -4),
            body.heightAnchor.constraint(greaterThanOrEqualToConstant: least),
        ])
        return box
    }
    /// The generation's data.json to hold while presenting a working copy; none for a URL deck.
    static func leaseFile(for entry: URL) -> URL? {
        guard entry.isFileURL else { return nil }
        return entry.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("data.json")
    }

    func start() {
        clock = SessionClock()
        // No display sleep, screen saver or automatic lock while presenting, remote or not.
        awake = DisplayAwake()
        // The audience screen starts without deck chrome, as the HTML deck does in fullscreen.
        let stage = "\(DeckJS.api).hideSidebar(); window.__remarpPresenter && __remarpPresenter.stage(true)"
        let opening = startSlide > 0 ? "; \(DeckJS.api).showSlide(\(startSlide), false)" : ""
        let counts = slides.indices.map { index -> Int in
            guard let local = assistance[index], local.advance else { return 0 }
            return local.cards.count
        }
        player.onReady = { [weak self] in
            if counts.contains(where: { $0 > 1 }) {
                self?.player.callAsyncJavaScript("window.__remarpPresenter?.setCueCounts(counts)",
                    arguments: ["counts": counts], in: nil, in: .page, completionHandler: nil)
            }
            self?.player.evaluateJavaScript(stage + opening)
            self?.player.evaluateJavaScript("document.title") { value, _ in
                guard let self = self, self.deckTitle.isEmpty, let title = value as? String else { return }
                self.deckTitle = title; self.remoteChanged()
            }
        }
        next.onReady = { [weak self] in
            self?.next.evaluateJavaScript(stage + "; window.__remarpPresenter && __remarpPresenter.preview()")
            self?.nextLoaded = true; self?.nextIndex = -2
        }
        next.open(address)
        // A shared lease on the generation keeps the core from removing it while we present.
        if let metadata = Self.leaseFile(for: entry) {
            lease = try? FileHandle(forReadingFrom: metadata)
            if let lease = lease { _ = flock(lease.fileDescriptor, LOCK_SH) }
        }
        player.open(address)
        NotificationCenter.default.addObserver(self, selector: #selector(arrange),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(visibilityChanged(_:)),
            name: NSApplication.didBecomeActiveNotification, object: NSApp)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(visibilityChanged(_:)),
            name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        // One display starts on the audience screen; P opens the presenter view. In two windows
        // both are there from the start.
        let displays = Self.displays()
        if displays?.external == nil && !twoWindows { swap = true }
        arrange()
        if audience.windowed {
            flashCue("공유할 때는 ‘슬라이드’ 창만 고르세요. 전체 화면에는 노트가 보입니다.", for: 10)
        }
        // Not on a mirrored display: the audience would read it, and P opens nothing there.
        if let home = displays?.home, displays?.external == nil, !twoWindows, Self.isPrivate(home) {
            showHint("Esc 종료  ·  P 발표자 화면")
        }
        if let translation {
            NotificationCenter.default.addObserver(self, selector: #selector(translationChanged),
                                                   name: LiveTranslation.changed, object: translation)
            translation.presentationStarted()
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self = self else { return event }
            return self.handlesKey(event) ? nil : event
        }
        let t = Timer(timeInterval: 0.4, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
    /// Presenter shortcuts. Keys typed into the note editor stay there.
    func handlesKey(_ event: NSEvent) -> Bool {
            // Keys typed into a text field (the note editor, in any window) stay there.
            // A selectable label (the remote panel's address) does not take the keys.
            if let window = NSApp.window(withWindowNumber: event.windowNumber),
               (window.firstResponder as? NSText)?.isEditable == true { return false }
            let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if event.windowNumber == presenter.windowNumber, typesNumber(event, plain: mods.isEmpty) { return true }
            switch (event.keyCode, mods) {
            case (3, []), (3, [.command]): self.toggleStage()                       // F, ⌘F
            case (24, [.command]), (24, [.command, .shift]): self.largerNotes()     // ⌘= ⌘+
            case (27, [.command]): self.smallerNotes()                              // ⌘−
            case (31, []): self.pen("mode", "pen")                                  // O
            case (34, []): self.pen("mode", "highlighter")                          // I
            case (32, []): self.pen("mode", "eraser")                               // U
            case (16, []): self.pen("mode", "magnifier")                            // Y
            case (8, []): self.pen("clear")                                         // C
            case (11, []): self.toggleBlackout()                                    // B
            case (17, [.command, .option]): self.toggleTranslation()                // ⌥⌘T
            case (53, _): if self.current.penOn { self.pen("off") } else { self.stop() }
            case (124, _), (49, _), (121, _): self.advance()
            case (123, _), (116, _): self.previous()
            case (35, _): self.togglePresenterView()                                  // P
            case (125, _): self.navigate("down")
            case (126, _): self.navigate("up")
            default: return false
            }
            return true
    }
    /// A slide number typed in the presenter window, then Enter. The audience window leaves its
    /// digits to the deck (its pen takes them).
    private func typesNumber(_ event: NSEvent, plain: Bool) -> Bool {
        if Date().timeIntervalSince(typedAt) > 3 { typedNumber = "" }
        if plain, let digit = event.characters, digit.count == 1, digit.first?.isASCII == true, digit.first?.isNumber == true {
            typedNumber = String((typedNumber + digit).suffix(4))
            typedAt = Date()
            flashCue("\(typedNumber)번 슬라이드로 이동하려면 Enter를 누르세요.")
            return true
        }
        guard let number = Int(typedNumber) else { return false }
        typedNumber = ""
        cueHeld = nil
        guard plain else { return false } // a shortcut drops the number
        switch event.keyCode {
        case 36, 76: // Return, keypad Enter
            if number >= 1 && number <= total { go(to: number - 1) }
            else { flashCue("슬라이드 번호는 1부터 \(total)까지입니다.") }
            return true
        case 53: // Esc drops the number, not the presentation
            tick()
            return true
        default: return false
        }
    }
    @objc private func visibilityChanged(_ notification: Notification) {
        scheduleAudienceCheck()
    }

    private static func displayID(_ screen: NSScreen) -> CGDirectDisplayID {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }

    /// A mirrored display is also the audience's, so it never shows the notes.
    private static func isPrivate(_ screen: NSScreen) -> Bool { !displayReader.isMirrored(displayID(screen)) }

    private static func displays() -> (home: NSScreen, external: NSScreen?)? {
        let screens = NSScreen.screens
        guard let roles = displayReader.roles(screens.map(displayID)) else { return nil }
        return (screens[roles.home], roles.external.map { screens[$0] })
    }

    /// A new native window gets a fresh WindowServer placement. Keep the live WebKit view,
    /// including the current slide, ink and blackout. Never move the presenter or notes here.
    private func replaceAudience(on target: NSScreen, windowed: Bool = false) {
        let old = audience
        let replacement = windowed ? AudienceWindow(windowOn: target) : old.replacement(on: target)
        old.delegate = nil
        old.orderOut(nil)
        old.contentView = nil
        audience = replacement
        if windowed { audience.delegate = self } // its close button ends the presentation
        audienceDisplay = Self.displayID(target)
        audience.install(player)
        applyBlackout()
    }

    private enum Recovery: String, CaseIterable { case refit, replace, exhausted }

    /// Coalesce notifications. After one front order and one replacement, only observe.
    /// The presenter may move, cover or minimize a normal slide window, so that one is left alone.
    func scheduleAudienceCheck() {
        audienceCheck?.cancel()
        guard !ended, !audience.windowed, player.window === audience, let display = audienceDisplay else { return }
        audienceCheck = Task { @MainActor [weak self] in
            for attempt in Recovery.allCases {
                do { try await Task.sleep(nanoseconds: 300_000_000) } catch { return }
                guard !Task.isCancelled, let self, !self.ended, !NSApp.isHidden,
                      self.player.window === self.audience, self.audienceDisplay == display,
                      let target = NSScreen.screens.first(where: { Self.displayID($0) == display }) else { return }
                let window = self.audience
                let reported = window.reportedOnScreen
                let onTarget = window.screen.map(Self.displayID) == display
                let missing = !window.isVisible || !window.isOnActiveSpace || reported == false || !onTarget
                // Only window state, never the deck, URL, title, notes or display names.
                let action = missing ? attempt.rawValue : "none"
                let status = "action=\(action) visible=\(window.isVisible) activeSpace=\(window.isOnActiveSpace) " +
                    "onscreen=\(reported.map(String.init) ?? "unknown") target=\(onTarget) " +
                    "frameMatches=\(window.frame == target.frame) occluded=\(!window.occlusionState.contains(.visible)) " +
                    "appActive=\(NSApp.isActive) split=\(self.presenter.isVisible) swapped=\(self.swap) " +
                    "displays=\(NSScreen.screens.count) mirrored=\(!Self.isPrivate(target)) targetIndex=\(NSScreen.screens.firstIndex(of: target) ?? -1)"
                NSLog("Remarp audience %@", status)
                guard missing else { return }
                switch attempt {
                case .refit:
                    window.setFrame(target.frame, display: true)
                case .replace:
                    self.replaceAudience(on: target)
                case .exhausted:
                    return
                }
                self.audience.orderFrontRegardless()
                if NSApp.isActive && NSApp.keyWindow == nil && !self.presenter.isVisible {
                    self.audience.makeKey()
                }
            }
        }
    }

    @objc func arrange() {
        guard !ended else { return }
        audienceCheck?.cancel()
        let canTakeKey = NSApp.isActive && (NSApp.keyWindow == nil || presenter.isKeyWindow || audience.isKeyWindow)
        guard let (home, external) = Self.displays() else {
            presenter.orderOut(nil)
            audienceDisplay = nil
            swappedDisplay = nil
            audience.orderOut(nil)
            return
        }
        // A single-screen P toggle or an exchange with a disconnected monitor must never
        // transfer the notes to a newly connected display.
        if let external, swappedDisplay != Self.displayID(external) { swap = false }
        if external == nil { swappedDisplay = nil }
        let target: NSScreen = (swap ? home : external) ?? home
        let isPrivate = Self.isPrivate(home)
        let plan = Self.plan(external: external != nil, presenter: presenterEnabled && isPrivate, swap: swap,
                             windows: twoWindows && isPrivate)
        if plan == .windows {
            arrangeWindows(on: home, canTakeKey: canTakeKey)
            return
        }
        saveWindows(on: home) // for the end of mirroring, an unplugged display or the next start
        presenter.orderOut(nil)
        if plan != .audience || !isPrivate { hint.removeFromSuperview() }
        if plan != .rehearsal {
            showAudienceSlide()
            if audience.windowed || audienceDisplay != Self.displayID(target) { replaceAudience(on: target) }
            audience.setFrame(target.frame, display: true)
            applyBlackout()
            audience.orderFrontRegardless()
        }
        switch plan {
        case .split:
            let control: NSScreen = (swap ? external : home) ?? home
            presenter.setFrame(control.visibleFrame.insetBy(dx: 16, dy: 16), display: true)
        case .rehearsal:
            audience.orderOut(nil)
            current.showLive(player)
            applyBlackout()
            presenter.setFrame(home.visibleFrame, display: true)
        case .audience:
            if canTakeKey { audience.makeKey() }
        case .windows:
            break // arranged above
        }
        if plan != .audience {
            applyDefaultDividers()
            if canTakeKey { presenter.makeKeyAndOrderFront(nil) }
            else { presenter.orderFront(nil) }
        }
        scheduleAudienceCheck()
    }
    /// Place the two windows when this layout begins. Later calls (P, a change of the Dock or the
    /// resolution) keep them where the presenter put them, unless one is off the display.
    private func arrangeWindows(on home: NSScreen, canTakeKey: Bool) {
        hint.removeFromSuperview()
        let area = home.visibleFrame
        let entering = !audience.windowed || audienceDisplay != Self.displayID(home)
        if entering {
            replaceAudience(on: home, windowed: true)
            place(WindowPair.frames(in: area))
            applyDefaultDividers()
            audience.orderFrontRegardless()
        } else if !area.intersects(audience.frame) || !area.intersects(presenter.frame) {
            place(WindowPair.standard(in: area))
        }
        guard presenterEnabled else {
            presenter.orderOut(nil)
            if canTakeKey && !audience.isMiniaturized { audience.makeKey() }
            return
        }
        guard !presenter.isMiniaturized, entering || !presenter.isVisible else { return }
        if canTakeKey { presenter.makeKeyAndOrderFront(nil) } else { presenter.orderFront(nil) }
    }
    private func place(_ frames: WindowPair.Frames) {
        audience.setFrame(frames.slide, display: true)
        presenter.setFrame(frames.notes, display: true)
    }
    private func saveWindows(on screen: NSScreen?) {
        guard audience.windowed, let area = screen?.visibleFrame else { return }
        WindowPair.save((audience.frame, presenter.frame), in: area)
    }
    enum Plan { case split, rehearsal, audience, windows }
    /// Divider positions before the presenter moved them: current/next 62:38, slides/notes 60:40.
    func applyDefaultDividers() {
        presenter.contentView?.layoutSubtreeIfNeeded()
        func saved(_ split: NSSplitView) -> Bool {
            UserDefaults.standard.object(forKey: "NSSplitView Subview Frames \(split.autosaveName ?? "")") != nil
        }
        if !saved(previews) { previews.setPosition((previews.bounds.width * 0.62).rounded(), ofDividerAt: 0) }
        if !saved(split) { split.setPosition((split.bounds.height * 0.6).rounded(), ofDividerAt: 0) }
    }
    /// The black cover sits on the audience slide only: in a rehearsal the deck is the presenter's
    /// current-slide preview, which keeps showing the slide (the state still says 화면 가림).
    private func applyBlackout() {
        if blackout && player.window === audience {
            blank.frame = player.bounds
            if blank.superview !== player { player.addSubview(blank) }
        } else {
            blank.removeFromSuperview()
        }
    }
    /// ⌥⌘T, also on one display, where no presenter window shows the switch.
    func toggleTranslation() {
        guard let translation else { return }
        translation.toggle()
        if translation.isOn && !presenter.isVisible { tell("실시간 번역을 준비하는 중…") }
    }
    /// The captions, and a problem once when it appears.
    @objc private func translationChanged() {
        guard let translation, !ended else { return }
        captionView.lines = translation.captions
        if translation.captions.isEmpty {
            captionView.removeFromSuperview()
        } else if captionView.superview !== player {
            captionView.frame = player.bounds
            // 화면 가리기 covers the captions with the slide.
            if blank.superview === player { player.addSubview(captionView, positioned: .below, relativeTo: blank) }
            else { player.addSubview(captionView) }
        }
        guard translation.state != translationState else { return }
        translationState = translation.state
        if case .failed(let problem) = translation.state { tell(problem.message) }
    }
    /// A message for the presenter: in the presenter window, or for a moment on the slide when
    /// that is all there is.
    func tell(_ text: String) {
        if presenter.isVisible { flashCue(text, for: 10) } else { showHint(text) }
    }
    /// Put the deck back on the audience screen after a rehearsal showed it in the preview.
    private func showAudienceSlide() {
        guard current.liveView != nil else { return }
        current.showLive(nil)
        audience.contentView = player
        capture()
    }
    private func showHint(_ text: String) {
        hint.text.stringValue = text
        hint.text.preferredMaxLayoutWidth = max(player.bounds.width - 80, 160)
        player.addSubview(hint)
        NSLayoutConstraint.activate([
            hint.centerXAnchor.constraint(equalTo: player.centerXAnchor),
            hint.bottomAnchor.constraint(equalTo: player.bottomAnchor, constant: -40),
        ])
        hintEnd?.cancel()
        hintEnd = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: UInt64(Self.hintSeconds * 1_000_000_000)) } catch { return }
            self?.hint.removeFromSuperview()
        }
    }
    /// P: presenter view on or off. On one display it flips between the presenter view and the
    /// audience screen, so a rehearsal can always come back. While the presenter's display is
    /// mirrored it changes nothing, so the end of mirroring brings no surprise.
    func togglePresenterView() {
        if let home = Self.displays()?.home, !Self.isPrivate(home) {
            showHint("화면 미러링 중에는 발표자 화면을 열 수 없습니다")
            return
        }
        if twoWindows && presenter.isMiniaturized { presenter.deminiaturize(nil); return }
        if twoWindows || Self.displays()?.external != nil { presenterEnabled.toggle() }
        else if presenterEnabled { swap.toggle() }
        else { presenterEnabled = true; swap = false }
        arrange()
    }
    /// Two displays: presenter and audience apart. One display shows either the audience screen
    /// (swapped, as start() leaves it, or presenter mode off) or a rehearsal: the presenter view
    /// in front, with the live slide in its preview. With `windows` it shows the slide in a normal
    /// window beside the notes, or alone after P.
    nonisolated static func plan(external: Bool, presenter: Bool, swap: Bool, windows: Bool = false) -> Plan {
        if windows && !external { return .windows }
        guard presenter else { return .audience }
        if external { return .split }
        return swap ? .audience : .rehearsal
    }
    func navigate(_ action: String) {
        presses = max(0, presses + (action == "down" || action == "next" ? 1 : -1))
        player.callAsyncJavaScript("""
            if (\(DeckJS.ready)) {
                const api = \(DeckJS.api);
                if (window.__remarpPresenter?.navigate) __remarpPresenter.navigate(api, action);
                else api.handleNavigationAction(action);
            }
            """, arguments: ["action": action], in: nil, in: .page) { [weak self] _ in
            self?.tick() // show the new step cue without waiting for the timer
        }
    }
    @objc func previous() { navigate("prev") }
    @objc func advance() { navigate("next") }
    @objc func exchange() {
        if audience.windowed { place(WindowPair.exchanged((audience.frame, presenter.frame))); return }
        swap.toggle()
        swappedDisplay = swap ? audienceDisplay : nil
        arrange()
    }
    @objc func toggle() { clock.toggle(); pause.title = clock.paused ? "계속" : "일시정지"; remoteChanged() }
    @objc func toggleStage() {
        let flip = "window.__remarpPresenter ? __remarpPresenter.stage() : null"
        player.evaluateJavaScript(flip)
    }
    func showNoteSize() { sizeLabel.stringValue = "\(noteSize)px" }
    func setNoteSize(_ size: Int) {
        Settings.noteSize = size
        box.resize(size); showNoteSize()
    }
    @objc func smallerNotes() { setNoteSize(Settings.steppedNoteSize(noteSize, by: -1)) }
    @objc func largerNotes() { setNoteSize(Settings.steppedNoteSize(noteSize, by: 1)) }
    /// Render notes with the deck's presenter renderer (↓ marks, summary and sources below).
    func showNotes(_ index: Int) {
        if box.isEditing && box.index != index { box.save() }
        let text = slides.indices.contains(index) ? slides[index].notes : ""
        box.index = index; box.text = text
        guard !text.isEmpty else { notes.show("<p class=\"empty\">이 슬라이드에는 노트가 없습니다.</p>", size: noteSize); return }
        if assistance[index] != nil { notes.showPrivate(text, size: noteSize); return }
        player.callAsyncJavaScript("return window.__remarpPresenter ? __remarpPresenter.notes(text) : null",
                                   arguments: ["text": text], in: nil, in: .page) { [weak self] result in
            guard let self = self, !self.ended, self.slideIndex == index else { return }
            let rich = (try? result.get()) as? String
            self.notes.show(rich ?? NotesView.escape(text), size: self.noteSize)
        }
    }
    func showCue(_ value: Any?) {
        if let held = cueHeld, Date() < held { return }
        guard let info = value as? [String: Any], let text = info["text"] as? String else { cue.isHidden = true; return }
        cue.isHidden = false
        if cue.stringValue != text { cue.stringValue = text }
        cue.textColor = info["more"] as? Bool == true ? .systemOrange : .systemGreen
    }
    @objc func tick() {
        let s = Int(clock.elapsed.components.seconds)
        time.stringValue = String(format: "%02d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
        guard presenter.isVisible || remote != nil, !busy, !ended else { return }
        busy = true
        let probe = """
        (function (d, presenter) {
            const cue = presenter ? presenter.cue() : null;
            const step = cue && Number.isInteger(cue.step) ? cue.step : (d.currentSlide === \(slideIndex) ? \(presses) : 0);
            // The phone's keyword card; a failure here must not stop the slide, cue and notes.
            let card = null;
            try { card = presenter && presenter.phoneCard ? presenter.phoneCard(d.currentSlide, step) : null; } catch (e) {}
            return [d.currentSlide, d.nextVisibleIndex(d.currentSlide, 1), d.totalSlides, cue,
                    typeof card === 'string' && card ? card : null];
        })(\(DeckJS.api), window.__remarpPresenter)
        """
        player.evaluateJavaScript(probe) { [weak self] value, _ in
            guard let self = self else { return }
            self.busy = false
            guard !self.ended, let info = value as? [Any], info.count == 5,
                  let i = info[0] as? Int, let n = info[1] as? Int, let total = info[2] as? Int else { return }
            self.total = total
            self.phoneCard = info[4] as? String
            self.cueInfo = info[3] as? [String: Any]
            if self.slideIndex != i {
                self.slideIndex = i
                self.position.stringValue = "\(i + 1) / \(total)" + (self.blackout ? "  · 화면 가림" : "")
                self.presses = 0
                self.showNotes(i)
            }
            let step = self.cueInfo?["step"] as? Int ?? self.presses
            if let card = self.assistance[i]?.card(at: step) { self.phoneCard = card }
            self.showCue(info[3])
            // The notes follow ↓: highlight and scroll to what to say at this step.
            let cueInfo = info[3] as? [String: Any]
            self.notes.follow(cueInfo?["step"] as? Int ?? self.presses, last: cueInfo?["more"] as? Bool == false)
            self.takeJump()
            if n != self.nextIndex && self.nextLoaded {
                self.nextIndex = n; self.next.isHidden = n < 0
                if n >= 0 {
                    let show = "window.__remarpPresenter ? __remarpPresenter.follow(\(DeckJS.api), \(n)) : " +
                        "\(DeckJS.api).showSlide(\(n),false)"
                    self.next.evaluateJavaScript(show) { [weak self] _, _ in
                        guard let self = self else { return }
                        self.remote?.nextShown(n, in: self.next)
                    }
                }
            }
            if self.presenter.isVisible { self.capture() }
            self.remoteChanged()
        }
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool { stop(); return false }

    // MARK: Phone remote

    var onOpenPhone: (() -> Void)?
    @objc func openRemote() { onOpenPhone?() }
    func showRemote(bind: RemoteServer.Bind) { showRemote(.local(bind)) }

    func showRemote(_ mode: PhoneRemote.Mode, checkAccount: (() -> Void)? = nil) {
        guard !ended else { return }
        if let current = remote, (current.relay != nil) != mode.isRelay || !current.link.running { current.end() }
        if remote == nil {
            let made = PhoneRemote(mode: mode)
            made.checkAccount = checkAccount
            adopt(made)
            made.start()
            if nextIndex >= 0 { made.nextShown(nextIndex, in: next) }
        }
        remote?.showPanel()
    }

    /// Transfer ownership without opening a new socket or changing any paired device keys.
    func adopt(_ phone: PhoneRemote) {
        phone.attach(to: self)
        phone.onEnd = { [weak self, weak phone] in
            guard let self, self.remote === phone else { return }
            self.remote = nil
            self.remoteChanged()
        }
        remote = phone
    }

    /// A phone's command takes the same path as the key in the presenter window.
    func handle(_ command: RemoteProtocol.Command) {
        guard !ended else { return }
        switch command {
        case .next: navigate("down")
        case .prev: navigate("up")
        case .first: first()
        case .blackout: toggleBlackout()
        case .pause: toggle()
        }
    }
    /// Back to the first slide that is not hidden, at its first step. Showing the slide already on screen keeps its
    /// revealed steps, so from that slide the deck passes through the one beside it, whose
    /// leaving resets its steps.
    /// A deck ignores moves while a slide transition runs, so this tries again for a moment.
    func first(attempt: Int = 0) {
        presses = 0
        let script = "window.__remarpPresenter?.resetCue(); \(DeckJS.ready) && (function (d) { if (d.transitioning) return 'busy'; " +
            "const to = Math.max(0, d.nextVisibleIndex?.(-1, 1) ?? 0); " + // a runtime from before hidden slides has none
            "if (d.currentSlide === to && d.totalSlides > 1) d.showSlide(to ? to - 1 : 1, false); " +
            "d.showSlide(to, false); return 'done'; })(\(DeckJS.api))"
        player.evaluateJavaScript(script) { [weak self] value, _ in
            guard let self = self, !self.ended else { return }
            if value as? String == "busy" && attempt < 15 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.first(attempt: attempt + 1) }
            } else {
                self.tick()
            }
        }
    }
    /// Move the audience to a slide by its index; the presenter view and the phones follow it.
    /// Like first(), it tries again while a slide transition runs.
    func go(to index: Int, attempt: Int = 0) {
        let script = "\(DeckJS.ready) && (function (d) { if (d.transitioning) return 'busy'; " +
            "d.showSlide(\(index), false); return 'done'; })(\(DeckJS.api))"
        player.evaluateJavaScript(script) { [weak self] value, _ in
            guard let self = self, !self.ended else { return }
            if value as? String == "busy" && attempt < 15 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.go(to: index, attempt: attempt + 1) }
            } else {
                self.nextIndex = -2 // the preview may have moved itself: show the next slide again
                self.tick()
            }
        }
    }
    /// A slide the presenter picked in the next-slide preview is meant for the audience.
    private func takeJump() {
        guard nextLoaded, presenter.isVisible else { return }
        next.evaluateJavaScript("window.__remarpPresenter ? __remarpPresenter.takeJump() : null") { [weak self] value, _ in
            guard let self = self, !self.ended, let index = value as? Int, index >= 0 else { return }
            self.go(to: index)
        }
    }
    /// Black out the audience slide, wherever it is shown, or bring it back.
    @objc func toggleBlackout() {
        blackout.toggle()
        applyBlackout()
        position.stringValue = slideIndex >= 0 ? "\(slideIndex + 1) / \(total)" + (blackout ? "  · 화면 가림" : "") : ""
        remoteChanged()
    }
    /// The card the phones show, from what the presenter window shows now.
    func remoteState() -> RemoteState {
        var state = RemoteState()
        state.deck = deckTitle
        state.index = max(slideIndex, 0)
        state.total = total
        if slides.indices.contains(slideIndex) {
            state.title = slides[slideIndex].title
            state.notes = phoneCard ?? slides[slideIndex].notes
            state.hasCard = phoneCard != nil
        }
        state.step = cueInfo?["step"] as? Int ?? (cueInfo == nil ? presses : nil)
        state.more = cueInfo?["more"] as? Bool
        state.cue = cueInfo?["text"] as? String ?? ""
        state.nextIndex = nextIndex >= 0 ? nextIndex : -1
        state.nextTitle = slides.indices.contains(nextIndex) ? slides[nextIndex].title : ""
        state.elapsed = Int(clock.elapsed.components.seconds)
        state.paused = clock.paused
        state.blackout = blackout
        return state
    }
    /// Something on the card or the device list changed.
    func remoteChanged() {
        if let remote = remote, remote.link.running {
            if slideIndex >= 0 { remote.update(remoteState()) }
            let count = remote.link.connectedDevices.count
            remoteLabel.stringValue = count > 0 ? "휴대폰 \(count)대 연결됨" : "휴대폰 리모컨 켜짐"
        } else {
            remoteLabel.stringValue = ""
        }
        remoteLabel.isHidden = remoteLabel.stringValue.isEmpty
    }
    @objc func stop() {
        guard !ended else { return }
        // A note being typed is handed to the main window, as moving to another slide does.
        box.save()
        ended = true
        stopNativePen()
        timer?.invalidate()
        if let monitor = monitor { NSEvent.removeMonitor(monitor) }
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        captionView.removeFromSuperview()
        translation?.presentationEnded()
        audienceCheck?.cancel()
        saveWindows(on: NSScreen.screens.first { Self.displayID($0) == audienceDisplay })
        presenter.orderOut(nil); audience.orderOut(nil)
        player.stopLoading(); next.stopLoading()
        try? lease?.close(); lease = nil
        remote?.end(presentationEnded: true); remote = nil
        awake?.release(); awake = nil
        finish?(); finish = nil
    }
}

/// A caption near the bottom of the full-screen slide. It takes no mouse, so clicks reach the deck.
@MainActor final class StageHint: NSView {
    let text = label("", 15)
    init() {
        super.init(frame: .zero)
        text.textColor = .white
        text.alignment = .center
        text.lineBreakMode = .byWordWrapping
        text.maximumNumberOfLines = 3
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.8).cgColor
        layer?.cornerRadius = 10
        for view in [self, text] as [NSView] { view.translatesAutoresizingMaskIntoConstraints = false }
        addSubview(text)
        NSLayoutConstraint.activate([
            text.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            text.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
            text.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            text.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

// Small builders for the presenter window.
@MainActor private func makeWindow(_ title: String, _ width: CGFloat, _ height: CGFloat) -> NSWindow {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
    window.title = title
    window.isReleasedWhenClosed = false
    window.center()
    return window
}

@MainActor private func label(_ text: String, _ size: CGFloat = 13) -> NSTextField {
    let field = NSTextField(labelWithString: text)
    field.font = .systemFont(ofSize: size)
    field.lineBreakMode = .byTruncatingTail
    return field
}

/// Which views leave a row that is too narrow for all of them, in the order of `first`.
@MainActor private func yielding(_ views: [NSView], spacing: CGFloat, in width: CGFloat, first: [NSView]) -> [NSView] {
    func needed(_ view: NSView) -> CGFloat { view.intrinsicContentSize.width + spacing }
    var total = views.reduce(-spacing) { $0 + needed($1) }, leaving: [NSView] = []
    for view in first where total > width {
        leaving.append(view)
        total -= needed(view)
    }
    return leaving
}

/// Tells its width whenever it changes, before the layout that follows.
@MainActor private final class WidthView: NSView {
    var widthChanged: ((CGFloat) -> Void)? { didSet { changed() } }
    func changed() { if bounds.width > 0 { widthChanged?(bounds.width) } }
    override func setFrameSize(_ size: NSSize) {
        let before = bounds.width
        super.setFrameSize(size)
        if bounds.width != before { changed() }
    }
}

/// Let a row be narrower than its views: these leave it, last first, when there is no room.
@MainActor private func giveWay(in row: NSStackView, _ views: [NSView]) {
    row.setClippingResistancePriority(.defaultLow, for: .horizontal)
    for (i, view) in views.enumerated() {
        row.setVisibilityPriority(.init(rawValue: NSStackView.VisibilityPriority.detachOnlyIfNecessary.rawValue - Float(i)), for: view)
    }
}

@MainActor private func stack(_ views: [NSView], vertical: Bool = false) -> NSStackView {
    let s = NSStackView(views: views)
    s.orientation = vertical ? .vertical : .horizontal
    s.alignment = vertical ? .leading : .centerY
    s.spacing = 10
    return s
}
