import AppKit
import IOKit.pwr_mgt
import WebKit

/// The phone remote of one presentation session: the server, its panel, and the card it sends.
/// The session owns it, so ending the presentation ends the remote.
@MainActor final class PhoneRemote: NSObject, NSWindowDelegate {
    let server = RemoteServer()
    let panel = RemotePanel()
    let binding: RemoteServer.Bind
    private weak var session: PresentationController?
    private var problem: String?
    private var thumbIndex: Int?
    private var thumbWanted = -2
    /// The address in the QR code, once the listener is ready.
    private(set) var url: URL?
    var onEnd: (() -> Void)?

    init(session: PresentationController, bind: RemoteServer.Bind = .lan) {
        self.session = session
        self.binding = bind
        super.init()
        panel.delegate = self
        panel.onTurnOff = { [weak self] in self?.end() }
        panel.onDisconnect = { [weak self] key in self?.server.disconnect(key: key) }
        server.onCommand = { [weak self] command in self?.session?.handle(command) }
        server.onChange = { [weak self] in self?.refresh() }
        server.onFail = { [weak self] text in self?.problem = text; self?.refresh() }
        // onFail(nil) arrives with .ready, which also reports the port through onChange.
    }

    func start() {
        do { try server.start(binding) } catch {
            problem = "리모컨 서버를 열지 못했습니다 (\(error.localizedDescription))."
        }
        refresh()
    }

    func showPanel() {
        if !panel.isVisible { panel.center() }
        panel.makeKeyAndOrderFront(nil)
    }

    /// The host a phone reaches: this Mac's first local-network address (or loopback in checks).
    private func hosts() -> [String] {
        binding == .loopback ? ["127.0.0.1"] : RemoteProtocol.lanAddresses()
    }

    private func refresh() {
        var shown = problem
        url = nil
        var alternatives: [URL] = []
        if let port = server.port {
            let addresses = hosts().compactMap { URL(string: "http://\($0):\(port)/r/\(server.pairing)") }
            url = addresses.first
            alternatives = Array(addresses.dropFirst())
            if url == nil && shown == nil {
                shown = "이 Mac에 사설 로컬 네트워크 주소(10.x, 172.16–31.x, 192.168.x)가 없습니다. " +
                    "휴대폰과 같은 Wi‑Fi나 이더넷에 연결하세요. 다른 주소 대역(예: 100.64.x)만 쓰는 네트워크에서는 리모컨을 쓸 수 없습니다."
            }
        }
        panel.show(url: url, problem: shown, alternatives: alternatives)
        panel.show(devices: server.connectedDevices)
        session?.remoteChanged()
    }

    /// Send the session's card to the phones.
    func update(_ state: RemoteState) {
        var state = state
        state.nextThumb = thumbIndex == state.nextIndex ? thumbIndex : nil
        server.broadcast(state)
    }

    /// The next-slide preview moved to `index`: take its picture once it has drawn.
    func nextShown(_ index: Int, in view: WKWebView) {
        thumbWanted = index
        // A preview in a window that is not on screen (presenting without the presenter window)
        // may not draw; the phone then shows the next slide's title only.
        guard index >= 0, view.window?.isVisible == true else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self, weak view] in
            guard let self = self, let view = view, self.thumbWanted == index, self.server.running else { return }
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
            guard let self = self, self.thumbWanted == index, let image = image, let tiff = image.tiffRepresentation,
                  let jpeg = NSBitmapImageRep(data: tiff)?.representation(using: .jpeg, properties: [.compressionFactor: 0.7])
            else { return }
            self.server.thumbnail = (index, jpeg)
            self.thumbIndex = index
            self.session?.remoteChanged()
        }
    }

    /// Turn the remote off: sockets close, the panel goes away and the session forgets it.
    func end() {
        server.stop()
        panel.delegate = nil
        panel.close()
        onEnd?(); onEnd = nil
    }

    func windowWillClose(_ notification: Notification) {
        guard notification.object as? NSWindow === panel else { return }
        panel.delegate = nil
        server.stop()
        onEnd?(); onEnd = nil
    }
}

/// Keeps the display awake, and with it the screen saver and the automatic lock away, while a
/// presentation runs. macOS drops the assertion by itself if the app exits for any reason.
final class DisplayAwake {
    private(set) var id: IOPMAssertionID = 0
    private(set) var held = false
    static let reason = "Remarp 발표 중"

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
