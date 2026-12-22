// Checking a deck URL before presenting it. scripts/check.sh serves a site on 127.0.0.1 with
// serve.py: /deck/ (a compiled deck), /broken/ (the same deck missing one file), /plain.html,
// /missing.html (404), /file.pdf, /redirect (to /deck/default.html?theme=dark) and /slow?hold=…
// (the deck, answered only on /release; /started counts the requests that arrived).
import AppKit
import WebKit

var failures = 0
func check(_ ok: Bool, _ what: String) {
    print(ok ? "ok  " : "FAIL", what)
    if !ok { failures += 1 }
}

/// Capture only the synthetic app content. AppKit draws the note editor and WebKit
/// supplies the stage image, which lives outside the AppKit backing store.
@MainActor func captureEditor(_ main: MainWindowController) async throws {
    guard let folder = ProcessInfo.processInfo.environment["REMARP_EVIDENCE"],
          let content = main.window?.contentView else { return }
    content.layoutSubtreeIfNeeded()
    let web = main.stage.deckView
    let shot = try await web.takeSnapshot(configuration: nil)
    guard let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) else {
        throw CocoaError(.fileWriteUnknown)
    }
    content.cacheDisplay(in: content.bounds, to: rep)
    let image = NSImage(size: content.bounds.size)
    image.addRepresentation(rep)
    let output = NSImage(size: content.bounds.size)
    output.lockFocus()
    image.draw(in: content.bounds)
    var frame = web.convert(web.bounds, to: content)
    if content.isFlipped { frame.origin.y = content.bounds.height - frame.maxY }
    shot.draw(in: frame)
    output.unlockFocus()
    guard let tiff = output.tiffRepresentation,
          let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
        throw CocoaError(.fileWriteUnknown)
    }
    let directory = URL(fileURLWithPath: folder, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try png.write(to: directory.appendingPathComponent("server-editor-reopened.png"))
}

/// Real WebKit and HTTP, using a synthetic verified customer snapshot and the loopback fixture.
@MainActor func checkGalleryNetwork(base: URL) async {
    func publication(_ entry: String, customer: String? = nil) -> HomePublication {
        let target = try! PublishTarget(slug: "collection", customer: customer)
        let root = target.address(base)
        return HomePublication(target: target, title: entry, root: root, viewer: root.appendingPathComponent(entry))
    }
    let index = try? await HomeCoverRenderer.capture(publication("index.html"))
    check(index?.image != nil && index?.author == "Index author", "a block index uses its explicit author and its first block image")
    let denied = try? await HomeCoverRenderer.capture(publication("denied"))
    check(denied?.gated == true && denied?.image == nil, "403 is never a cover")
    for entry in ["outside", "failure"] {
        let result = try? await HomeCoverRenderer.capture(publication(entry))
        check(result?.image == nil, "a redirect outside the deck or HTTP failure never becomes a cover: \(entry)")
    }
    let controller = MainWindowController(rememberLayout: false)
    let gallery = controller.sidebar.gallery
    @MainActor func selectPublication(_ index: Int) {
        guard gallery.rows.indices.contains(index), let row = gallery.tableRow(for: gallery.rows[index].identity) else {
            check(false, "catalog publication \(index) is visible")
            return
        }
        gallery.table.scrollRowToVisible(row)
        gallery.table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
    }
    let customer = publication("index.html", customer: "acme")
    let other = publication("index.html", customer: "globex")
    gallery.fetch = { append, _ in append([customer, other]); return true }
    controller.serverList.fetch = { PublishDirectory(canPublish: false, decks: []) }
    controller.showWindow(nil)
    defer { controller.setAccount(.signedOut); controller.window?.orderOut(nil) }
    func account(_ sub: String, groups: [String] = []) -> AccountSession.State {
        .signedIn(IdClaims(sub: sub, name: "Test", email: "test@example.com", groups: groups, exp: Date().addingTimeInterval(3600)))
    }
    @MainActor func waitFor(_ ready: () -> Bool) async {
        for _ in 0..<100 where !ready() { try? await Task.sleep(nanoseconds: 50_000_000) }
    }
    // Use the normal toolbar action and the same QR payload a camera reads. Only the
    // transport and platform account are synthetic. One gateway per show, on loopback.
    @MainActor func pairRelay(_ context: String) async -> Phone? {
        guard let mock = try? MockRelay() else { check(false, "start a loopback relay"); return nil }
        await waitFor { mock.port != 0 }
        guard mock.port != 0 else { check(false, "loopback relay is listening"); return nil }
        controller.relayConfig = {
            RelayHost.Config(base: mock.base, token: { _ in "id-token-fresh" }, send: { request in
                try await URLSession.shared.send(request)
            })
        }
        controller.refreshDeckActions()
        guard let item = controller.toolbar.toolbar.items.first(where: { $0.itemIdentifier == .phone }),
              item.isEnabled, let action = item.action, NSApp.sendAction(action, to: item.target, from: item) else {
            check(false, "\(context) dispatches the phone toolbar action")
            return nil
        }
        await waitFor { controller.pendingPhone?.url != nil }
        guard let remote = controller.pendingPhone, let url = remote.url, remote.relay != nil,
              remote.panel.qr.image != nil, remote.panel.isVisible, remote.server == nil,
              let phone = Phone(url, port: mock.port) else {
            check(false, "\(context) opens a relay QR before Play")
            return nil
        }
        await waitFor { phone.got("ready") && remote.link.listedDevices.count == 1 }
        phone.hello()
        await waitFor { !phone.states().isEmpty }
        check(phone.states().first?["total"] as? Int == 0 && phone.states().first?["notes"] as? String == "" &&
              phone.thumbs().isEmpty && remote.link.connectedDevices.count == 1 && mock.hostOps == 1,
              "\(context) pairs before Play with only a waiting card")
        remote.panel.performClose(nil)
        check(!remote.panel.isVisible && controller.pendingPhone === remote && remote.link.running,
              "\(context) closing the paired QR keeps the waiting link")
        controller.connectPhone(nil)
        check(remote.panel.isVisible && mock.hostOps == 1, "\(context) toolbar reopens the same relay")
        phone.command("blackout")
        await waitFor { phone.acks.count >= 2 }
        check(controller.session == nil && phone.states().allSatisfy { $0["deck"] as? String == "" },
              "\(context) ignores control while waiting")
        return phone
    }
    @MainActor func control(_ phone: Phone, _ show: PresentationController, _ context: String) async {
        await waitFor { (phone.states().last?["total"] as? Int ?? 0) > 0 }
        check(!show.blackout && !phone.closed && phone.badBox == 0 && phone.badSeq == 0,
              "\(context) receives the first live card on the original phone")
        phone.command("blackout")
        await waitFor { phone.states().last?["blackout"] as? Bool == true }
        check(show.blackout && phone.states().last?["blackout"] as? Bool == true,
              "\(context) controls the presentation over the original socket")
        phone.command("blackout")
        await waitFor { phone.states().last?["blackout"] as? Bool == false }
        check(!show.blackout, "\(context) returns to the visible slide")
    }
    var deniedAccess = false
    gallery.loadViewer = { item, _ in
        // Only acme is revoked. The gallery can prefetch globex while acme is denied.
        if deniedAccess && item == customer { throw AccountError.server(403) }
        let viewer = try await PublicationViewer.stage(item, entry: "index.html")
        try FileManager.default.createDirectory(at: viewer.directory, withIntermediateDirectories: true)
        let (bytes, _) = try await URLSession.shared.data(from: publication("first.html").viewer)
        try bytes.write(to: viewer.directory.appendingPathComponent("index.html"))
        return viewer
    }
    @MainActor func selectCustomer(_ row: Int) async {
        await waitFor { gallery.rows.count == 2 && !gallery.refreshingSelection }
        guard gallery.rows.count == 2 else { check(false, "customer rows loaded"); return }
        selectPublication(row)
        await waitFor { gallery.artwork.image.image != nil }
        check(gallery.artwork.image.image != nil && gallery.detail.stringValue.contains("Fixture author")
              && controller.window?.attachedSheet == nil, "customer cover \(row) uses the signed-in session without a password sheet")
    }
    controller.setAccount(account("one"))
    await selectCustomer(0)
    controller.showPhone(.local(.loopback))
    let deniedPhone = controller.pendingPhone
    deniedAccess = true
    gallery.presentButton.performClick(nil)
    await waitFor { !controller.startingPresentation }
    check(controller.session == nil && gallery.artwork.image.image == nil && !gallery.presentationError.isHidden && controller.window?.attachedSheet == nil,
          "revoked reader access stops playback without falling back to a password")
    check(deniedPhone?.link.running == false && controller.pendingPhone == nil, "denial cancels the waiting phone")
    deniedAccess = false
    gallery.retryButton.performClick(nil)
    await waitFor { gallery.artwork.image.image != nil }
    controller.refreshDeckActions()
    let connect = controller.toolbar.toolbar.items.first { $0.itemIdentifier == .phone }
    check(connect?.isEnabled == true && connect?.action == #selector(DeckActions.connectPhone(_:)),
          "the selected viewer enables phone pairing next to Play")
    guard let customerClient = await pairRelay("customer") else { return }
    let prepared = controller.pendingPhone
    let selectedID = gallery.selectionID
    gallery.fetch = { append, _ in
        append([other])
        await Task.yield()
        append([customer])
        return true
    }
    gallery.reload()
    check(!gallery.presentButton.isEnabled && !controller.canConnectPhone,
          "a refresh cannot start a show from a stale catalog")
    await waitFor { !gallery.refreshingSelection }
    check(gallery.selected == customer && gallery.selectionID == selectedID && controller.pendingPhone === prepared,
          "a customer in a later batch keeps its pairing after refresh and reorder")
    gallery.fetch = { append, _ in append([customer, other]); return true }
    guard let play = controller.toolbar.toolbar.items.first(where: { $0.itemIdentifier == .present }),
          let action = play.action, play.isEnabled, NSApp.sendAction(action, to: play.target, from: play) else {
        check(false, "toolbar Play dispatches the selected server deck")
        return
    }
    check(controller.startingPresentation && controller.window?.attachedSheet == nil && !play.isEnabled,
          "toolbar Play immediately reserves the show without a customer password")
    await waitFor { controller.session != nil || !controller.startingPresentation }
    if let show = controller.session {
        check(prepared != nil && show.remote === prepared && controller.pendingPhone == nil &&
              prepared?.panel.isVisible == false, "the authenticated viewer adopts its waiting remote")
        check(controller.deck == nil && show.address.host == "127.0.0.1" && show.address == show.entry && show.address != customer.viewer &&
              !show.player.configuration.websiteDataStore.isPersistent &&
              show.player.configuration.websiteDataStore === show.next.configuration.websiteDataStore &&
              show.onEditNote == nil && !show.box.editButton.isEnabled && show.box.controls.isHidden,
              "read-only presentation uses both authenticated viewer pages without a working copy")
        check(show.slides.map(\.notes) == ["Private fixture", ""], "the published notes reach the presenter (\(show.slides.map(\.notes)))")
        for view in [show.player, show.next] {
            let visible = try? await view.evaluateJavaScript("document.body.innerText")
            check((visible as? String)?.contains("First slide") == true && (visible as? String)?.contains("Private fixture") == false,
                  "neither slide view shows the speaker notes")
        }
        await control(customerClient, show, "customer")
        check(show.slideIndex == 0 && show.box.text == "Private fixture", "the notes pane holds the first slide's note")
        // One display starts on the slide alone; P opens the notes and takes the audience window away.
        if !show.presenter.isVisible { show.togglePresenterView() }
        var pane = ""
        for _ in 0..<40 where !pane.contains("Private fixture") {
            try? await Task.sleep(nanoseconds: 50_000_000)
            pane = (try? await show.notes.evaluateJavaScript("document.body.innerText") as? String) ?? ""
        }
        check(show.presenter.isVisible && pane.contains("Private fixture"), "the presenter window shows the published note (\(pane))")
        check(customerClient.states().last?["notes"] as? String == "Private fixture", "the paired phone receives the published note")
        show.openRemote()
        check(prepared?.panel.isVisible == true, "reopen the paired QR during playback")
        prepared?.panel.performClose(nil)
        check(prepared?.panel.isVisible == false && show.remote === prepared && prepared?.link.running == true,
              "closing the QR keeps the active relay")
        customerClient.command("next")
        await waitFor { show.slideIndex == 1 }
        let index = try? await show.player.evaluateJavaScript("__remarpApi().currentSlide")
        check(index as? Int == 1, "next after closing the QR advances past the cover")
        check(show.box.text.isEmpty && show.remoteState().notes.isEmpty, "a slide without a note does not keep the previous one")
        show.stop()
        await waitFor { customerClient.got("ended") }
        check(customerClient.got("ended") && prepared?.link.running == false && prepared?.url == nil, "ending the viewer clears the remote")
        check(controller.window?.isVisible == true && gallery.selected == customer && !gallery.preview.isHidden &&
              !controller.home.busy && controller.session == nil && !controller.presentingPublication,
              "stop returns to the same selected preview and releases the session")
    } else { check(false, "a reader can present the authenticated customer viewer") }
    await selectCustomer(1)
    await selectCustomer(0)
    await waitFor { controller.window?.attachedSheet == nil }
    controller.showPhone(.local(.loopback))
    let switched = controller.pendingPhone
    controller.presentPublication(nil)
    check(controller.startingPresentation, "preparing another show reserves the window")
    controller.setAccount(account("two"))
    check(switched?.link.running == false && controller.pendingPhone == nil, "account changes revoke the pending link")
    check(gallery.artwork.image.image == nil && !controller.presentingPublication,
          "changing accounts cancels preparation and clears the previous customer store synchronously")
    await selectCustomer(0)
    await waitFor { controller.window?.attachedSheet == nil }
    controller.presentPublication(nil)
    await waitFor { controller.session != nil || !controller.startingPresentation }
    check(controller.session != nil, "new account can present after its own authentication")
    controller.setAccount(account("two", groups: ["changed"]))
    check(gallery.artwork.image.image == nil && controller.session == nil,
          "a grant change stops an active show and drops the authenticated store")
    await selectCustomer(0)
    controller.setAccount(.signedOut)
    check(gallery.rows.isEmpty && gallery.artwork.image.image == nil, "sign-out drops customer covers")
    controller.setAccount(account("two", groups: ["changed"]))
    await selectCustomer(0)
    controller.showPhone(.local(.loopback))
    let removed = controller.pendingPhone
    var topic = publication("index.html")
    topic.folderID = "cloud"
    topic.folderName = "클라우드"
    gallery.fetch = { append, _ in append([topic, publication("bad.html")]); return true }
    gallery.reload()
    await waitFor { gallery.rows.count == 2 && !gallery.refreshingSelection }
    check(removed?.link.running == false && controller.pendingPhone == nil && gallery.selected == nil,
          "a missing customer cannot pass its pairing to a public row with the same slug")
    selectPublication(0)
    controller.showPhone(.local(.loopback))
    let changed = controller.pendingPhone
    controller.presentPublication(nil)
    selectPublication(1)
    check(changed?.link.running == false && controller.pendingPhone == nil, "row changes revoke the previous pairing")
    check(!controller.presentingPublication && !controller.home.busy, "switching rows cancels a pending show")
    controller.presentPublication(nil)
    await waitFor { !controller.startingPresentation }
    check(controller.session == nil && !gallery.presentationError.isHidden && gallery.openButton.isEnabled,
          "a block outside the publication fails on Home with the Open action available")
    selectPublication(0)
    guard let publicClient = await pairRelay("public topic") else { return }
    let publicPhone = controller.pendingPhone
    controller.presentFromStart(nil)
    await waitFor { !controller.startingPresentation }
    if let show = controller.session {
        await control(publicClient, show, "public topic")
        check(publicPhone != nil && show.remote === publicPhone, "a public topic hands off its own link")
        let counts = try? await show.player.evaluateJavaScript("__remarpApi().totalSlides")
        check(counts as? Int == 3, "the index presents every block in order")
        check(show.slides.map(\.notes) == ["Private fixture", "", "Last note"], "notes follow the blocks' order (\(show.slides.map(\.notes)))")
        check(HomePresentation.speakerSlides([["title": "a", "notes": "b"]], count: 2).isEmpty &&
              HomePresentation.speakerSlides([["title": "a"]], count: 1).isEmpty &&
              HomePresentation.speakerSlides([["title": "a", "notes": "b"]], count: 1).map(\.notes) == ["b"],
              "an incomplete list of notes is not used")
        show.stop()
    } else { check(false, "public block index opens as one presentation") }
    // AuthCheck dispatches Open and Return through AppDelegate and a signed manifest.
    // Use the same working-copy entry point here with real WebKit and the compiled site.
    if CommandLine.arguments.count > 2 {
        let source = URL(fileURLWithPath: CommandLine.arguments[2])
        let opener = ImportController(main: controller)
        let previous = Settings.lastDeckID
        let originalNotes = NoteOverrides.store
        let suite = "remote-check-" + UUID().uuidString
        NoteOverrides.store = UserDefaults(suiteName: suite)!
        defer {
            Settings.lastDeckID = previous
            NoteOverrides.store = originalNotes
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        controller.showPhone(.local(.loopback))
        let beforeEditor = controller.pendingPhone
        guard await opener.open(source, reuseWorkingCopy: true), let deck = controller.deck else {
            check(false, "Open reaches the editor")
            return
        }
        await waitFor { controller.stage.isReady }
        check(beforeEditor?.link.running == false && controller.pendingPhone == nil,
              "opening a working copy ends the catalog pairing before local notes can be shared")
        controller.setAccount(.signedOut)
        controller.showPhone(.local(.loopback))
        let lan = controller.pendingPhone
        controller.setAccount(.signingIn)
        controller.setAccount(.signedOut)
        check(lan?.link.running == true && controller.pendingPhone === lan,
              "cancelled sign-in keeps a pending LAN pairing")
        controller.presentFromStart(nil)
        await waitFor { controller.session?.slideIndex == 0 }
        controller.setAccount(.signingIn)
        controller.setAccount(.signedOut)
        check(lan?.link.running == true && controller.session?.remote === lan,
              "cancelled sign-in keeps the live LAN remote")
        controller.session?.stop()
        controller.setAccount(account("two", groups: ["changed"]))
        let notes = controller.notesPane.box
        let edited = "수정한 발표 스크립트입니다.↓\n첫째와 둘째를 차례로 설명합니다."
        check(controller.session == nil && controller.stage.isReady && deck.slides.count == 2 &&
              notes.text.contains("도입 말입니다"), "Open loads the full deck and original speaker notes before playback")
        notes.beginEditing()
        notes.editor.string = edited
        notes.save()
        guard await opener.goHome() else { check(false, "return Home after saving notes"); return }
        await waitFor { gallery.rows.count == 2 && !gallery.refreshingSelection }
        selectPublication(0)
        guard await opener.open(source, reuseWorkingCopy: true) else { check(false, "reopen the working copy"); return }
        await waitFor { controller.stage.isReady }
        notes.beginEditing()
        check(controller.deck?.id == deck.id && notes.editor.string == edited, "the reopened editor retains the saved script")
        do { try await captureEditor(controller) } catch { check(false, "editor snapshot failed: \(error)") }
        notes.save()
        guard let editorClient = await pairRelay("local editor") else { return }
        let editorPhone = controller.pendingPhone
        controller.presentFromStart(nil)
        await waitFor { controller.session?.slideIndex == 0 }
        if let show = controller.session { await control(editorClient, show, "local editor") }
        check(editorClient.states().last?["notes"] as? String == edited, "the live editor phone receives the saved notes")
        check(editorPhone != nil && controller.session?.remote === editorPhone, "the editor adopts its own pairing")
        check(controller.session?.box.text == edited && controller.session?.slides.count == 2,
              "Play from the editor uses the saved script on the presenter display")
        controller.session?.stop()
        guard await opener.goHome() else { check(false, "return Home after the edited show"); return }
        await waitFor { gallery.rows.count == 2 && !gallery.refreshingSelection }
        selectPublication(0)
    }
    controller.showPhone(.local(.loopback))
    let expiredPhone = controller.pendingPhone
    controller.checkViewerSession = { [weak controller] in controller?.setAccount(.signedOut) }
    controller.presentPublication(nil)
    check(expiredPhone?.link.running == false && controller.pendingPhone == nil, "expiry ends the pending pairing")
    check(gallery.rows.isEmpty && !controller.presentingPublication, "an expired login cannot launch a cached viewer")
}

MainActor.assumeIsolated {
    NSApplication.shared.setActivationPolicy(.accessory)
    ForeignSlides.probe = { await ForeignProbe.slides(at: $0) }
    let base = CommandLine.arguments[1]
    func url(_ path: String) -> URL { URL(string: base + path)! }
    Task { @MainActor in
        await checkGalleryNetwork(base: URL(string: base)!)
        let good = await URLInspector.inspect(url("/deck/default.html?theme=dark#3"))
        check(good.errors.isEmpty && good.warnings.isEmpty, "a published deck passes (\(good.errors + good.warnings))")
        check(good.deck?.slides.count == 2 && good.deck?.slides[0].notes.isEmpty == false, "its slides and notes are read")
        check(good.deck?.editable == false && good.deck?.remote?.query == "theme=dark" && good.deck?.remote?.fragment == nil,
              "the deck keeps its query, drops the fragment, and is presentation-only")
        check(good.info.contains { $0.contains("노트") }, "the info line counts notes (\(good.info))")
        do {
            let small = try await URLInspector.download(url("/deck/default.html"), limit: 1024)
            check(small == nil, "a page over the size limit stops downloading and is refused")
            let whole = try await URLInspector.download(url("/deck/default.html"))
            check((whole?.0.count ?? 0) > 1024, "a page under the limit downloads whole")
        } catch { check(false, "the deck page downloads (\(error))") }
        let here = URL(string: "https://example.com/decks/a/")!, file = URL(string: "https://example.com/decks/a/index.html")!
        check(DeckView.folder(of: here) == here && DeckView.folder(of: file) == here,
              "a deck address ending in / is its own folder (\(DeckView.folder(of: here)))")
        // URL.path drops the trailing slash, so the page itself must still count as inside.
        check(DeckView.isInside(here, root: DeckView.folder(of: here)) && DeckView.isInside(file, root: DeckView.folder(of: here)),
              "a directory-style deck address may load itself and its files")
        check(!DeckView.isInside(URL(string: "https://example.com/decks/ab")!, root: DeckView.folder(of: here)) &&
              !DeckView.isInside(URL(string: "https://example.com/decks/")!, root: DeckView.folder(of: here)),
              "but not a sibling or its parent folder")
        let again = await URLInspector.inspect(url("/deck/default.html"))
        check(again.deck?.generation == good.deck?.generation, "the same page gives the same generation")
        if var twin = again.deck, let first = good.deck {
            twin.remote = url("/mirror/default.html")
            check(ThumbnailRenderer.folderName(twin) != ThumbnailRenderer.folderName(first),
                  "the same page at another address gets its own thumbnail folder")
        } else { check(false, "the deck opens twice for the thumbnail key") }

        let broken = await URLInspector.inspect(url("/broken/default.html"))
        check(broken.errors.isEmpty && broken.warnings.count == 1 && broken.warnings[0].contains("common/deck-pen.css"),
              "a missing resource is one warning that names it (\(broken.warnings))")

        let plain = await URLInspector.inspect(url("/plain.html"))
        check(plain.errors.contains("이 HTML에서 슬라이드를 찾지 못해 발표할 수 없습니다."), "a plain page without slides is refused (\(plain.errors))")
        let gone = await URLInspector.inspect(url("/missing.html"))
        check(gone.errors.first?.contains("404") == true, "a missing page is refused with its status (\(gone.errors))")
        let pdf = await URLInspector.inspect(url("/file.pdf"))
        check(pdf.errors.first?.contains("HTML") == true, "a PDF is refused (\(pdf.errors))")
        let started = Date()
        let insecure = await URLInspector.inspect(URL(string: "http://example.com/deck.html")!)
        check(insecure.errors.first?.contains("https") == true && Date().timeIntervalSince(started) < 0.5,
              "plain http to another host is refused before any request")

        let moved = await URLInspector.inspect(url("/redirect"))
        check(moved.errors.isEmpty && moved.warnings.isEmpty, "a redirect resolves references against the final URL (\(moved.warnings))")
        check(moved.deck?.remote?.path == "/deck/default.html", "the deck address is the final URL")

        // In the app: open, status, recent, a gone page from recent, and no lease for URL decks.
        var asked: [String] = []
        Dialogs.answer = { title in asked.append(title); return true }
        UserDefaults.standard.removeObject(forKey: "recentURLs")
        let main = MainWindowController()
        let opener = ImportController(main: main)
        await opener.openURL(url("/v1/index.html"))
        for _ in 0..<50 where !main.stage.isReady { try? await Task.sleep(nanoseconds: 100_000_000) }
        check(main.deck?.slides.count == 5 && main.stage.isReady, "hosted HTML v1 opens with the pinned framework")
        main.showSlide(1)
        try? await Task.sleep(nanoseconds: 400_000_000)
        let active = try? await main.stage.deckView.evaluateJavaScript("__remarpApi().currentSlide") as? Int
        check(active == 1, "hosted v1 uses the native deck runtime for navigation")
        await opener.openURL(url("/deck/default.html?theme=dark"))
        check(main.deck?.remote != nil && !main.isShowingEmptyState, "the URL deck opens in the main window")
        for _ in 0..<50 where !main.stage.isReady { try? await Task.sleep(nanoseconds: 100_000_000) }
        check(main.stage.isReady, "the stage loads the page from its URL")
        check(main.status.pill.stringValue.contains("온라인") && main.status.info.stringValue.contains("인터넷"),
              "the status bar says it is online and needs the network (\(main.status.pill.stringValue) / \(main.status.info.stringValue))")
        check(main.toolbar.editorItem?.isEnabled == false, "a URL deck cannot be edited")
        check(Settings.recentURLs.first?.url == url("/deck/default.html?theme=dark"), "Recent remembers the URL")
        check(main.recentCount >= 1, "the recent menus list it")
        Settings.addRecentURL(url("/gone.html"), title: "사라진 덱")
        asked = []
        await opener.openRecent(id: "url:" + url("/gone.html").absoluteString)
        check(asked.contains("URL을 열 수 없습니다"), "reopening a gone page shows the check failure (\(asked))")
        check(main.deck?.remote?.path == "/deck/default.html", "and keeps the deck that was open")
        check(PresentationController.leaseFile(for: url("/deck/default.html")) == nil &&
              PresentationController.leaseFile(for: URL(fileURLWithPath: "/x/gen/public/index.html"))?.lastPathComponent == "data.json",
              "presenting a URL deck takes no local lease")

        // Review fixes.
        // (4) The last URL deck is restored at every launch, not every other one.
        await opener.openURL(url("/deck/default.html?theme=dark"))
        check(Settings.lastDeckID == "url:" + url("/deck/default.html?theme=dark").absoluteString, "the last deck is stored as its URL (\(Settings.lastDeckID ?? "nil"))")
        let relaunched = MainWindowController()
        await ImportController(main: relaunched).restoreLast()
        check(relaunched.deck?.remote != nil, "the URL deck comes back at launch")
        check(Settings.lastDeckID?.hasPrefix("url:http") == true, "and stays restorable afterwards (\(Settings.lastDeckID ?? "nil"))")
        // 내 발표자료 (or a rename on the home) while the URL deck is still being checked: the
        // restore leaves the home the user turned to.
        let racing = MainWindowController()
        let restore = Task { await ImportController(main: racing).restoreLast() }
        for _ in 0..<200 where !racing.restoring { await Task.yield() }
        check(racing.restoring, "the launch restore is running")
        racing.myDecks(nil)
        await restore.value
        check(racing.deck == nil && racing.isShowingEmptyState,
              "내 발표자료 during the launch restore keeps the home (\(racing.deck?.title ?? "home"))")

        // The same with the deck's own request held by the server (/slow?hold=…): the check waits
        // until the server has the request, not for a time, then the server answers on release.
        func served(_ path: String) async -> String {
            guard let (data, _) = try? await URLSession.shared.data(from: url(path)) else { return "" }
            return String(decoding: data, as: UTF8.self)
        }
        func arrived(_ name: String) async -> Bool {
            for _ in 0..<500 {
                if let count = Int(await served("/started?name=\(name)")), count > 0 { return true }
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
            return false
        }
        let previous = Settings.lastDeckID
        // Control: nothing is chosen while the request waits, so the late answer is restored.
        Settings.lastDeckID = "url:" + url("/slow?hold=control").absoluteString
        let waited = MainWindowController()
        let control = Task { await ImportController(main: waited).restoreLast() }
        check(await arrived("control"), "the server has the restore's request for the slow deck")
        check(waited.restoring && waited.deck == nil && waited.isShowingEmptyState,
              "while the slow deck's answer waits, the home shows")
        _ = await served("/release?name=control")
        await control.value
        check(waited.deck?.remote?.path == "/slow", "with nothing chosen meanwhile, the slow deck is restored (\(waited.deck?.remote?.absoluteString ?? "home"))")
        // 내 발표자료 while the server holds the request: its late answer does not replace the home.
        Settings.lastDeckID = "url:" + url("/slow?hold=race").absoluteString
        let chosen = MainWindowController()
        let late = Task { await ImportController(main: chosen).restoreLast() }
        check(await arrived("race"), "the server has the restore's request while 내 발표자료 is chosen")
        chosen.myDecks(nil)
        _ = await served("/release?name=race")
        await late.value
        check(chosen.deck == nil && chosen.isShowingEmptyState,
              "the late answer leaves the home 내 발표자료 turned to (\(chosen.deck?.remote?.absoluteString ?? "home"))")
        Settings.lastDeckID = previous

        // (2) A deck at the root of its host loads, and the guard still keeps other folders out.
        check(DeckView.isInside(url("/default.html"), root: url("/")) && DeckView.isInside(url("/a/b.js"), root: url("/")),
              "a root deck's own pages are inside its folder")
        check(!DeckView.isInside(url("/other/x.html"), root: url("/deck/")) && !DeckView.isInside(URL(string: "https://evil.example/x")!, root: url("/")),
              "other folders and hosts are outside")
        let rooted = MainWindowController()
        await ImportController(main: rooted).openURL(url("/default.html"))
        for _ in 0..<50 where !rooted.stage.isReady { try? await Task.sleep(nanoseconds: 100_000_000) }
        check(rooted.stage.isReady, "a deck at the host root loads on the stage")

        // (3) A page that fails to load ends its thumbnail job and tells the stage.
        let gonePage = Deck(remote: url("/no-such-deck.html"), title: "x", pageHash: String(repeating: "c", count: 64),
                            slides: [Slide(title: "a", body: "", notes: "")])
        let renderer = ThumbnailRenderer(cache: FileManager.default.temporaryDirectory.appendingPathComponent("thumbs-\(UUID().uuidString)"))
        let job = renderer.render(deck: gonePage, address: url("/no-such-deck.html?x=1")) { _, _ in }
        for _ in 0..<80 where !job.finished { try? await Task.sleep(nanoseconds: 100_000_000) }
        check(job.finished, "a failed load ends the thumbnail job")
        let failing = MainWindowController()
        failing.show(gonePage)
        failing.loadStage(address: URL(string: "http://127.0.0.1:9/unreachable.html")!, slide: 0)
        for _ in 0..<80 where failing.stage.failure == nil { try? await Task.sleep(nanoseconds: 100_000_000) }
        check(failing.stage.failure != nil, "the stage reports a failed load (\(failing.stage.failure ?? "none"))")

        // (1) While a URL is checked, editing is locked, the status says so, and a second open waits its turn.
        let busy = MainWindowController()
        let busyOpener = ImportController(main: busy)
        await busyOpener.openURL(url("/deck/default.html"))
        let slowOpen = Task { await busyOpener.openURL(url("/slow")) }
        try? await Task.sleep(nanoseconds: 400_000_000)
        check(busy.status.info.stringValue.contains("확인 중"), "the status shows the check (\(busy.status.info.stringValue))")
        check(busyOpener.isChecking, "the opener knows a check is running")
        let before = Date()
        await busyOpener.openURL(url("/deck/default.html?second=1"))
        check(Date().timeIntervalSince(before) < 0.5, "a second open during a check returns at once")
        await slowOpen.value
        check(busy.deck?.remote?.path == "/slow" && !busyOpener.isChecking, "the first open finishes and wins")

        print(failures == 0 ? "PASS" : "FAILED \(failures)")
        exit(failures == 0 ? 0 : 1)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 90) { print("FAIL timeout"); exit(1) }
    NSApplication.shared.run()
}
