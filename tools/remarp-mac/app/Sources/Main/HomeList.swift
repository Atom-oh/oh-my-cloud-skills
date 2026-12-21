import AppKit

/// One row of a home list.
struct HomeRow: Equatable {
    let id: String
    let title: String
    let detail: String
    let badge: String
    var level = 0
    var group: HomeGroup?
    var expanded = false
    var deck: PublishDirectory.Deck?
    var epoch = 0

    /// What VoiceOver reads for the row.
    var spoken: String { [title, badge, detail, group == nil ? "" : (expanded ? "펼쳐짐" : "접힘")].filter { !$0.isEmpty }.joined(separator: ", ") }
}

/// One command of a home row: its context menu item and its VoiceOver action.
struct HomeCommand {
    let title: String
    var enabled = true
    let run: () -> Void
}

/// Carries a command's closure in a menu item.
private final class HomeCommandBox: NSObject {
    let run: () -> Void
    init(_ run: @escaping () -> Void) { self.run = run }
}

/// A home table: Return or Enter opens the selected row, as a double click does.
final class HomeTable: NSTableView {
    var onActivate: ((Int) -> Void)?
    var onHeadingClick: ((Int) -> Bool)?

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let row = self.row(at: point)
        if row >= 0, let cell = view(atColumn: 0, row: row, makeIfNecessary: false) as? HomeRowCell,
           let disclosureEnd = cell.disclosureEnd {
            window?.makeFirstResponder(self)
            if let onHeadingClick {
                // Gallery headings are disclosure controls. Selecting one would
                // invalidate the preview and its pending phone or presentation.
                if event.clickCount == 1 { _ = onHeadingClick(row) }
            } else if cell.convert(point, from: self).x <= disclosureEnd {
                if event.clickCount == 1 { onActivate?(row) }
            } else {
                selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                if event.clickCount == 2 { onActivate?(row) }
            }
            return
        }
        super.mouseDown(with: event)
    }

    var onDisclosure: ((Int, Bool) -> Bool)?
    var onMove: (() -> Bool)?
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, event.charactersIgnoringModifiers?.lowercased() == "m",
           event.modifierFlags.intersection([.command, .control, .option, .shift]) == [.command, .shift],
           onMove?() == true { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if [123, 124].contains(event.keyCode), selectedRow >= 0,
           event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
           onDisclosure?(selectedRow, event.keyCode == 124) == true { return }
        if [36, 76].contains(event.keyCode), selectedRow >= 0,
           event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty {
            onActivate?(selectedRow)
            return
        }
        super.keyDown(with: event)
    }
}

/// Keep both selections legible. Only the focused list gets a strong leading marker.
final class HomeRowView: NSTableRowView {
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }

    override var isSelected: Bool {
        didSet {
            // AppKit sets selection before installing any columns, including during reuse.
            for case let cell as HomeRowCell in subviews {
                cell.recolor(selected: isSelected)
            }
        }
    }

    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        (subview as? HomeRowCell)?.recolor(selected: isSelected)
    }

    override func drawSelection(in dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 2, dy: 1)
        let path = NSBezierPath(roundedRect: rect, xRadius: HomeTheme.radiusInner, yRadius: HomeTheme.radiusInner)
        HomeTheme.selection.setFill()
        path.fill()
        (isEmphasized ? HomeTheme.accent : HomeTheme.selectionBorder).setStroke()
        path.stroke()
        if isEmphasized {
            let marker = NSRect(x: rect.minX + 1, y: rect.minY + 5, width: 3, height: rect.height - 10)
            HomeTheme.accent.setFill()
            NSBezierPath(roundedRect: marker, xRadius: 1.5, yRadius: 1.5).fill()
        }
    }
}

final class HomeRowCell: NSTableCellView {
    let title = NSTextField(labelWithString: "")
    let detail = NSTextField(labelWithString: "")
    let badge = HomeBadge()
    private var indent: NSLayoutConstraint!
    private(set) var disclosureEnd: CGFloat?
    private lazy var countAlignment = badge.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -HomeTheme.space(2))

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = .init("homeRow")
        title.font = HomeTheme.bodyFont
        title.lineBreakMode = .byTruncatingTail
        detail.font = HomeTheme.captionFont
        detail.lineBreakMode = .byTruncatingMiddle
        for field in [title, detail] {
            field.setContentCompressionResistancePriority(.init(200), for: .horizontal)
        }
        textField = title
        let text = NSStackView(views: [title, detail])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 1
        let row = NSStackView(views: [text, badge])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = HomeTheme.space(2)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        indent = row.leadingAnchor.constraint(equalTo: leadingAnchor)
        NSLayoutConstraint.activate([
            indent,
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -HomeTheme.space(2)),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        recolor(selected: false)
    }
    required init?(coder: NSCoder) { fatalError("HomeRowCell is built in code") }

    func recolor(selected: Bool) {
        title.textColor = selected ? HomeTheme.selectionText : HomeTheme.textPrimary
        detail.textColor = HomeTheme.textSecondary
    }

    func show(_ row: HomeRow) {
        // A one-line heading has no detail field to size the text stack. Anchor the count
        // directly so reuse and indentation never change which side takes the extra space.
        countAlignment.isActive = row.group != nil
        indent.constant = HomeTheme.space(2) + CGFloat(row.level) * HomeTheme.space(3)
        disclosureEnd = row.group == nil ? nil : indent.constant + HomeTheme.space(3)
        let prefix = row.group == nil ? "" : (row.expanded ? "▾  " : "▸  ")
        title.stringValue = prefix + row.title
        detail.stringValue = row.detail
        detail.isHidden = row.detail.isEmpty
        badge.text.stringValue = row.badge
        badge.isHidden = row.badge.isEmpty
        setAccessibilityLabel(row.spoken)
        toolTip = row.detail.isEmpty ? row.title : row.title + "\n" + row.detail
    }
}

/// A list on the home: a table, or a message (empty, loading, signed out, failed) with an
/// optional button in its place.
@MainActor final class HomeList: NSView, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    let table = HomeTable()
    let scroll = NSScrollView()
    let message = HomeWrappingLabel(wrappingLabelWithString: "")
    let messageButton = NSButton(title: "", target: nil, action: nil)
    let spinner = NSProgressIndicator()
    private let messageBox = NSStackView()
    /// The shown message's width: the list's, less its insets, at most 360 points.
    private lazy var messageWidth = message.widthAnchor.constraint(equalToConstant: 0)
    private(set) var rows: [HomeRow] = []
    private var messageAction: (() -> Void)?
    private var quiet = false

    var onSelect: ((HomeRow?) -> Void)?
    var onActivate: ((HomeRow) -> Void)?
    /// The commands of a row, for its context menu (a secondary click selects the row first, as
    /// in the Finder) and its VoiceOver actions (VO-Command-Space).
    var commands: ((HomeRow) -> [HomeCommand])?
    /// The menu a secondary click on a row shows; filled when it opens.
    let rowMenu = NSMenu(title: "항목")

    init(label: String) {
        super.init(frame: .zero)
        let column = NSTableColumn(identifier: .init("row"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.rowHeight = 42
        table.intercellSpacing = NSSize(width: 0, height: 2)
        table.backgroundColor = HomeTheme.surface
        table.usesAlternatingRowBackgroundColors = false
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.allowsEmptySelection = true
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(doubleClicked)
        table.onActivate = { [weak self] index in self?.activate(index) }
        table.setAccessibilityLabel(label)
        rowMenu.delegate = self
        rowMenu.autoenablesItems = false
        table.menu = rowMenu
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        scroll.backgroundColor = HomeTheme.surface
        scroll.borderType = .noBorder
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = HomeTheme.radiusElement
        scroll.layer?.borderWidth = 1
        scroll.layer?.borderColor = HomeTheme.borderEmphasized.cgColor
        message.font = HomeTheme.bodyFont
        message.textColor = HomeTheme.textSecondary
        message.alignment = .center
        messageButton.bezelStyle = .rounded
        messageButton.controlSize = .large
        messageButton.target = self
        messageButton.action = #selector(runMessageAction)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        ([spinner, message, messageButton] as [NSView]).forEach(messageBox.addArrangedSubview)
        messageBox.orientation = .vertical
        messageBox.alignment = .centerX
        messageBox.spacing = HomeTheme.space(3)
        messageBox.isHidden = true
        for view in [scroll, messageBox] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        // A wrapping label has no width of its own (it would narrow to a column of single
        // characters): while shown, it takes the width the list has, up to 360 points (`layout`).
        // That width comes from the list and is weaker than the window's size (500), and a hidden
        // message has none, so the message never sizes the list, the home or the window.
        // Its own single-line width is no demand at all: below the fitting-size priority (50).
        messageWidth.priority = .init(300)
        message.setContentCompressionResistancePriority(.init(49), for: .horizontal)
        NSLayoutConstraint.activate([
            message.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -2 * HomeTheme.space(4)),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            messageBox.centerXAnchor.constraint(equalTo: centerXAnchor),
            messageBox.centerYAnchor.constraint(equalTo: centerYAnchor),
            messageBox.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: HomeTheme.space(4)),
            messageBox.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -HomeTheme.space(4)),
            message.widthAnchor.constraint(lessThanOrEqualToConstant: 360),
            heightAnchor.constraint(greaterThanOrEqualToConstant: 132),
        ])
        setContentHuggingPriority(.init(1), for: .vertical)
    }
    required init?(coder: NSCoder) { fatalError("HomeList is built in code") }

    // Hidden with the home (a deck is open): the message asks for no width.
    override func viewDidHide() {
        super.viewDidHide()
        messageWidth.isActive = false
    }
    override func viewDidUnhide() {
        super.viewDidUnhide()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let width = max(0, min(360, bounds.width - 2 * HomeTheme.space(4)))
        var again = false
        if messageWidth.constant != width { messageWidth.constant = width; again = true }
        let shown = !messageBox.isHidden && !isHiddenOrHasHiddenAncestor
        if messageWidth.isActive != shown { messageWidth.isActive = shown; again = true }
        if again { super.layout() }
        if message.frame.width > 0, message.preferredMaxLayoutWidth != message.frame.width {
            message.preferredMaxLayoutWidth = message.frame.width
            super.layout()
        }
    }

    var selected: HomeRow? { rows.indices.contains(table.selectedRow) ? rows[table.selectedRow] : nil }

    /// What the list area shows instead of rows, if anything.
    var shownMessage: String? { messageBox.isHidden ? nil : message.stringValue }

    /// Replace the rows, keeping the selected row (by id) when it is still there.
    func set(_ next: [HomeRow]) {
        let kept = selected?.id
        quiet = true
        rows = next
        table.reloadData()
        if let kept, let index = rows.firstIndex(where: { $0.id == kept }) {
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        } else {
            table.deselectAll(nil)
        }
        quiet = false
        onSelect?(selected)
    }

    /// Show `text` over the list (rows hidden), with a spinner or one button; nil shows the rows.
    func showMessage(_ text: String?, spinning: Bool = false, error: Bool = false,
                     button: (title: String, action: () -> Void)? = nil) {
        let changed = text != shownMessage
        messageBox.isHidden = text == nil
        table.isHidden = text != nil
        needsLayout = true
        message.stringValue = text ?? ""
        message.textColor = error ? HomeTheme.textError : HomeTheme.textSecondary
        if spinning { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        messageButton.isHidden = button == nil
        messageButton.title = button?.title ?? ""
        messageAction = button?.action
        // A message for a home hidden behind a deck is not announced: nobody can see it yet.
        if changed, let text, window != nil, !isHiddenOrHasHiddenAncestor {
            NSAccessibility.post(element: self, notification: .announcementRequested,
                                 userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        }
    }

    @objc private func runMessageAction() { messageAction?() }

    private func activate(_ index: Int) {
        guard rows.indices.contains(index) else { return }
        onActivate?(rows[index])
    }

    @objc private func doubleClicked() {
        let index = table.clickedRow
        if rows.indices.contains(index), rows[index].group == nil { activate(index) }
    }

    private static let deckType = NSPasteboard.PasteboardType("studio.reactive.presenter.home-deck")
    private var drag: (token: String, row: HomeRow)?
    var canDrag: ((HomeRow) -> Bool)?
    var canDrop: ((HomeRow, HomeRow) -> Bool)?
    var onDrop: ((HomeRow, HomeRow) -> Void)?

    func enableDeckDrag() {
        table.registerForDraggedTypes([Self.deckType])
        table.setDraggingSourceOperationMask(.move, forLocal: true)
        table.setDraggingSourceOperationMask([], forLocal: false)
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard rows.indices.contains(row), canDrag?(rows[row]) == true else { return nil }
        let token = UUID().uuidString
        drag = (token, rows[row])
        let item = NSPasteboardItem()
        item.setString(token, forType: Self.deckType)
        return item
    }

    private func source(_ info: NSDraggingInfo, target: Int) -> HomeRow? {
        guard info.draggingSource as? NSTableView === table, let drag,
              info.draggingPasteboard.string(forType: Self.deckType) == drag.token,
              rows.indices.contains(target), rows.contains(drag.row),
              canDrop?(drag.row, rows[target]) == true else { return nil }
        return drag.row
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
        guard source(info, target: row) != nil else { return [] }
        tableView.setDropRow(row, dropOperation: .on)
        return .move
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {
        guard dropOperation == .on, let from = source(info, target: row) else { return false }
        drag = nil
        onDrop?(from, rows[row])
        return true
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession,
                   endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        drag = nil
    }

    /// The row a context menu is for: the clicked row, which becomes the selection, else the
    /// selected row (the menu opened from the keyboard).
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        var index = table.clickedRow
        if rows.indices.contains(index) {
            if table.selectedRow != index { table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false) }
        } else {
            index = table.selectedRow
        }
        guard rows.indices.contains(index), let commands else { return }
        for command in commands(rows[index]) {
            let item = NSMenuItem(title: command.title, action: #selector(runCommand(_:)), keyEquivalent: "")
            item.target = self
            item.isEnabled = command.enabled
            item.representedObject = HomeCommandBox(command.run)
            menu.addItem(item)
        }
    }

    /// The titles the context menu of `row` lists, enabled or not (for the checks).
    func menuTitles(for row: HomeRow) -> [(title: String, enabled: Bool)] {
        (commands?(row) ?? []).map { ($0.title, $0.enabled) }
    }

    @objc private func runCommand(_ item: NSMenuItem) { (item.representedObject as? HomeCommandBox)?.run() }

    /// Refresh the rows' VoiceOver actions after the commands' state changed (busy, signed in).
    func refreshCommands() {
        table.enumerateAvailableRowViews { _, row in
            if let cell = self.table.view(atColumn: 0, row: row, makeIfNecessary: false) as? HomeRowCell { self.describe(cell, row) }
        }
    }

    private func describe(_ cell: HomeRowCell, _ row: Int) {
        guard rows.indices.contains(row) else { return }
        let actions = (commands?(rows[row]) ?? []).filter(\.enabled).map { command in
            NSAccessibilityCustomAction(name: command.title) { command.run(); return true }
        }
        cell.setAccessibilityCustomActions(actions)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = tableView.makeView(withIdentifier: .init("homeRow"), owner: self) as? HomeRowCell ?? HomeRowCell()
        if rows.indices.contains(row) { cell.show(rows[row]) }
        describe(cell, row)
        return cell
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { HomeRowView() }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if !quiet { onSelect?(selected) }
    }
}
