import AppKit
import WebKit
import CoreGraphics
import Darwin

final class AudienceWindow: NSWindow { override var canBecomeKey: Bool { true } }

@MainActor final class Presentation: NSObject, NSWindowDelegate {
    let audience = AudienceWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
    let presenter = makeWindow("발표자", 860, 620)
    let player = DeckView(), next = DeckView()
    let current = NSImageView(), notes = NSTextView(), time = label("00:00:00", 26), position = label("")
    let file: URL, address: URL, slides: [Object]
    var clock = SessionClock()
    var timer: Timer?, monitor: Any?
    var presenterEnabled = true
    var lease: FileHandle?
    var swap = false, busy = false, capturing = false
    var slideIndex = -1, nextIndex = -2, nextLoaded = false
    var finish: (() -> Void)?
    var ended = false
    let pause = NSButton()
    init(file: URL, address: URL, slides: [Object], finish: @escaping () -> Void) {
        self.file = file; self.address = address; self.slides = slides; self.finish = finish
        super.init()
        audience.isReleasedWhenClosed = false
        audience.backgroundColor = .black
        audience.level = .screenSaver
        audience.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        audience.contentView = player
        presenter.delegate = self
        current.imageScaling = .scaleProportionallyUpOrDown
        let previews = stack([current, next])
        previews.distribution = .fillEqually
        previews.heightAnchor.constraint(greaterThanOrEqualToConstant: 160).isActive = true
        let box = editorBox(notes, height: 90)
        notes.isEditable = false
        notes.font = .systemFont(ofSize: CGFloat(UserDefaults.standard.integer(forKey: "noteSize")))
        let prev = NSButton(title: "이전", target: self, action: #selector(previous))
        let forward = NSButton(title: "다음", target: self, action: #selector(advance))
        pause.title = "일시정지"; pause.target = self; pause.action = #selector(toggle)
        let switcher = NSButton(title: "화면 맞바꾸기", target: self, action: #selector(exchange))
        let close = NSButton(title: "발표 종료", target: self, action: #selector(stop))
        let main = stack([stack([time, position, pause]), label("현재 슬라이드  /  다음 슬라이드"), previews,
                          label("발표자 노트"), box, stack([prev, forward, switcher, close])], vertical: true)
        for view in [previews, box] { view.widthAnchor.constraint(equalTo: main.widthAnchor).isActive = true }
        install(main, in: presenter)
    }
    func start(at index: Int) {
        clock = SessionClock()
        player.onReady = { [weak self] in self?.player.evaluateJavaScript("deck.hideSidebar(); if (\(index) > 0) deck.showSlide(\(index),false)") }
        next.onReady = { [weak self] in
            self?.next.evaluateJavaScript("deck.hideSidebar()")
            self?.nextLoaded = true; self?.nextIndex = -2
        }
        next.open(address)
        let metadata = file.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("data.json")
        lease = try? FileHandle(forReadingFrom: metadata)
        if let lease = lease { _ = flock(lease.fileDescriptor, LOCK_SH) }
        player.open(address)
        NotificationCenter.default.addObserver(self, selector: #selector(arrange),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        arrange()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self = self else { return event }
            switch event.keyCode {
            case 53: self.stop()
            case 124, 49, 121: self.advance()
            case 123, 116: self.previous()
            case 35: self.presenterEnabled.toggle(); self.arrange()
            case 125: self.navigate("down")
            case 126: self.navigate("up")
            default: return event
            }
            return nil
        }
        let t = Timer(timeInterval: 0.4, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
    @objc func arrange() {
        let screens: [NSScreen] = NSScreen.screens
        guard let first = screens.first else { presenter.orderOut(nil); return }
        presenter.orderOut(nil)
        func displayID(_ screen: NSScreen) -> CGDirectDisplayID {
            (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
        }
        let home: NSScreen = screens.first(where: { CGDisplayIsBuiltin(displayID($0)) != 0 }) ?? first
        let external = screens.first { $0 != home && CGDisplayIsInMirrorSet(displayID($0)) == 0 }
        let target: NSScreen = swap ? home : (external ?? home)
        audience.setFrame(target.frame, display: true)
        audience.orderFrontRegardless()
        if let external = external, presenterEnabled {
            let control = swap ? external : home
            presenter.setFrame(control.visibleFrame.insetBy(dx: 16, dy: 16), display: true)
            presenter.makeKeyAndOrderFront(nil)
        } else {
            audience.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }
    func navigate(_ action: String) {
        player.evaluateJavaScript("typeof deck !== 'undefined' && deck.handleNavigationAction('\(action)')")
    }
    @objc func previous() { navigate("prev") }
    @objc func advance() { navigate("next") }
    @objc func exchange() { swap.toggle(); arrange() }
    @objc func toggle() { clock.toggle(); pause.title = clock.paused ? "계속" : "일시정지" }
    @objc func tick() {
        let s = Int(clock.elapsed.components.seconds)
        time.stringValue = String(format: "%02d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
        guard presenter.isVisible, !busy, !ended else { return }
        busy = true
        let state = """
        (() => { const i = deck.currentSlide, note = deck.presenterNotes?.[i + 1];
          return [i, deck.nextVisibleIndex(i,1), deck.totalSlides,
                  typeof note === 'string' ? note : (note?.text || '')]; })()
        """
        player.evaluateJavaScript(state) { [weak self] value, _ in
            guard let self = self else { return }
            self.busy = false
            guard !self.ended, let info = value as? [Any], info.count == 4,
                  let i = info[0] as? Int, let n = info[1] as? Int, let count = info[2] as? Int else { return }
            if self.slideIndex != i {
                self.slideIndex = i
                self.position.stringValue = "\(i + 1) / \(count)"
                self.notes.string = self.slides.indices.contains(i) ? self.slides[i]["notes"] as? String ?? "" : info[3] as? String ?? ""
            }
            if n != self.nextIndex && self.nextLoaded {
                self.nextIndex = n; self.next.isHidden = n < 0
                if n >= 0 { self.next.evaluateJavaScript("deck.showSlide(\(n),false)") }
            }
            if !self.capturing {
                self.capturing = true
                let config = WKSnapshotConfiguration()
                config.snapshotWidth = 440
                self.player.takeSnapshot(with: config) { [weak self] image, _ in
                    self?.current.image = image; self?.capturing = false
                }
            }
        }
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool { stop(); return false }
    @objc func stop() {
        guard !ended else { return }
        ended = true
        timer?.invalidate()
        if let monitor = monitor { NSEvent.removeMonitor(monitor) }
        NotificationCenter.default.removeObserver(self)
        presenter.orderOut(nil); audience.orderOut(nil)
        player.stopLoading(); next.stopLoading()
        try? lease?.close(); lease = nil
        finish?(); finish = nil
    }
}
