import AppKit
import IOKit.pwr_mgt
import WebKit

/// One link for one presentation. Before Play only the waiting card can reach a phone.
@MainActor final class PhoneRemote: NSObject, NSWindowDelegate {
    enum Mode {
        case local(RemoteServer.Bind)
        case relay(RelayHost.Config)
        var isRelay: Bool { if case .relay = self { return true } else { return false } }
    }

    let link: RemoteLink
    let panel = RemotePanel()
    let binding: RemoteServer.Bind
    /// The local server, when that is the link.
    var server: RemoteServer? { link as? RemoteServer }
    var relay: RelayHost? { link as? RelayHost }
    private weak var session: PresentationController?
    private var problem: String?
    private var thumbIndex: Int?
    private var thumbWanted = -2
    /// The address in the QR code, once the listener (or the relay) is ready.
    private(set) var url: URL?
    var onEnd: (() -> Void)?

    var onStatus: ((String) -> Void)?
    var checkAccount: (() -> Void)?
    private var accountWatch: Task<Void, Never>?

    init(mode: Mode) {
        switch mode {
        case .local(let bind): binding = bind; link = RemoteServer()
        case .relay(let config): binding = .lan; link = RelayHost(config)
        }
        super.init()
        panel.delegate = self
        panel.relay = mode.isRelay
        panel.onTurnOff = { [weak self] in self?.end() }
        panel.onDisconnect = { [weak self] key in self?.link.disconnect(key: key) }
        // Only while the remote is on: a link that has been turned off runs nothing.
        link.onCommand = { [weak self] command in
            guard let self else { return }
            self.checkAccount?()
            guard self.link.running, let session = self.session, session.slideIndex >= 0 else { return }
            session.handle(command)
        }
        link.onChange = { [weak self] in self?.refresh() }
        link.onFail = { [weak self] text in self?.problem = text; self?.refresh() }
        // onFail(nil) arrives with .ready, which also reports the port through onChange.
    }

    func start() {
        if let relay = relay {
            relay.start()
        } else if let server = server {
            do { try server.start(binding) } catch {
                problem = "리모컨 서버를 열지 못했습니다 (\(error.localizedDescription))."
            }
        }
        if session == nil, link.running {
            link.broadcast(.waiting)
        }
        if checkAccount != nil, link.running {
            accountWatch = Task { [weak self] in
                while self?.link.running == true {
                    do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
                    self?.checkAccount?()
                }
            }
        }
        refresh()
    }

    func attach(to show: PresentationController) {
        panel.orderOut(nil)
        onStatus = nil
        session = show
        panel.waiting = false
        refresh()
    }

    func showPanel() {
        if !panel.isVisible { place() }
        panel.makeKeyAndOrderFront(nil)
    }

    /// Center the panel on a display the audience does not see. Its QR code lets anyone who sees
    /// it join, so with a second display it never opens on the audience's, even when the audience
    /// window is key (전체 화면만). With one display there is no other place.
    private func place() {
        let audience = session?.audience
        guard let shown = audience?.isVisible == true ? audience?.screen : nil,
              let target = NSScreen.screens.first(where: { $0 != shown && $0 == session?.presenter.screen })
                ?? NSScreen.screens.first(where: { $0 != shown })
        else { panel.center(); return }
        let area = target.visibleFrame, size = panel.frame.size
        panel.setFrameOrigin(NSPoint(x: area.midX - size.width / 2, y: area.midY - size.height / 2))
    }

    /// The host a phone reaches: this Mac's first local-network address (or loopback in checks).
    private func hosts() -> [String] {
        binding == .loopback ? ["127.0.0.1"] : RemoteProtocol.lanAddresses()
    }

    private func refresh() {
        let count = link.connectedDevices.count
        let connected = count > 0 ? "휴대폰 \(count)대 연결됨" : "휴대폰 연결 대기 중"
        if !link.running {
            onStatus?("연결 다시 시도")
        } else if relay?.phase == .creating || relay?.phase == .connecting {
            onStatus?("중계 연결 중")
        } else {
            onStatus?(connected)
        }
        panel.waiting = session == nil && link.running
        let waiting = panel.waiting ? connected + " · Mac에서 ▶를 누르면 발표와 노트 공유가 시작됩니다. 창을 닫아도 연결은 유지됩니다." : nil
        var shown = problem
        url = nil
        var alternatives: [URL] = []
        if let relay = relay {
            url = relay.inviteURL
            if shown == nil && (relay.phase == .creating || relay.phase == .connecting) {
                shown = "인터넷 중계에 연결하는 중입니다…"
            }
            panel.show(url: url, problem: shown ?? waiting, shown: relay.session?.phoneURL.absoluteString)
            panel.show(devices: relay.listedDevices)
            session?.remoteChanged()
            return
        }
        if let server = server, let port = server.port {
            let addresses = hosts().compactMap { URL(string: "http://\($0):\(port)/r/\(server.pairing)") }
            url = addresses.first
            alternatives = Array(addresses.dropFirst())
            if url == nil && shown == nil {
                shown = "이 Mac에 사설 로컬 네트워크 주소(10.x, 172.16–31.x, 192.168.x)가 없습니다. " +
                    "휴대폰과 같은 Wi‑Fi나 이더넷에 연결하세요. 다른 주소 대역(예: 100.64.x)만 쓰는 네트워크에서는 리모컨을 쓸 수 없습니다."
            }
        }
        panel.show(url: url, problem: shown ?? waiting, alternatives: alternatives)
        panel.show(devices: link.listedDevices)
        session?.remoteChanged()
    }

    /// Send the session's card to the phones.
    func update(_ state: RemoteState) {
        checkAccount?()
        guard link.running, session != nil else { return }
        var state = state
        state.nextThumb = thumbIndex == state.nextIndex ? thumbIndex : nil
        link.broadcast(state)
    }

    /// The next-slide preview moved to `index`: take its picture once it has drawn.
    func nextShown(_ index: Int, in view: WKWebView) {
        thumbWanted = index
        // A preview in a window that is not on screen (presenting without the presenter window)
        // may not draw; the phone then shows the next slide's title only.
        guard index >= 0, view.window?.isVisible == true else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self, weak view] in
            guard let self = self, let view = view, self.thumbWanted == index, self.link.running else { return }
            // Only the slide, without the letterbox around it in the preview.
            let rect = "(function () { var e = document.querySelector('.slide.active'); if (!e) return null; " +
                "var r = e.getBoundingClientRect(); return [r.left, r.top, r.width, r.height]; })()"
            view.evaluateJavaScript(rect) { [weak self, weak view] value, _ in
                guard let self = self, let view = view else { return }
                let config = WKSnapshotConfiguration()
                if let r = value as? [Double], r.count == 4, r[2] > 40, r[3] > 20 {
                    config.rect = CGRect(x: r[0], y: r[1], width: r[2], height: r[3]).intersection(view.bounds)
                }
                config.snapshotWidth = 480
                self.snapshot(view, config, index)
            }
        }
    }

    private func snapshot(_ view: WKWebView, _ config: WKSnapshotConfiguration, _ index: Int) {
        view.takeSnapshot(with: config) { [weak self] image, _ in
            guard let self = self, self.link.running, self.thumbWanted == index, let image = image, let tiff = image.tiffRepresentation,
                  let bitmap = NSBitmapImageRep(data: tiff) else { return }
            // The relay carries at most 96000 bytes; a busy slide gets a lower quality instead of no picture.
            let limit = self.link.thumbnailLimit ?? Int.max
            guard let jpeg = [0.7, 0.5, 0.35].lazy.compactMap({
                bitmap.representation(using: .jpeg, properties: [.compressionFactor: $0])
            }).first(where: { $0.count <= limit }) else { return }
            self.link.thumbnail = (index, jpeg)
            self.thumbIndex = index
            self.session?.remoteChanged()
        }
    }

    /// Turn the remote off: sockets close, the panel goes away and the session forgets it.
    /// `ended`: the presentation ended too, which the phone says instead of "the remote is off".
    func end(presentationEnded: Bool = false) {
        panel.delegate = nil
        panel.close()
        finish(ended: presentationEnded)
    }

    func windowWillClose(_ notification: Notification) {
        // The window is reusable. Only discard a failed attempt with no live link.
        guard notification.object as? NSWindow === panel, !link.running else { return }
        panel.delegate = nil
        finish(ended: false)
    }

    private func finish(ended: Bool) {
        accountWatch?.cancel()
        checkAccount = nil
        session = nil
        link.onChange = nil
        link.onFail = nil
        link.onCommand = nil
        link.stop(ended: ended)
        link.thumbnail = nil
        url = nil
        panel.show(url: nil, problem: nil)
        panel.show(devices: [])
        onEnd?(); onEnd = nil
    }
}

/// Keeps the display awake, and with it the screen saver and the automatic lock away, while a
/// presentation runs. macOS drops the assertion by itself if the app exits for any reason.
final class DisplayAwake {
    private(set) var id: IOPMAssertionID = 0
    private(set) var held = false
    static let reason = "Slidory 발표 중"

    init() {
        held = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                                           IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                           Self.reason as CFString, &id) == kIOReturnSuccess
    }

    func release() {
        guard held else { return }
        IOPMAssertionRelease(id)
        held = false
    }

    deinit { release() }
}
