import AppKit
import CoreImage

/// The Mac side of the phone remote: the QR code and address to open, the connected devices
/// with a button to disconnect each, and a button that turns the remote off. Closing the panel
/// turns the remote off too.
@MainActor final class RemotePanel: NSPanel {
    let qr = NSImageView()
    let address = NSTextField(labelWithString: "")
    let status = NSTextField(wrappingLabelWithString: "")
    /// Other addresses of this Mac, for a phone on another of its networks.
    let others = NSTextField(wrappingLabelWithString: "")
    let list = NSStackView()
    let empty = NSTextField(labelWithString: "연결된 기기가 없습니다.")
    var onDisconnect: ((String) -> Void)?
    /// The listed devices' keys, by row: a key is a secret and never goes into a view's identifier.
    private var keys: [String] = []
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
        let heading = NSTextField(labelWithString: "휴대폰 카메라로 QR 코드를 스캔하세요")
        heading.font = .boldSystemFont(ofSize: 14)
        qr.imageScaling = .scaleProportionallyUpOrDown
        qr.widthAnchor.constraint(equalToConstant: 220).isActive = true
        qr.heightAnchor.constraint(equalToConstant: 220).isActive = true
        address.isSelectable = true
        address.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        address.lineBreakMode = .byTruncatingMiddle
        let help = NSTextField(wrappingLabelWithString:
            "휴대폰과 이 Mac이 같은 Wi‑Fi에 있어야 합니다. 주소는 이번 발표에서만 쓸 수 있고, 발표를 끝내거나 " +
            "이 창을 닫으면 닫힙니다. 처음 켜면 macOS가 로컬 네트워크나 수신 연결을 허용할지 물을 수 있습니다. " +
            "허용해야 휴대폰이 연결됩니다.")
        help.font = .systemFont(ofSize: 11)
        help.textColor = .secondaryLabelColor
        status.font = .systemFont(ofSize: 12)
        status.textColor = .systemRed
        status.isHidden = true
        let devicesTitle = NSTextField(labelWithString: "연결된 기기")
        devicesTitle.font = .boldSystemFont(ofSize: 12)
        list.orientation = .vertical; list.alignment = .leading; list.spacing = 6
        empty.textColor = .secondaryLabelColor
        list.addArrangedSubview(empty)
        let off = NSButton(title: "리모컨 끄기", target: self, action: #selector(turnOff))
        others.font = .monospacedSystemFont(ofSize: 10, weight: .regular)
        others.textColor = .secondaryLabelColor
        others.isSelectable = true
        others.isHidden = true
        let column = NSStackView(views: [heading, qr, address, others, help, status, devicesTitle, list, off])
        column.orientation = .vertical; column.alignment = .centerX; column.spacing = 10
        column.edgeInsets = NSEdgeInsets(top: 16, left: 18, bottom: 16, right: 18)
        for view in [others, help, status, devicesTitle, list] as [NSView] {
            view.widthAnchor.constraint(equalTo: column.widthAnchor, constant: -36).isActive = true
        }
        column.setCustomSpacing(16, after: status)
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

    @objc private func turnOff() { onTurnOff?() }

    /// Show the address to open, or why there is none.
    func show(url: URL?, problem: String?, alternatives: [URL] = []) {
        others.stringValue = alternatives.isEmpty ? "" : "다른 네트워크라면: " + alternatives.map(\.absoluteString).joined(separator: "\n")
        others.isHidden = alternatives.isEmpty
        if let url = url {
            address.stringValue = url.absoluteString
            qr.image = Self.code(url.absoluteString)
        } else {
            address.stringValue = ""
            qr.image = nil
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
            let name = NSTextField(labelWithString: "\(device.name) · \(device.address) · \(time.string(from: device.since))부터")
            name.lineBreakMode = .byTruncatingTail
            let cut = NSButton(title: "끊기", target: self, action: #selector(disconnect(_:)))
            cut.tag = row
            cut.controlSize = .small
            let row = NSStackView(views: [name, cut])
            row.orientation = .horizontal; row.spacing = 8
            name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            list.addArrangedSubview(row)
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
