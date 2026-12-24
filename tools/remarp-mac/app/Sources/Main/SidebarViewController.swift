import AppKit

/// The slide list: numbered thumbnails, the current one ringed in the accent colour and hidden
/// ones faded. A right click on a slide offers to hide it or show it again.
@MainActor final class SidebarViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    let table = NSTableView()
    let gallery = HomeGallery()
    private let scroll = NSScrollView()
    var onSelect: ((Int) -> Void)?
    /// Hide or show slide `index`; `canHide` says whether that is possible now.
    var onToggleHidden: ((Int) -> Void)?
    var canHide: ((Int) -> Bool)?
    private var titles: [String] = []
    private var hidden: [Bool] = []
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
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        table.menu = menu
        scroll.documentView = table
        view = scroll
    }

    func load(_ deck: Deck) {
        _ = view
        titles = deck.slides.map(\.title)
        hidden = deck.slides.map(\.hidden)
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
        hidden = []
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

    /// The menu's command for a slide, as PowerPoint names it.
    static func hideTitle(_ hidden: Bool) -> String { hidden ? "슬라이드 숨기기 취소" : "슬라이드 숨기기" }

    /// The menu of the slide under the pointer, or of the selected one when it was opened by key.
    func menuNeedsUpdate(_ menu: NSMenu) { fill(menu, for: table.clickedRow >= 0 ? table.clickedRow : table.selectedRow) }

    func fill(_ menu: NSMenu, for row: Int) {
        menu.removeAllItems()
        guard hidden.indices.contains(row) else { return }
        let item = NSMenuItem(title: Self.hideTitle(hidden[row]), action: #selector(toggleHidden(_:)), keyEquivalent: "")
        item.target = self
        item.tag = row
        item.isEnabled = canHide?(row) == true
        menu.addItem(item)
    }

    @objc private func toggleHidden(_ sender: NSMenuItem) { onToggleHidden?(sender.tag) }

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
        cell.configure(number: row + 1, title: titles[row], image: images[row], selected: tableView.selectedRow == row,
                       hidden: hidden[row])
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
    /// Fades a hidden slide's thumbnail under the ring, so the current slide stays marked.
    private let veil = NSView()
    private let slash = NSImageView()
    /// How the row shows its slide as hidden.
    var isShownHidden: Bool { !veil.isHidden && !slash.isHidden }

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
        veil.wantsLayer = true
        veil.isHidden = true
        slash.image = NSImage(systemSymbolName: "eye.slash", accessibilityDescription: "숨김")
        slash.contentTintColor = .secondaryLabelColor
        slash.isHidden = true
        for view in [number, thumb, slash] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        veil.translatesAutoresizingMaskIntoConstraints = false
        thumb.addSubview(veil)
        NSLayoutConstraint.activate([
            number.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            number.widthAnchor.constraint(equalToConstant: Self.numberWidth),
            number.topAnchor.constraint(equalTo: thumb.topAnchor, constant: 2),
            thumb.leadingAnchor.constraint(equalTo: number.trailingAnchor, constant: 8),
            thumb.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            thumb.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            thumb.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            slash.trailingAnchor.constraint(equalTo: number.trailingAnchor),
            slash.topAnchor.constraint(equalTo: number.bottomAnchor, constant: 3),
            slash.widthAnchor.constraint(equalToConstant: 16),
            slash.heightAnchor.constraint(equalToConstant: 14),
            veil.leadingAnchor.constraint(equalTo: thumb.leadingAnchor),
            veil.trailingAnchor.constraint(equalTo: thumb.trailingAnchor),
            veil.topAnchor.constraint(equalTo: thumb.topAnchor),
            veil.bottomAnchor.constraint(equalTo: thumb.bottomAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError("ThumbCell is built in code") }

    func configure(number value: Int, title: String, image: NSImage?, selected: Bool, hidden: Bool) {
        number.stringValue = "\(value)"
        thumb.image = image
        thumb.toolTip = hidden ? title + " (숨김: 발표에서 건너뜀)" : title
        thumb.setAccessibilityLabel(hidden ? title + ", 숨김" : title)
        veil.isHidden = !hidden
        slash.isHidden = !hidden
        veil.layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.6).cgColor
        thumb.layer?.backgroundColor = image == nil ? NSColor.quaternaryLabelColor.cgColor : NSColor.black.cgColor
        thumb.layer?.borderWidth = selected ? 3 : 1
        thumb.layer?.borderColor = (selected ? NSColor.controlAccentColor : NSColor.separatorColor).cgColor
        number.textColor = selected ? .controlAccentColor : .secondaryLabelColor
    }
}
