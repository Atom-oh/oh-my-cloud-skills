import AppKit
import WebKit

typealias Object = [String: Any]

@MainActor func label(_ text: String, _ size: CGFloat = 13) -> NSTextField {
    let field = NSTextField(labelWithString: text)
    field.font = .systemFont(ofSize: size)
    field.lineBreakMode = .byTruncatingTail
    return field
}

@MainActor func stack(_ views: [NSView], vertical: Bool = false) -> NSStackView {
    let s = NSStackView(views: views)
    s.orientation = vertical ? .vertical : .horizontal
    s.alignment = vertical ? .leading : .centerY
    s.spacing = 10
    return s
}

@MainActor func install(_ view: NSView, in window: NSWindow, inset: CGFloat = 16) {
    let host = NSView()
    window.contentView = host
    host.addSubview(view)
    view.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
        view.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: inset),
        view.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -inset),
        view.topAnchor.constraint(equalTo: host.topAnchor, constant: inset),
        view.bottomAnchor.constraint(equalTo: host.bottomAnchor, constant: -inset)
    ])
}

@MainActor func editorBox(_ text: NSTextView, height: CGFloat) -> NSScrollView {
    let scroll = NSScrollView()
    scroll.hasVerticalScroller = true
    scroll.borderType = .bezelBorder
    text.isRichText = false
    text.isAutomaticQuoteSubstitutionEnabled = false
    text.isAutomaticDashSubstitutionEnabled = false
    text.isAutomaticTextReplacementEnabled = false
    text.font = .monospacedSystemFont(ofSize: 14, weight: .regular)
    text.textContainerInset = NSSize(width: 8, height: 8)
    text.isVerticallyResizable = true
    text.autoresizingMask = [.width]
    text.textContainer?.widthTracksTextView = true
    scroll.documentView = text
    scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: height).isActive = true
    return scroll
}

@MainActor func makeWindow(_ title: String, _ width: CGFloat, _ height: CGFloat) -> NSWindow {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
    window.title = title
    window.isReleasedWhenClosed = false
    window.center()
    return window
}

@MainActor func alert(_ title: String, _ message: String = "", ok: String = "확인", cancel: Bool = false) -> Bool {
    let a = NSAlert()
    a.messageText = title
    a.informativeText = message
    a.addButton(withTitle: ok)
    if cancel { a.addButton(withTitle: "나중에") }
    return a.runModal() == .alertFirstButtonReturn
}

@MainActor func fields(_ title: String, _ rows: [(String, String, Bool)], ok: String) -> [String]? {
    let a = NSAlert()
    a.messageText = title
    var inputs: [NSTextField] = []
    var views: [NSView] = []
    for (name, value, secret) in rows {
        let field: NSTextField = secret ? NSSecureTextField() : NSTextField()
        field.stringValue = value
        field.widthAnchor.constraint(equalToConstant: 410).isActive = true
        views.append(label(name))
        views.append(field)
        inputs.append(field)
    }
    let s = stack(views, vertical: true)
    s.frame.size = s.fittingSize
    a.accessoryView = s
    a.addButton(withTitle: ok)
    a.addButton(withTitle: "취소")
    a.window.initialFirstResponder = inputs.first
    return a.runModal() == .alertFirstButtonReturn ? inputs.map { $0.stringValue } : nil
}

// Deck HTML never receives a handler for calling native code.
final class DeckView: WKWebView, WKNavigationDelegate {
    var root: URL?
    var onReady: (() -> Void)?
    init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        super.init(frame: .zero, configuration: config)
        navigationDelegate = self
    }
    required init?(coder: NSCoder) { fatalError() }
    func open(_ file: URL) {
        root = file.deletingLastPathComponent()
        load(URLRequest(url: file))
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { onReady?() }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url, let root = root else { decisionHandler(.cancel); return }
        let inside = url.scheme == root.scheme && url.host == root.host && url.port == root.port &&
            url.standardized.path.hasPrefix(root.standardized.path + "/")
        decisionHandler(inside || url.absoluteString == "about:blank" ? .allow : .cancel)
    }
}

struct HelperError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

func pythonURL() throws -> URL {
    let python = [ProcessInfo.processInfo.environment["REACTIVE_PYTHON"], "/opt/homebrew/bin/python3",
                  "/usr/local/bin/python3", "/usr/bin/python3"].compactMap { $0 }
        .first { FileManager.default.isExecutableFile(atPath: $0) }
    guard let python = python else { throw HelperError(message: "Python 3.9 이상을 설치하세요.") }
    return URL(fileURLWithPath: python)
}

func helper(_ command: Object) throws -> Any {
    let process = Process()
    let resources = Bundle.main.resourceURL!
    process.executableURL = try pythonURL()
    process.arguments = ["-B", resources.appendingPathComponent("app/workspace.py").path]
    let input = Pipe(), output = Pipe()
    process.standardInput = input
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    let bytes = try JSONSerialization.data(withJSONObject: command)
    try process.run()
    input.fileHandleForWriting.write(bytes)
    input.fileHandleForWriting.closeFile()
    let raw = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard let reply = (try? JSONSerialization.jsonObject(with: raw)) as? Object else {
        throw HelperError(message: "로컬 도구를 실행하지 못했습니다. Python 3.9 이상과 앱 번들을 확인하세요.")
    }
    if let message = reply["error"] as? String { throw HelperError(message: message) }
    return reply["result"] ?? NSNull()
}

final class LocalHost {
    private let process = Process(), lifetime = Pipe()
    private var base: URL?

    func address(for file: URL) throws -> URL {
        if base == nil {
            let output = Pipe()
            process.executableURL = try pythonURL()
            process.arguments = ["-B", Bundle.main.resourceURL!.appendingPathComponent("app/local_host.py").path]
            process.standardInput = lifetime
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            try process.run()
            let data = output.fileHandleForReading.availableData
            guard let line = String(data:data, encoding:.utf8),
                  let url = URL(string:line.trimmingCharacters(in:.whitespacesAndNewlines)),
                  url.host == "127.0.0.1" else {
                throw HelperError(message:"로컬 재생 서버를 시작하지 못했습니다.")
            }
            base = url
        }
        let generation = file.deletingLastPathComponent().deletingLastPathComponent()
        let document = generation.deletingLastPathComponent()
        return base!.appendingPathComponent(document.lastPathComponent)
            .appendingPathComponent(generation.lastPathComponent).appendingPathComponent("index.html")
    }
    deinit { lifetime.fileHandleForWriting.closeFile() }
}
