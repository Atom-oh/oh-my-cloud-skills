import AppKit
import SwiftUI

/// AppKit owns the native row selection for pointer, keyboard and accessibility actions.
/// Resolve every change synchronously before SwiftUI can enable confirmation.
@MainActor struct PublishDeckList: NSViewControllerRepresentable {
    @Binding var selection: PublishSelection

    func makeNSViewController(context: Context) -> PublishDeckTable { PublishDeckTable() }

    func updateNSViewController(_ controller: PublishDeckTable, context: Context) {
        controller.display($selection)
    }
}

@MainActor final class PublishDeckTable: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    let table = PublishTableView()
    private var rows: [PublishDirectory.Deck] = []
    private var selection: Binding<PublishSelection>?
    private var syncing = false

    override func loadView() {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 520, height: 160))
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        table.frame = scroll.contentView.bounds
        table.autoresizingMask = [.width]
        table.headerView = nil
        table.style = .inset
        table.rowHeight = 46
        table.focusRingType = .exterior
        table.canChoose = { [weak self] index in
            guard let self, self.rows.indices.contains(index) else { return false }
            return self.rows[index].available
        }
        table.allowsEmptySelection = true
        table.allowsMultipleSelection = false
        table.setAccessibilityLabel("기존 덱 갱신")
        let column = NSTableColumn(identifier: .init("deck"))
        column.width = scroll.contentView.bounds.width
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        scroll.documentView = table
        view = scroll
    }

    func display(_ binding: Binding<PublishSelection>) {
        _ = view
        selection = binding
        let state = binding.wrappedValue
        syncing = true
        defer { syncing = false }
        let enabled = state.canChooseDeck
        if state.decks != rows || table.isEnabled != enabled {
            table.isEnabled = enabled
            rows = state.decks
            table.reloadData()
        }
        let index = state.update.flatMap { rows.firstIndex(of: $0) }
        if let index {
            if table.selectedRow != index {
                table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
                table.scrollRowToVisible(index)
            }
        } else {
            table.deselectAll(nil)
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !syncing, let selection else { return }
        var state = selection.wrappedValue
        let index = table.selectedRow
        let deck = table.numberOfSelectedRows == 1 && rows.indices.contains(index) ? rows[index] : nil
        if !state.canChooseDeck || !table.isEnabled || (table.handlingUserInput && deck?.available != true) {
            display(selection)
            return
        }
        state.selectRow(deck)
        selection.wrappedValue = state
        if state.update == nil {
            syncing = true
            table.deselectAll(nil)
            syncing = false
        }
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        // AppKit asks this for AXSelectedRows as well. Rejecting a forced AX write
        // here silently leaves the previous target armed. Let didChange disarm it.
        table.isEnabled && (!table.handlingUserInput || table.canChoose(row))
    }

    func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
        guard table.isEnabled, table.canChoose(row) else { return nil }
        return rows[row].title
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = tableView.makeView(withIdentifier: PublishDeckCell.id, owner: self) as? PublishDeckCell ?? PublishDeckCell()
        cell.configure(rows[row], enabled: tableView.isEnabled)
        return cell
    }
}

@MainActor final class PublishTableView: NSTableView {
    var canChoose: (Int) -> Bool = { _ in false }
    private(set) var handlingUserInput = false

    override func mouseDown(with event: NSEvent) {
        let index = row(at: convert(event.locationInWindow, from: nil))
        guard isEnabled, canChoose(index) else { return }
        handlingUserInput = true
        defer { handlingUserInput = false }
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        guard isEnabled else {
            if event.keyCode == 48 || event.keyCode == 53 { super.keyDown(with: event) }
            return
        }
        handlingUserInput = true
        defer { handlingUserInput = false }
        guard event.keyCode == 125 || event.keyCode == 126 else {
            super.keyDown(with: event)
            return
        }
        // Deselecting an unavailable row resets selectedRow to -1. Skip such rows
        // before selecting so a keyboard user can move beyond them in either direction.
        let jump = !event.modifierFlags.intersection([.option, .command]).isEmpty
        let down = event.keyCode == 125
        let step = down != jump ? 1 : -1
        var index = selectedRow < 0 || jump ? (step > 0 ? 0 : numberOfRows - 1) : selectedRow + step
        while (0..<numberOfRows).contains(index) {
            if canChoose(index) {
                selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
                scrollRowToVisible(index)
                return
            }
            index += step
        }
    }
}

@MainActor final class PublishDeckCell: NSTableCellView {
    static let id = NSUserInterfaceItemIdentifier("publish-deck")
    let title = NSTextField(labelWithString: "")
    let slug = NSTextField(labelWithString: "")
    let status = NSTextField(labelWithString: "")
    private let icon = NSImageView()

    init() {
        super.init(frame: .zero)
        identifier = Self.id
        slug.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        status.alignment = .right
        addSubview(icon)
        icon.setAccessibilityElement(false)
        for field in [title, slug, status] {
            field.maximumNumberOfLines = 1
            field.lineBreakMode = field === title ? .byTruncatingTail : .byTruncatingMiddle
            field.setAccessibilityElement(false)
            addSubview(field)
        }
        setAccessibilityElement(true)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let width = bounds.width
        let stateWidth = min(150, width * 0.36)
        let textWidth = max(0, width - stateWidth - 48)
        let halfHeight = bounds.height / 2
        icon.frame = NSRect(x: 6, y: halfHeight - 9, width: 18, height: 18)
        title.frame = NSRect(x: 30, y: 2, width: textWidth, height: max(0, halfHeight - 2))
        slug.frame = NSRect(x: 30, y: halfHeight, width: textWidth, height: halfHeight)
        status.frame = NSRect(x: width - stateWidth - 6, y: max(0, halfHeight - 9), width: stateWidth, height: 18)
    }

    func configure(_ deck: PublishDirectory.Deck, enabled: Bool) {
        title.stringValue = deck.title
        slug.stringValue = deck.slug
        let selectable = enabled && deck.available
        let symbol = selectable ? "doc" : deck.takenDown == true ? "nosign" : "lock.fill"
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        icon.contentTintColor = .labelColor
        status.stringValue = !enabled ? "선택 불가" : deck.takenDown == true ? "게시 중단" :
            deck.editable == true ? (deck.unreleased == true ? "비공개 · " : "") + "현재 버전 \(deck.headRev)" : "읽기 전용"
        status.font = .systemFont(ofSize: 12, weight: selectable ? .regular : .semibold)
        setAccessibilityLabel("\(deck.title), \(deck.slug), \(status.stringValue)")
        setAccessibilityValue(status.stringValue)
        setAccessibilityEnabled(enabled && deck.available)
        toolTip = "\(deck.title)\n\(deck.slug) · \(status.stringValue)"
    }
}
