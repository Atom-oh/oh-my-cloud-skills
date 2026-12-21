import AppKit

extension ImportController {
    /// 이름 변경… of a working copy: the open deck (`id` nil, 파일 ▸ 이름 변경…) or a recent one
    /// from the home. Only the copy's name changes (core `rename`, under the copy's lock): the
    /// original file keeps its name, place and bytes; edits, the generation and the published state
    /// stay. The open deck takes the new name without being shown again, so unsaved edits and a
    /// note being typed stay where they are. An address (`url:`) is never renamed.
    @discardableResult
    func rename(copy id: String?) async -> Bool {
        guard isIdle else { NSSound.beep(); return false }
        let current: (id: String, title: String, sourceTitle: String, origin: String)
        if let id {
            guard !id.hasPrefix("url:"), main.deck == nil,
                  let item = main.home.recents.items.first(where: { $0.id == id }) else { NSSound.beep(); return false }
            current = (id, item.title, item.sourceTitle, item.origin)
        } else {
            guard let deck = main.deck, main.canRenameDeck else { NSSound.beep(); return false }
            // A save already running finishes first, so the name goes onto the copy it wrote.
            await main.waitForSaves()
            guard let open = main.deck, open.id == deck.id, isIdle, main.canRenameDeck else { return false }
            current = (open.id, open.title, open.sourceTitle, open.origin)
        }
        guard let name = Dialogs.rename("작업본 이름 변경",
                                        WorkingCopyName.explanation(sourceTitle: current.sourceTitle, origin: current.origin),
                                        current: current.title, problem: WorkingCopyName.problem,
                                        normalize: WorkingCopyName.normalized) else { return false }
        // The dialog is modal, but a launch restore or a drop can still open a deck meanwhile.
        if id != nil {
            guard isIdle, main.deck == nil, main.canReadCopy(current.origin) else { return false }
        } else {
            guard isIdle, main.deck?.id == current.id, main.canRenameDeck else { return false }
        }
        do {
            let renamed = try await main.store.rename(id: current.id, to: name)
            if main.deck?.id == renamed.id { main.retitle(renamed) }
            await refreshRecent()
            return true
        } catch {
            Dialogs.alert("이름을 바꾸지 못했습니다", error.localizedDescription, style: .warning)
            await refreshRecent()
            return false
        }
    }

    /// 내 발표자료: the home's server card instead of a separate chooser. An open deck is saved
    /// and closed first, as 홈으로 does (refused while presenting, saving or using the platform);
    /// on the home the list is read again unless a request is already running, and gets the focus.
    /// True when the home now shows the card (the caller then signs in if needed).
    @discardableResult
    func showMyDecks() async -> Bool {
        if main.deck != nil {
            guard await goHome() else { return false }
        } else if main.serverList.account != nil, !main.serverList.refreshing {
            main.serverList.load()
        }
        guard main.deck == nil, main.isShowingEmptyState else { return false }
        main.home.focusServerList()
        return true
    }
}
