// Checks the Swift side of the core: CoreBridge, LocalDeckStore and the deck server.
// Built and run by scripts/check.sh with REMARP_LIBRARY and REMARP_COMPILE_PY set.
import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String) {
    print(ok ? "ok  " : "FAIL", what)
    if !ok { failures += 1 }
}

let example = URL(fileURLWithPath: CommandLine.arguments[1])

Task {
    let store = LocalDeckStore()
    do {
        let deck = try await store.importDeck(at: example)
        check(deck.slides.count == 2 && deck.editable, "import gives 2 editable slides")
        check(deck.slides.first?.notes == "발표자 전용 메모 🕒", "notes reach Swift intact")
        let reopened = try await store.open(id: deck.id)
        check(reopened.generation == deck.generation, "open returns the same generation")
        let recent = try await store.recent()
        check(recent.first?.id == deck.id, "recent lists the deck first")

        let saved = try await store.save(deck, index: 1, body: "## 바뀐 제목", notes: "", size: "", allSlides: false)
        check(saved.generation != deck.generation && saved.slides[1].title == "바뀐 제목", "save rebuilds")
        check(deck.origin.hasSuffix("example.remarp.md") && !deck.edited, "import records the origin, not edited")
        check(saved.edited, "a save marks the copy edited")
        let reloaded = try await store.reload(id: deck.id)
        check(reloaded.id == deck.id && reloaded.generation != saved.generation, "reload keeps the id with a new generation")
        check(!reloaded.edited && reloaded.slides[1].title == deck.slides[1].title, "reload replaces the app edit with the original")
        do {
            _ = try await store.save(deck, index: 1, body: "## 늦은 편집", notes: "", size: "", allSlides: false)
            check(false, "a stale save is refused")
        } catch DeckStoreError.conflict {
            check(true, "a stale save is a conflict")
        }

        let address = try await store.address(for: saved)
        check(address.host == "127.0.0.1", "deck address is loopback")
        let (_, response) = try await URLSession.shared.data(from: address)
        check((response as? HTTPURLResponse)?.statusCode == 200, "the server answers the deck page")

        do {
            _ = try await CoreBridge.call("nope", [:])
            check(false, "an unknown op throws")
        } catch CoreError.failed(let message) {
            check(message.contains("알 수 없는 명령"), "an unknown op throws CoreError.failed")
        }
        try await store.delete(id: deck.id)
        check(try await store.recent().isEmpty, "delete removes the working copy")
    } catch {
        check(false, "unexpected error: \(error)")
    }
    print(failures == 0 ? "PASS" : "FAILED \(failures)")
    exit(failures == 0 ? 0 : 1)
}
DispatchQueue.main.asyncAfter(deadline: .now() + 60) { print("FAIL timeout"); exit(1) }
dispatchMain()
