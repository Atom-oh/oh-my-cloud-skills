import AppKit

/// The slide on a neutral stage, kept at 16:9 with a soft shadow; deck chrome hidden.
@MainActor final class StageViewController: NSViewController {
    let deckView = DeckView(presenting: true, editing: true)
    private let frameView = NSView()
    /// Over the deck while the inspector edits it: clicks pick text instead of reaching the page.
    let pickOverlay = PickOverlay()
    private(set) var isReady = false
    private(set) var generation: String?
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
        pickOverlay.isHidden = true
        pickOverlay.deck = deckView
        frameView.addSubview(pickOverlay)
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
        pickOverlay.frame = frameView.bounds
    }

    func load(_ deck: Deck, address: URL) {
        _ = view
        isReady = false
        slide = 0
        generation = deck.generation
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

    /// The home replaced the deck: stop its page (timers, media) and show nothing. Work queued
    /// for the closed deck's page is dropped, so it never runs against the next deck.
    func unload() {
        _ = view
        isReady = false
        pending = []
        generation = nil
        slide = 0
        failure = nil
        failureLabel.isHidden = true
        deckView.onReady = nil
        deckView.onFail = nil
        deckView.stopLoading()
        if let blank = URL(string: "about:blank") { deckView.load(URLRequest(url: blank)) }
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

/// Takes the stage's clicks while the inspector is open, and marks the selected text with a
/// native outline. The deck's page is not changed, so the mark is never in a save or a
/// presentation. Scrolling still reaches the page.
final class PickOverlay: NSView {
    weak var deck: NSView?
    /// A click at a point in the deck view's coordinates (CSS pixels from its top left).
    var onPick: ((NSPoint) -> Void)?
    /// The page scrolled under the mark.
    var onScroll: (() -> Void)?
    /// The selected text's boxes, one per line, in the deck view's coordinates; nil hides the mark.
    var mark: [NSRect]? { didSet { needsDisplay = true } }
    /// A mark for text that cannot be edited here: drawn dashed, so it differs by more than colour.
    var markIsMuted = false { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { isHidden ? nil : super.hitTest(point) }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func mouseDown(with event: NSEvent) {
        onPick?(convert(event.locationInWindow, from: nil))
    }
    override func scrollWheel(with event: NSEvent) {
        deck?.scrollWheel(with: event)
        onScroll?()
    }
    override func draw(_ dirtyRect: NSRect) {
        guard let mark = mark, !mark.isEmpty else { return }
        for line in mark {
            let box = NSBezierPath(roundedRect: line.insetBy(dx: -4, dy: -2), xRadius: 4, yRadius: 4)
            if markIsMuted {
                // Fixed two-tone dashes (dark over a light halo), visible on light and dark slides
                // whatever the app's appearance.
                NSColor(white: 0.5, alpha: 0.12).setFill()
                box.fill()
                NSColor(white: 1, alpha: 0.9).setStroke()
                box.lineWidth = 4
                box.stroke()
                NSColor(white: 0.1, alpha: 1).setStroke()
                box.lineWidth = 2
                box.setLineDash([5, 3], count: 2, phase: 0)
                box.stroke()
            } else {
                NSColor.controlAccentColor.withAlphaComponent(0.12).setFill()
                box.fill()
                NSColor.controlAccentColor.setStroke()
                box.lineWidth = 2
                box.stroke()
            }
        }
    }
}
