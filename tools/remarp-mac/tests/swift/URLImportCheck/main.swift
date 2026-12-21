// A deck opened by web address, copied into a working copy that keeps its design (URLImport and
// core `Library::import_url`). scripts/check.sh serves tests/fixtures/fetched at /fetched/ with
// RemoteCheck/serve.py: same-origin CSS (url() and nested @import) and images, one image on
// another site, one rooted path, one missing file and a Google Fonts link.
import AppKit
import WebKit

var failures = 0
func check(_ ok: Bool, _ what: String) {
    print(ok ? "ok  " : "FAIL", what)
    if !ok { failures += 1 }
}

@MainActor func waitReady(_ main: MainWindowController) async {
    for _ in 0..<80 where !main.stage.isReady { try? await Task.sleep(nanoseconds: 100_000_000) }
}

MainActor.assumeIsolated {
    NSApplication.shared.setActivationPolicy(.accessory)
    ForeignSlides.probe = { await ForeignProbe.slides(at: $0) }
    let base = CommandLine.arguments[1]
    func url(_ path: String) -> URL { URL(string: base + path)! }
    let page = url("/fetched/index.html")
    Task { @MainActor in
        // The fetcher with the core: same-origin files staged, the rest counted, provenance kept.
        do {
            let staged = try await URLImport.fetch(page, title: "가져온 덱")
            check(staged.warnings.contains { $0.hasPrefix("원격 리소스 2개는 가져오지 않았습니다") }, "remote references are counted (\(staged.warnings))")
            check(staged.warnings.contains { $0.contains("img/missing.png (HTTP 404)") }, "a missing file is named with its status")
            check(staged.warnings.contains { $0.contains("리소스 1개는 가져오지 않았습니다") && $0.contains("폴더 밖") }, "a rooted path is counted apart")
            let copy = try await LocalDeckStore().importFetched(staged.reply)
            check(copy.kind == "html" && copy.editable, "the copy keeps the page and edits its text (\(copy.kind): \(copy.notice ?? ""))")
            check(copy.slides.count == 3 && copy.slides[0].texts.contains { $0.text == "첫 장" && $0.editable },
                  "its slides and static text come from the page (\(copy.slides.map(\.title)))")
            check(copy.source?.url == page && copy.source?.lastModified?.isEmpty == false && copy.source?.pageSHA256.count == 64
                  && copy.source?.fetchedAt.isEmpty == false, "the provenance is recorded (\(String(describing: copy.source)))")
            check(copy.origin.isEmpty && !copy.writesOrigin, "a fetched copy has no original file to write back")
            let folder = copy.entry.deletingLastPathComponent().path
            let files = (FileManager.default.enumerator(atPath: folder)?.allObjects as? [String] ?? []).sorted()
            check(["css/parts.css", "img/nested.svg", "img/dot.png", "img/lead.svg", "img/bg2.svg"].allSatisfy(files.contains),
                  "same-origin files are followed through CSS url() and @import (\(files))")
            check(!files.contains("img/missing.png") && !files.contains { $0.contains("remote") }, "nothing else is in the copy")
        } catch { check(false, "the fixture deck imports (\(error))") }
        let capped = await URLImport.get("img/dot.png", base: page, limit: 8)
        var refusedLarge = false
        if case .tooLarge = capped { refusedLarge = true }
        check(refusedLarge, "a file over the size cap is refused while it downloads (\(capped))")
        check(URLImport.sameOrigin(url("/a/b.png"), page) && !URLImport.sameOrigin(URL(string: "https://cdn.example.com/x.png")!, page)
              && !URLImport.sameOrigin(URL(string: base.replacingOccurrences(of: "127.0.0.1", with: "localhost") + "/x.png")!, page),
              "only the page's own scheme, host and port count as its origin")

        // In the app: open by address, choose the recommended way, then edit the copy.
        var asked: [String] = []
        var refuse: Set<String> = []
        Dialogs.answer = { title in asked.append(title); return !refuse.contains(title) }
        Dialogs.choiceAnswer = 0
        let main = MainWindowController()
        let opener = ImportController(main: main)
        await opener.openURL(page)
        await waitReady(main)
        check(main.deck?.remote == page && main.stage.isReady, "the deck opens by address")
        await opener.rebuild()
        check(asked.contains("편집 가능한 사본 만들기"), "the convert action asks how to copy (\(asked))")
        let message = Dialogs.lastChoice?.message ?? ""
        check(message.contains(page.absoluteString) && message.contains(ImportController.ownershipNotice),
              "the dialog shows the source address and the copyright notice")
        check(message.contains("테마, 레이아웃, 애니메이션은 사라집니다"), "and says what the Markdown way loses")
        check(main.deck?.remote == nil && main.deck?.kind == "html" && main.deck?.isFetched == true,
              "the window shows the design-preserving copy (\(main.deck?.kind ?? "none"))")
        check(asked.contains("원본 디자인으로 가져왔습니다"), "the result says what was kept and left (\(asked))")
        if let copy = main.deck {
            main.inspector.load(EditBuffer(deck: copy, index: 0), editable: true)
            check(main.inspector.writeButton.isHidden, "원본 HTML에 쓰기 is hidden for a fetched copy")
        }
        asked = []
        await opener.reload()
        check(asked.contains("새로고침할 수 없습니다"), "reading the original again is refused with the reason (\(asked))")

        // The text-only way keeps today's Markdown draft.
        await opener.openURL(page)
        await waitReady(main)
        Dialogs.choiceAnswer = 1
        await opener.rebuild()
        check(main.deck?.remote == nil && main.deck?.kind == "" && main.deck?.editable == true && main.deck?.isFetched == false,
              "the text-only way makes a Markdown draft (\(main.deck?.kind ?? "none"))")

        // Cancelling keeps the address deck.
        await opener.openURL(page)
        await waitReady(main)
        refuse = ["편집 가능한 사본 만들기"]
        await opener.rebuild()
        check(main.deck?.remote == page, "cancelling keeps the deck opened by address")

        print(failures == 0 ? "PASS" : "FAILED \(failures)")
        exit(failures == 0 ? 0 : 1)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 120) { print("FAIL timeout"); exit(1) }
    NSApplication.shared.run()
}
