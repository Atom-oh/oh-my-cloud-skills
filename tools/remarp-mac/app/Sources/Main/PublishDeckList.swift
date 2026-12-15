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
    let table = NSTableView()
    private var rows: [PublishDirectory.Deck] = []
    private var selection: Binding<PublishSelection>?
    private var syncing = false

    override func loadView() {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 520, height: 160))
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        table.headerView = nil
        table.style = .inset
        table.rowHeight = 40
        table.allowsEmptySelection = true
        table.allowsMultipleSelection = false
        table.setAccessibilityLabel("기존 덱 갱신")
        let column = NSTableColumn(identifier: .init("deck"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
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
        table.isEnabled = state.directory?.canPublish == true &&
            (state.folder == .everyone || state.directory?.customerFailure == nil)
        if state.decks != rows {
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
        state.selectRow(deck)
        selection.wrappedValue = state
        if state.update == nil {
            syncing = true
            table.deselectAll(nil)
            syncing = false
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let deck = rows[row]
        let status = deck.takenDown == true ? "게시 중단" : deck.editable == true ? "현재 버전 \(deck.headRev)" : "읽기 전용"
        let title = NSTextField(labelWithString: deck.title)
        title.lineBreakMode = .byTruncatingTail
        title.maximumNumberOfLines = 1
        let slug = NSTextField(labelWithString: deck.slug)
        slug.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        slug.lineBreakMode = .byTruncatingMiddle
        let labels = NSStackView(views: [title, slug])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 1
        let state = NSTextField(labelWithString: status)
        state.setContentCompressionResistancePriority(.required, for: .horizontal)
        let cell = NSStackView(views: [labels, NSView(), state])
        cell.setAccessibilityElement(true)
        cell.setAccessibilityLabel("\(deck.title), \(deck.slug), \(status)")
        cell.setAccessibilityValue(status)
        return cell
    }
}
