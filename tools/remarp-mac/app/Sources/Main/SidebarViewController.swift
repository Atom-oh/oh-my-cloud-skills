import AppKit

/// The slide list: numbered thumbnails, the current one ringed in the accent colour.
@MainActor final class SidebarViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    let table = NSTableView()
    let gallery = HomeGallery()
    private let scroll = NSScrollView()
    var onSelect: ((Int) -> Void)?
    private var titles: [String] = []
    private var images: [Int: NSImage] = [:]
    private var quiet = false
    private var rowWidth: CGFloat = 0

    override func loadView() {
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        table.style = .sourceList
        table.selectionHighlightStyle = .none // the accent ring marks the current slide
        table.headerView = nil
        table.backgroundColor = .clear
        table.intercellSpacing = NSSize(width: 0, height: 6)
        let column = NSTableColumn(identifier: .init("slide"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        scroll.documentView = table
        view = scroll
        // NSScrollView tiles its own clip view and scrollers. Resize the overlay explicitly
        // with the split item, independently of that private layout.
        scroll.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(resizeGallery(_:)),
                                               name: NSView.frameDidChangeNotification, object: scroll)
    }

    /// The empty sidebar shares Home's opaque surface. Slides use the system source list.
    func showHomeBackground(_ showingHome: Bool) {
        view.appearance = showingHome ? NSAppearance(named: .aqua) : nil
        // Keep the original slide scroll view as the split item. The home overlay has no
        // constraints in the split view and leaves the hierarchy completely while editing.
        gallery.isHidden = !showingHome
        scroll.hasVerticalScroller = !showingHome
        scroll.contentView.isHidden = showingHome
        if showingHome {
            if gallery.superview == nil { scroll.addSubview(gallery) }
            gallery.frame = scroll.bounds
        } else if gallery.superview != nil {
            gallery.removeFromSuperview()
            gallery.reset()
        }
        scroll.backgroundColor = showingHome ? HomeTheme.body : .controlBackgroundColor
        scroll.drawsBackground = showingHome
        table.backgroundColor = showingHome ? HomeTheme.body : .clear
    }

    @objc private func resizeGallery(_ notification: Notification) {
        if gallery.superview === scroll { gallery.frame = scroll.bounds }
    }

    func load(_ deck: Deck) {
        _ = view
        titles = deck.slides.map(\.title)
        images = [:]
        quiet = true
        table.reloadData()
        if !titles.isEmpty { table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false) }
        quiet = false
    }

    /// No deck: no rows.
    func clear() {
        _ = view
        titles = []
        images = [:]
        quiet = true
        table.reloadData()
        quiet = false
    }

    func setImage(_ image: NSImage, at index: Int) {
        guard titles.indices.contains(index) else { return }
        images[index] = image
        table.reloadData(forRowIndexes: IndexSet(integer: index), columnIndexes: IndexSet(integer: 0))
    }

    func image(at index: Int) -> NSImage? { images[index] }

    /// Move the selection without calling `onSelect`.
    func select(_ index: Int) {
        guard titles.indices.contains(index), table.selectedRow != index else { return }
        quiet = true
        table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        table.scrollRowToVisible(index)
        quiet = false
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        if abs(table.bounds.width - rowWidth) > 1 {
            rowWidth = table.bounds.width
            table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<titles.count))
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { titles.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        let width = max(tableView.bounds.width, 140) - ThumbCell.numberWidth - 26
        return (width * 9 / 16).rounded() + 8
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = tableView.makeView(withIdentifier: ThumbCell.id, owner: self) as? ThumbCell ?? ThumbCell()
        cell.configure(number: row + 1, title: titles[row], image: images[row], selected: tableView.selectedRow == row)
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let rows = IndexSet(integersIn: 0..<titles.count)
        table.reloadData(forRowIndexes: rows, columnIndexes: IndexSet(integer: 0))
        if !quiet, table.selectedRow >= 0 { onSelect?(table.selectedRow) }
    }
}

/// One sidebar row: the slide number and its thumbnail (or a placeholder).
final class ThumbCell: NSTableCellView {
    static let id = NSUserInterfaceItemIdentifier("thumb")
    static let numberWidth: CGFloat = 22
    private let number = NSTextField(labelWithString: "")
    private let thumb = NSImageView()

    init() {
        super.init(frame: .zero)
        identifier = Self.id
        number.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        number.textColor = .secondaryLabelColor
        number.alignment = .right
        thumb.imageScaling = .scaleProportionallyUpOrDown
        thumb.wantsLayer = true
        thumb.layer?.cornerRadius = 5
        thumb.layer?.masksToBounds = true
        for view in [number, thumb] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            number.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            number.widthAnchor.constraint(equalToConstant: Self.numberWidth),
            number.topAnchor.constraint(equalTo: thumb.topAnchor, constant: 2),
            thumb.leadingAnchor.constraint(equalTo: number.trailingAnchor, constant: 8),
            thumb.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            thumb.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            thumb.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
        ])
    }
    required init?(coder: NSCoder) { fatalError("ThumbCell is built in code") }

    func configure(number value: Int, title: String, image: NSImage?, selected: Bool) {
        number.stringValue = "\(value)"
        thumb.image = image
        thumb.toolTip = title
        thumb.layer?.backgroundColor = image == nil ? NSColor.quaternaryLabelColor.cgColor : NSColor.black.cgColor
        thumb.layer?.borderWidth = selected ? 3 : 1
        thumb.layer?.borderColor = (selected ? NSColor.controlAccentColor : NSColor.separatorColor).cgColor
        number.textColor = selected ? .controlAccentColor : .secondaryLabelColor
    }
}
