import AppKit

/// Opens decks into the main window: the import panel, recent working copies and the last deck
/// at launch. It also keeps the sidebar thumbnails and the recent menus current.
@MainActor final class ImportController {
    let main: MainWindowController
    let downloadSupport: URL
    let renderer = ThumbnailRenderer()
    private var thumbnails: ThumbnailJob?
    /// A URL check is running; editing is locked and another open waits for it.
    private(set) var isChecking = false
    /// A reload is rebuilding the current deck; editing is locked and opening another deck waits.
    private(set) var isReloading = false
    /// A file or working copy is being imported or opened; editing is locked meanwhile, so
    /// nothing typed during the core call is lost when the new deck replaces the old one.
    private(set) var isOpening = false
    /// No URL check, reload or open is running, so another deck may open now.
    var isIdle: Bool { !main.presentingPublication && !isChecking && !isReloading && !isOpening }

    /// Hold the open reservation and lock the inspector and the notes pane while `work` runs.
    private func reserving(_ work: () async -> Void) async {
        isOpening = true
        let wasBusy = main.inspector.busy
        main.inspector.busy = true
        main.home.setBusy(true)
        let notes = main.notesPane.box.editButton, couldEdit = notes.isEnabled
        notes.isEnabled = false
        defer { isOpening = false; main.inspector.busy = wasBusy; notes.isEnabled = couldEdit; main.home.setBusy(false) }
        await work()
    }

    init(main: MainWindowController,
         downloadSupport: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]) {
        self.main = main
        self.downloadSupport = downloadSupport
        main.home.draftRoot = WebDraft.root(in: downloadSupport)
        main.onImport = { [weak self] in Task { await self?.runImportPanel() } }
        main.onImportFolder = { [weak self] in Task { await self?.runImportPanel(folders: true) } }
        main.onHome = { [weak self] in Task { await self?.goHome() } }
        main.onRecent = { [weak self] id in Task { await self?.openRecent(id: id) } }
        main.onOpenURL = { [weak self] in Task { await self?.runURLPanel() } }
        main.onRebuild = { [weak self] in Task { await self?.rebuild() } }
        main.onReload = { [weak self] in Task { await self?.reload() } }
        (main.window as? MainWindow)?.dropHandler = { [weak self] urls in
            guard let self = self, let target = Self.dropTarget(urls) else { return false }
            Task { target.isFileURL ? await self.openFile(target) : await self.openURL(target) }
            return true
        }
        main.onSaved = { [weak self] deck in Task { await self?.saved(deck) } }
        main.onRenameCopy = { [weak self] id in Task { await self?.rename(copy: id) } }
        main.onNoteSize = { [weak main] size in
            Settings.noteSize = size
            main?.notesPane.resize()
        }
    }

    /// The import panel; `folders` (the home's 폴더 가져오기…) offers folders only.
    func runImportPanel(folders: Bool = false) async {
        guard isIdle, await main.saveBeforeLeaving() else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = !folders
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = folders ? "블록 프로젝트 폴더나 HTML 덱 폴더를 선택하세요."
            : "Markdown, HTML, PDF, PPTX 또는 블록 프로젝트 폴더를 선택하세요."
        panel.prompt = folders ? "폴더 가져오기" : "가져오기"
        guard let window = main.window else { return }
        let response = await panel.beginSheetModal(for: window)
        guard response == .OK, let url = panel.url else { return }
        await open(url)
    }

    /// What a drop opens: the first deck file (.html, .htm, .md) or folder, or an http(s) link.
    static func dropTarget(_ urls: [URL]) -> URL? {
        urls.first { url in
            if url.isFileURL {
                var folder: ObjCBool = false
                if FileManager.default.fileExists(atPath: url.path, isDirectory: &folder), folder.boolValue { return true }
                return ["html", "htm", "md", "pdf", "pptx"].contains(url.pathExtension.lowercased())
                    || (url.hasDirectoryPath && !FileManager.default.fileExists(atPath: url.path))
            }
            return ["https", "http"].contains(url.scheme?.lowercased() ?? "")
        }
    }

    /// A dropped file or folder: save pending edits first, then import it.
    func openFile(_ url: URL) async {
        guard isIdle, await main.saveBeforeLeaving() else { return }
        await open(url)
    }

    @discardableResult
    func open(_ url: URL, reuseWorkingCopy: Bool = false, initialNotes: String? = nil, canDisplay: () -> Bool = { true }) async -> Bool {
        guard isIdle, canDisplay() else { return false }
        var opened = false
        var notice: String?
        var openedEditable = false
        await reserving {
            do {
                let deck: Deck
                if reuseWorkingCopy {
                    // The verified source path includes server, account, audience, revision and
                    // snapshot slot. Older clients could create several copies of the same source.
                    // Use the importer's canonical spelling. Foundation can shorten
                    // /private/var to /var on macOS, breaking raw origin equality.
                    guard let origin = try await CoreBridge.call("canonical_origin", ["path": url.path]) as? String,
                          canDisplay() else { return }
                    let copies = try await main.store.recent().filter { $0.origin == origin }
                    guard canDisplay() else { return }
                    if let latest = copies.first {
                        guard copies.count == 1 || Dialogs.alert("같은 게시본의 작업본이 여러 개 있습니다",
                            "가장 최근 작업본 ‘\(latest.title)’을 열까요? 다른 작업본은 최근 항목에서 열 수 있습니다.",
                            ok: "열기", cancel: "취소"), canDisplay() else { return }
                        deck = try await main.store.open(id: latest.id)
                        guard deck.origin == origin else { throw DeckStoreError.conflict }
                    } else {
                        deck = try await main.store.importDeck(at: url)
                        if let initialNotes {
                            guard canDisplay(), main.canReadCopy(deck.origin) else {
                                try? await main.store.delete(id: deck.id)
                                return
                            }
                            NoteOverrides.set(initialNotes, for: deck, at: 0)
                        }
                    }
                } else if DocumentImport.supports(url) {
                    deck = try await DocumentImport.convert(url)
                } else {
                    deck = try await main.store.importDeck(at: url)
                }
                guard canDisplay(), main.canReadCopy(deck.origin) else {
                    // The core has committed a working copy while the window changed.
                    await refreshRecent()
                    return
                }
                await display(deck)
                opened = true
                notice = deck.notice
                openedEditable = deck.editable
            } catch {
                Dialogs.alert("가져오지 못했습니다", error.localizedDescription, style: .warning)
            }
        }
        if let notice = notice { Dialogs.alert(openedEditable ? "가져오기 안내" : "발표 전용으로 열었습니다", notice) }
        return opened
    }

    /// Read the deck again from where it came from and reopen it at the current slide: the
    /// original file or folder for a working copy, the page itself for a URL deck. Edits made in
    /// the app since the import are replaced, so the presenter confirms that first.
    func reload() async {
        guard main.deck != nil, isIdle else { return }
        if let remote = main.deck?.remote {
            await openURL(remote, slide: main.position)
            return
        }
        // Held from here on, so a second reload or another open waits while saves finish.
        isReloading = true
        defer { isReloading = false }
        // A save still running decides whether the copy has edits: wait for it, then read the deck.
        await main.waitForSaves()
        guard let deck = main.deck else { return }
        let slide = main.position
        guard !deck.origin.isEmpty else {
            // A converted document keeps no link to the PPTX or PDF, which it never writes to; a
            // copy fetched from a web address is not fetched again over the edits made here.
            let why = deck.source.map { "웹 주소(\($0.url.absoluteString))에서 가져온 작업본은 원본을 다시 받지 않습니다." }
                ?? (deck.isDocumentHTML ? "PPTX·PDF에서 가져온 작업본은 원본 문서를 다시 읽지 않습니다." : "이 초안에는 연결된 원본이 없습니다.")
            Dialogs.alert("새로고침할 수 없습니다", why + " 새 작업본을 만들려면 원본 파일이나 URL을 다시 가져오세요.", style: .warning)
            return
        }
        if deck.edited || main.hasUnsavedEdits {
            let go = Dialogs.alert("앱에서 고친 내용이 사라집니다",
                                   "원본(\((deck.origin as NSString).lastPathComponent))을 다시 읽으면 이 앱에서 저장하거나 입력한 수정이 원본 내용으로 바뀝니다. 계속할까요?",
                                   ok: "새로고침", cancel: "취소", style: .warning)
            guard go else { return }
        }
        // Lock the inspector for the rebuild; note saves made meanwhile wait for `main.reloading`.
        main.inspector.busy = true
        main.setActivity("원본 다시 읽는 중…")
        let work = Task { @MainActor in
            // Cleared by the task itself, so a note save waiting on it never sees a finished reload.
            defer { self.main.reloading = nil }
            do {
                let fresh = try await self.main.store.reload(id: deck.id)
                // The user chose to replace the app's edits, so pending presenter notes go too;
                // a reload that fails replaced nothing and keeps them.
                self.main.dropPendingNotes()
                // Show it only if the window still shows the deck that was reloaded.
                guard self.main.deck?.id == deck.id else { return }
                await self.display(fresh, slide: slide)
            } catch {
                Dialogs.alert("새로고침하지 못했습니다", error.localizedDescription, style: .warning)
            }
        }
        main.reloading = work
        await work.value
        main.inspector.busy = false
        main.setActivity(nil)
    }

    /// Ask for a deck URL (prefilled from the clipboard when it holds one) and open it.
    func runURLPanel() async {
        guard !main.presentingPublication else { return }
        let clip = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let prefill = clip.hasPrefix("https://") || clip.hasPrefix("http://") ? clip : ""
        guard let input = Dialogs.fields("URL 열기", "HTML 발표 주소 또는 PDF·PPTX 파일 주소를 넣으세요.",
                                         [("주소", prefill, false)], ok: "확인 후 열기"),
              let url = URL(string: input[0].trimmingCharacters(in: .whitespacesAndNewlines)), url.scheme != nil else { return }
        await openURL(url)
    }

    /// Check a deck URL, show what the check found, and present it live if it passes.
    func openURL(_ url: URL, slide: Int = 0) async {
        guard !main.presentingPublication, !isChecking, !isOpening, await main.saveBeforeLeaving() else { return }
        // A reload of a URL deck comes here itself; any other open waits for a running reload.
        // An import or open that began during the save above also wins.
        guard !main.presentingPublication, !isChecking, !isOpening, !isReloading || main.deck?.remote == url else { return }
        if DocumentImport.supports(url), URLInspector.allowed(url) {
            await open(url)
            return
        }
        isChecking = true
        main.inspector.busy = true
        main.home.setBusy(true)
        main.setActivity("\(url.host ?? "URL") 확인 중…")
        let found = await URLInspector.inspect(url)
        isChecking = false
        main.inspector.busy = false
        main.home.setBusy(false)
        main.setActivity(nil)
        guard let deck = found.deck, found.errors.isEmpty else {
            Dialogs.alert("URL을 열 수 없습니다", (found.errors + found.info).joined(separator: "\n"), style: .warning)
            return
        }
        if !found.warnings.isEmpty {
            var lines: [String] = Array(found.warnings.prefix(8))
            if found.warnings.count > 8 { lines.append("… 외 \(found.warnings.count - 8)개") }
            lines += [""] + found.info + ["", "그래도 열까요?"]
            let go = Dialogs.alert("확인할 점 \(found.warnings.count)개", lines.joined(separator: "\n"),
                                   ok: "그래도 열기", cancel: "취소", style: .warning)
            guard go else { return }
        }
        Settings.addRecentURL(deck.remote ?? url, title: deck.title)
        await display(deck, slide: slide)
    }

    /// The copyright notice of a copy made from someone else's page.
    static let ownershipNotice = "다른 사람의 자료일 수 있습니다. 저작권과 공유 범위를 확인하고, 게시할 때는 원작자 표기와 허락을 받으세요."
    /// What a Markdown draft keeps of a page, and what it loses.
    static let markdownLoss = "텍스트와 이미지만 새 Markdown 초안에 복사합니다. 원본의 테마, 레이아웃, 애니메이션은 사라집니다."
    static let keepDesign = "원본 디자인 그대로 편집 (권장)"
    static let textOnly = "글자만 Markdown 초안으로"

    /// The choice offered for a deck opened by web address: its source, the copyright notice and
    /// what each way keeps.
    static func remoteChoice(_ remote: URL) -> String {
        "출처: \(remote.absoluteString)\n\n\(ownershipNotice)\n\n" +
        "\(keepDesign): 페이지와 같은 사이트의 이미지, CSS, 스크립트를 이 Mac의 작업본으로 가져옵니다. 테마, 레이아웃, 애니메이션은 그대로이고 슬라이드의 글자를 고칠 수 있습니다. 다른 사이트의 리소스는 가져오지 않습니다. 스크립트가 화면을 그리는 덱은 글자를 고칠 수 없고 발표 전용으로 가져옵니다. 가져온 페이지의 스크립트는 이 Mac에서 실행되며, 다른 작업본과 분리된 주소에서 열립니다.\n\n" +
        "\(textOnly): \(markdownLoss)"
    }

    func rebuild() async {
        // A Remarp page keeps its markup only as HTML: plain text would lose layout, nested tags,
        // scripts and animations. It is edited in place instead (or presented as built).
        guard isIdle, let deck = main.deck else { return }
        if deck.isRemarpHTML {
            await refuseDraft(deck)
            return
        }
        guard !deck.editable || deck.isForeignPage, main.stage.isReady else { return }
        if let remote = deck.remote {
            // A deck opened by address: copy the page with its design (recommended), or its text.
            switch Dialogs.choose("편집 가능한 사본 만들기", Self.remoteChoice(remote), options: [Self.keepDesign, Self.textOnly]) {
            case 0?:
                await importDesign(deck, from: remote)
                return
            case 1?: break
            default: return
            }
        } else if !Dialogs.alert("글자만 Markdown 초안으로 변환", Self.markdownLoss, ok: "변환", cancel: "취소") {
            return
        }
        guard await main.saveBeforeLeaving(), isIdle, main.deck == deck else { return }
        var refused = false
        await reserving {
            do {
                // Any page Remarp built (a working copy whose kind is not recorded included) keeps its
                // markup only as HTML.
                if try await main.stage.deckView.evaluateJavaScript("document.querySelector('meta[name=\"generator\"][content=\"remarp\"]') !== null") as? Bool == true {
                    refused = true
                    return
                }
                let result = try await main.stage.deckView.evaluateJavaScript("window.__remarpPages()")
                guard let rows = result as? [[String: Any]], rows.count == deck.slides.count, rows.count <= 500 else {
                    throw CoreError.failed("슬라이드 내용을 확인할 수 없습니다.")
                }
                // The page can replace the adapter. Accept bounded text and PNG payloads only.
                var pages = [[String: Any]]()
                var textBudget = 8 << 20, imageBudget = 128 << 20
                var skipped = false
                for (index, row) in rows.enumerated() {
                    guard let lines = row["lines"] as? [String], lines.count <= 10000,
                          let images = row["images"] as? [String], images.count <= 200,
                          images.allSatisfy({ $0.hasPrefix("iVBORw0KGgo") }) else {
                        throw CoreError.failed("슬라이드 데이터가 올바르지 않습니다.")
                    }
                    let notes = NoteOverrides.unassistedText(for: deck, at: index)
                    textBudget -= lines.reduce(notes.utf8.count) { $0 + $1.utf8.count + 1 }
                    imageBudget -= images.reduce(0) { $0 + $1.utf8.count }
                    guard textBudget >= 0, imageBudget >= 0 else { throw CoreError.failed("슬라이드가 너무 큽니다.") }
                    skipped = skipped || row["skipped"] as? Bool == true
                    pages.append(["lines": lines, "images": images, "notes": notes])
                }
                if skipped && !Dialogs.alert("일부 이미지를 읽지 못했습니다", "읽을 수 있는 이미지와 텍스트로 초안을 만들까요?",
                                             ok: "계속", cancel: "취소", style: .warning) { return }
                let draft = try Deck(await CoreBridge.call("rebuild", ["title": deck.title, "pages": pages]))
                await display(draft)
            } catch {
                Dialogs.alert("변환하지 못했습니다", error.localizedDescription, style: .warning)
            }
        }
        // Outside the reservation, so its reload can run; awaited, so rebuild() returns after it.
        if refused { await refuseDraft(deck) }
    }

    /// Copy a deck opened by web address into a working copy that keeps its design: the page and
    /// its same-origin files are fetched (URLImport) and committed like a local HTML import. The
    /// address deck stays shown when anything fails.
    private func importDesign(_ deck: Deck, from remote: URL) async {
        // A note being typed on the address deck is kept before the copy replaces it.
        guard await main.saveBeforeLeaving(), isIdle, main.deck == deck else { return }
        var notice: String?
        var editable = false
        await reserving {
            main.setActivity("\(remote.host ?? "URL")에서 가져오는 중…")
            defer { main.setActivity(nil) }
            do {
                let staged = try await URLImport.fetch(remote, title: deck.title)
                let copy = try await main.store.importFetched(staged.reply)
                guard main.canReadCopy(copy.origin) else {
                    await refreshRecent()
                    return
                }
                await display(copy)
                editable = copy.editable
                notice = ([copy.notice ?? ""] + staged.warnings).filter { !$0.isEmpty }.joined(separator: "\n\n")
            } catch {
                Dialogs.alert("가져오지 못했습니다", error.localizedDescription + "\n\n웹 주소의 덱은 그대로 열려 있습니다.", style: .warning)
            }
        }
        if let notice, !notice.isEmpty {
            Dialogs.alert(editable ? "원본 디자인으로 가져왔습니다" : "발표 전용으로 가져왔습니다", notice)
        }
    }

    /// Say why a Remarp deck is not converted to a draft, and offer the way to edit it: the
    /// inspector for a page deck, reading the original again for a copy presented as built.
    private func refuseDraft(_ deck: Deck) async {
        let lost = "텍스트로 다시 만들면 레이아웃, 중첩 태그, 스크립트, 애니메이션이 사라지므로 Remarp가 만든 HTML은 초안으로 바꾸지 않습니다."
        let title = "Remarp가 만든 HTML은 초안으로 바꾸지 않습니다"
        if deck.isPage {
            Dialogs.alert(title, "이 HTML은 원본 그대로 편집할 수 있습니다. 편집 패널(⌥⌘I)에서 텍스트를 고치고 저장한 다음 원본 HTML에 쓰기를 누르세요. 서식, 스크립트, 노트는 그대로 둡니다.")
        } else if deck.remote != nil {
            Dialogs.alert(title, lost + " 웹 주소로 연 덱은 편집할 수 없습니다. 편집하려면 HTML 파일을 가져오세요.")
        } else {
            let why = deck.reason.isEmpty ? "" : "\n\n발표 전용인 이유: " + deck.reason
            let canReload = !deck.origin.isEmpty
            let again = Dialogs.alert(title, lost + why + (canReload ? "\n\n원본 HTML을 다시 읽으면 그대로 편집할 수 있는지 다시 확인합니다. 이 Mac에 저장한 노트 편집은 유지됩니다." : "\n\n원본 HTML 파일을 다시 가져오세요."),
                                      ok: canReload ? "원본에서 새로고침" : "확인", cancel: canReload ? "닫기" : nil)
            if canReload && again { await reload() }
        }
    }

    /// True when the working copy (or the address) is now the window's deck.
    @discardableResult
    func openRecent(id: String) async -> Bool {
        if id.hasPrefix("url:"), let url = URL(string: String(id.dropFirst(4))) {
            // The shown deck's address can be the checked, normalised form of `url`.
            let before = main.deck
            await openURL(url)
            return main.deck?.remote != nil && main.deck != before
        }
        guard isIdle, await main.saveBeforeLeaving(), isIdle else { return false }
        var opened = false
        await reserving {
            do {
                let deck = try await main.store.open(id: id)
                guard main.canReadCopy(deck.origin) else { return }
                await display(deck)
                opened = true
            } catch {
                Dialogs.alert("작업본을 열지 못했습니다", error.localizedDescription, style: .warning)
                await refreshRecent()
            }
        }
        return opened && main.deck?.id == id
    }

    /// 홈으로: save what is unsaved (a failed save the user does not wave through keeps the deck),
    /// then close the deck and show the home with fresh recent and server lists. Refused while
    /// presenting, opening, reloading, saving, writing, asking an AI or using the platform. The
    /// last-deck setting is kept, so the next launch reopens this deck as before.
    @discardableResult
    func goHome() async -> Bool {
        guard let deck = main.deck, isIdle, main.canGoHome else { NSSound.beep(); return false }
        guard await main.saveBeforeLeaving() else { return false }
        // The save can take a while: anything that started meanwhile wins.
        guard isIdle, main.deck?.id == deck.id, main.canGoHome, !main.hasUnsavedEdits,
              !main.notesPane.box.isEditing else { return false }
        thumbnails?.cancel()
        thumbnails = nil
        // Showing the home loads the server list once (MainWindowController.show).
        main.closeDeck()
        await refreshRecent()
        return true
    }

    /// At launch: reopen the last working copy if it still exists. A deck the user opened while
    /// this ran (a URL check can take a while) wins: the restore then shows nothing.
    func restoreLast() async {
        // What the user does on the home from here on (also while the recent list is read) wins.
        let actions = main.homeActions
        main.restoring = true
        defer {
            main.restoring = false
            // The restore ended on the home: a list that waited for it loads now.
            if main.deck == nil, main.serverList.phase == .idle { main.serverList.load() }
        }
        // The home lists recent items at once, also while a URL deck is checked (up to 20 s).
        await refreshRecent()
        var userOpened: Bool { main.deck != nil || !isIdle || main.homeActions != actions }
        if let id = Settings.lastDeckID, id.hasPrefix("url:"), let url = URL(string: String(id.dropFirst(4))) {
            // Reopen a URL deck only if it still passes its checks; say nothing otherwise.
            let found = await URLInspector.inspect(url)
            if let deck = found.deck, found.errors.isEmpty, !userOpened { await display(deck) }
            return
        }
        guard let id = Settings.lastDeckID else { return }
        do {
            let deck = try await main.store.open(id: id)
            if !userOpened, main.canReadCopy(deck.origin) { await display(deck) }
        } catch {
            // The last deck could not be opened: read the list again, in case it changed meanwhile.
            await refreshRecent()
        }
    }

    func refreshRecent() async {
        let copies = (try? await main.store.recent()) ?? []
        let links = Settings.recentURLs.map { RecentItem(id: "url:" + $0.url.absoluteString, title: "🌐 " + $0.title, touched: $0.touched) }
        main.setRecent((copies.filter { main.canReadCopy($0.origin) } + links).sorted { $0.touched > $1.touched })
    }

    private func display(_ deck: Deck, slide: Int = 0) async {
        guard main.canReadCopy(deck.origin) else { return }
        thumbnails?.cancel()
        main.show(deck)
        // A URL deck is remembered by its address, so the next launch can check and open it again.
        Settings.lastDeckID = deck.remote.map { "url:" + $0.absoluteString } ?? deck.id
        do {
            let address = try await main.store.address(for: deck)
            guard main.deck?.id == deck.id, main.canReadCopy(deck.origin) else { return }
            main.loadStage(address: address, slide: slide)
            startThumbnails(deck, address: address)
        } catch {
            Dialogs.alert("미리보기를 열 수 없습니다", error.localizedDescription, style: .warning)
        }
        await refreshRecent()
    }

    /// The window already shows the saved generation; refresh what depends on it.
    private func saved(_ deck: Deck) async {
        if let address = try? await main.store.address(for: deck) { startThumbnails(deck, address: address) }
        await refreshRecent()
    }

    private func startThumbnails(_ deck: Deck, address: URL) {
        thumbnails?.cancel()
        thumbnails = renderer.render(deck: deck, address: address) { [weak main] index, image in
            // A job for an older generation never paints the current sidebar.
            guard let main = main, main.deck?.generation == deck.generation else { return }
            main.sidebar.setImage(image, at: index)
        }
    }
}
