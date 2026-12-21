import AppKit
import CoreImage

/// The Mac side of the phone remote: the QR code and address to open, the connected devices
/// with a button to disconnect each, and a button that turns the remote off. Closing the panel
/// leaves the link available for the next scan or command.
@MainActor final class RemotePanel: NSPanel {
    let qr = NSImageView()
    let address = NSTextField(labelWithString: "")
    let status = NSTextField(wrappingLabelWithString: "")
    /// Other addresses of this Mac, for a phone on another of its networks.
    let others = NSTextField(wrappingLabelWithString: "")
    let list = NSStackView()
    let empty = NSTextField(labelWithString: "연결된 기기가 없습니다.")
    let help = NSTextField(wrappingLabelWithString: RemotePanel.localHelp)
    var onDisconnect: ((String) -> Void)?
    /// The listed devices' keys, by row: a key is a secret and never goes into a view's identifier.
    private var keys: [String] = []
    /// The internet relay instead of the local network: other help, and the address without its secrets.
    var relay = false {
        didSet {
            help.stringValue = relay ? Self.relayHelp : Self.localHelp
            title = relay ? "휴대폰 리모컨 (인터넷 중계)" : "휴대폰 리모컨"
            // Relay mode also lists paired phones that are offline.
            devicesTitle.stringValue = relay ? "등록된 기기" : "연결된 기기"
            empty.stringValue = relay ? "등록된 기기가 없습니다." : "연결된 기기가 없습니다."
        }
    }
    private let devicesTitle = NSTextField(labelWithString: "연결된 기기")
    private let heading = NSTextField(labelWithString: RemotePanel.scanHeading)
    static let scanHeading = "휴대폰 카메라로 QR 코드를 스캔하세요"

    static let localHelp = "휴대폰과 이 Mac이 같은 Wi‑Fi에 있어야 합니다. QR 코드를 본 사람은 누구나 연결할 수 있으니 청중에게 " +
        "보여 주지 마세요. 주소는 이번 발표에서만 쓸 수 있습니다. 창을 닫아도 연결은 유지됩니다. 연결을 끝내려면 리모컨 끄기를 누르세요. 처음 켜면 macOS가 로컬 네트워크나 수신 연결을 허용할지 물을 수 있습니다. " +
        "허용해야 휴대폰이 연결됩니다."
    static let relayHelp = "Mac의 플랫폼 로그인으로 중계합니다. 휴대폰은 로그인 없이 다른 Wi‑Fi나 모바일 데이터로 연결할 수 있습니다. QR 코드를 다른 사람에게 보여 주지 마세요. QR 코드 하나로 " +
        "2분 안에 휴대폰 한 대만 연결할 수 있습니다. 노트와 미리보기는 휴대폰마다 다른 키로 암호화되어, 메시지를 전달만 하는 " +
        "중계 서버는 읽을 수 없습니다. 휴대폰은 연결할 때 일회용 초대 코드를 한 번 보내지만 키는 보내지 않습니다. " +
        "창을 닫아도 중계는 유지됩니다. 연결을 끝내려면 리모컨 끄기를 누르세요."
    private let hideQR = NSButton(title: "연결 유지하고 QR 숨기기", target: nil, action: nil)
    var waiting = false {
        didSet { hideQR.isHidden = !waiting }
    }
    var onTurnOff: (() -> Void)?

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 360, height: 560),
                   styleMask: [.titled, .closable, .utilityWindow], backing: .buffered, defer: false)
        title = "휴대폰 리모컨"
        isReleasedWhenClosed = false
        isFloatingPanel = true
        hidesOnDeactivate = false
        // Above the audience window (screen-saver level), so 전체 화면만 does not hide it.
        level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        heading.font = .boldSystemFont(ofSize: 14)
        qr.imageScaling = .scaleProportionallyUpOrDown
        qr.setAccessibilityLabel("휴대폰 리모컨 연결 QR 코드")
        qr.widthAnchor.constraint(equalToConstant: 220).isActive = true
        qr.heightAnchor.constraint(equalToConstant: 220).isActive = true
        address.isSelectable = true
        address.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        address.lineBreakMode = .byTruncatingMiddle
        // labelColor: the help carries the security guidance, and secondaryLabelColor is below 4.5:1 in light mode.
        help.font = .systemFont(ofSize: 12)
        help.textColor = .labelColor
        status.font = .boldSystemFont(ofSize: 12)
        // labelColor: systemRed text is about 3:1 in light mode.
        status.textColor = .labelColor
        status.isHidden = true
        devicesTitle.font = .boldSystemFont(ofSize: 12)
        list.orientation = .vertical; list.alignment = .leading; list.spacing = 6
        empty.textColor = .labelColor
        list.addArrangedSubview(empty)
        let off = NSButton(title: "리모컨 끄기", target: self, action: #selector(turnOff))
        hideQR.target = self
        hideQR.action = #selector(hideCode)
        hideQR.isHidden = true
        let actions = NSStackView(views: [hideQR, off])
        others.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        others.textColor = .labelColor
        others.isSelectable = true
        others.isHidden = true
        // The problem, when there is one, comes before the help: it says what to do now.
        let column = NSStackView(views: [heading, qr, address, others, status, help, devicesTitle, list, actions])
        column.orientation = .vertical; column.alignment = .centerX; column.spacing = 10
        column.edgeInsets = NSEdgeInsets(top: 16, left: 18, bottom: 16, right: 18)
        for view in [others, help, status, devicesTitle, list] as [NSView] {
            view.widthAnchor.constraint(equalTo: column.widthAnchor, constant: -36).isActive = true
        }
        column.setCustomSpacing(16, after: help)
        contentView = column
        column.widthAnchor.constraint(equalToConstant: 360).isActive = true
        fit()
    }

    /// As tall as its content: the device list grows and shrinks.
    private func fit() {
        guard let column = contentView else { return }
        column.layoutSubtreeIfNeeded()
        setContentSize(NSSize(width: 360, height: column.fittingSize.height))
    }

    @objc private func hideCode() { orderOut(nil) }
    @objc private func turnOff() { onTurnOff?() }

    /// Show the address to open, or why there is none. `shown` replaces the address text when
    /// the QR code carries secrets that should not sit in a copyable field.
    func show(url: URL?, problem: String?, alternatives: [URL] = [], shown: String? = nil) {
        others.stringValue = alternatives.isEmpty ? "" : "다른 네트워크라면: " + alternatives.map(\.absoluteString).joined(separator: "\n")
        others.isHidden = alternatives.isEmpty
        if let url = url {
            address.stringValue = shown ?? url.absoluteString
            qr.image = Self.code(url.absoluteString)
            heading.stringValue = Self.scanHeading
            qr.isHidden = false
        } else {
            address.stringValue = ""
            qr.image = nil
            // No QR code to scan: no empty square under a "scan" heading.
            heading.stringValue = "아직 QR 코드가 없습니다"
            qr.isHidden = true
        }
        status.stringValue = problem ?? ""
        status.isHidden = problem == nil
        fit()
    }

    func show(devices: [RemoteServer.Device]) {
        for view in list.arrangedSubviews where view !== empty { list.removeArrangedSubview(view); view.removeFromSuperview() }
        empty.isHidden = !devices.isEmpty
        keys = devices.map(\.key)
        let time = DateFormatter()
        time.dateFormat = "HH:mm"
        for (row, device) in devices.enumerated() {
            let name = NSTextField(labelWithString: "\(device.name) · \(device.address) · \(time.string(from: device.since)) 등록")
            name.lineBreakMode = .byTruncatingTail
            let cut = NSButton(title: "끊기", target: self, action: #selector(disconnect(_:)))
            cut.tag = row
            cut.controlSize = .small
            cut.setAccessibilityLabel("\(device.name) \(time.string(from: device.since)) 등록 기기 연결 끊기")
            let row = NSStackView(views: [name, cut])
            row.orientation = .horizontal; row.spacing = 8; row.distribution = .fill
            name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            name.setContentHuggingPriority(.defaultLow, for: .horizontal)
            list.addArrangedSubview(row)
            // Full width, so every row's 끊기 sits at the same trailing edge.
            row.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true
        }
        fit()
    }

    @objc private func disconnect(_ sender: NSButton) {
        if keys.indices.contains(sender.tag) { onDisconnect?(keys[sender.tag]) }
    }

    /// A QR code drawn with whole pixels, so it stays sharp at any size.
    static func code(_ text: String) -> NSImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)),
              let cg = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: output.extent.width / 2, height: output.extent.height / 2))
    }
}
