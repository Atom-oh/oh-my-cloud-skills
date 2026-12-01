import AppKit

/// The slide on a neutral stage, kept at 16:9 with a soft shadow; deck chrome hidden.
@MainActor final class StageViewController: NSViewController {
    let deckView = DeckView(presenting: true)
    private let frameView = NSView()
    private(set) var isReady = false
    /// Why the deck did not load, shown over the stage.
    private(set) var failure: String?
    private let failureLabel = NSTextField(wrappingLabelWithString: "")
    private var pending: [() -> Void] = []
    private var slide = 0

    override func loadView() {
        let stage = StageBackground()
        frameView.wantsLayer = true
        frameView.shadow = NSShadow()
        frameView.layer?.shadowColor = NSColor.black.cgColor
        frameView.layer?.shadowOpacity = 0.22
        frameView.layer?.shadowRadius = 14
        frameView.layer?.shadowOffset = CGSize(width: 0, height: -4)
        deckView.wantsLayer = true
        deckView.layer?.cornerRadius = 6
        deckView.layer?.masksToBounds = true
        frameView.addSubview(deckView)
        stage.addSubview(frameView)
        failureLabel.alignment = .center
        failureLabel.textColor = .secondaryLabelColor
        failureLabel.isHidden = true
        failureLabel.translatesAutoresizingMaskIntoConstraints = false
        stage.addSubview(failureLabel)
        NSLayoutConstraint.activate([
            failureLabel.centerXAnchor.constraint(equalTo: stage.centerXAnchor),
            failureLabel.centerYAnchor.constraint(equalTo: stage.centerYAnchor),
            failureLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 480),
        ])
        stage.onLayout = { [weak self] in self?.place() }
        view = stage
    }

    private func place() {
        let rect = fitted(aspect: NSSize(width: 16, height: 9), in: view.bounds, inset: 24)
        frameView.frame = rect
        deckView.frame = frameView.bounds
    }

    func load(_ deck: Deck, address: URL) {
        _ = view
        isReady = false
        slide = 0
        failure = nil
        failureLabel.isHidden = true
        frameView.isHidden = false
        deckView.onFail = { [weak self] message in
            guard let self = self, !self.isReady else { return }
            self.failure = message
            self.failureLabel.stringValue = "덱을 불러오지 못했습니다.\n\(message)"
            self.failureLabel.isHidden = false
            self.frameView.isHidden = true
        }
        deckView.onReady = { [weak self] in
            guard let self = self else { return }
            self.deckView.evaluateJavaScript("window.__remarpPresenter && __remarpPresenter.stage(true)")
            self.deckView.show(slide: self.slide)
            self.isReady = true
            let queued = self.pending
            self.pending = []
            queued.forEach { $0() }
        }
        deckView.open(address)
    }

    func show(slide index: Int) {
        slide = index
        if isReady { deckView.show(slide: index) }
    }

    /// Run `work` once the deck has loaded (at once if it already has).
    func whenReady(_ work: @escaping () -> Void) {
        if isReady { work() } else { pending.append(work) }
    }
}

/// The window background behind the slide, in light and dark appearance.
final class StageBackground: NSView {
    var onLayout: (() -> Void)?
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor }
    override func layout() { super.layout(); onLayout?() }
}
