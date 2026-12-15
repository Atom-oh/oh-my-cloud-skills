import Foundation

/// Finding the slides of an HTML deck Remarp did not build needs WebKit (the adapter in
/// app/compat.js reads what is shown). The core layer only holds the hook; the app sets it to
/// `ForeignProbe.slides` at launch, and checks set it themselves. Unset, such a deck is refused.
enum ForeignSlides {
    static let refusal = "이 HTML에서 슬라이드를 찾지 못해 발표할 수 없습니다."
    @MainActor static var probe: ((URL) async -> ForeignFound?)?

    static func find(at url: URL) async -> ForeignFound? {
        guard let probe = await probe else { return nil }
        return await probe(url)
    }
}

/// What the probe found in such a deck: its slides, and the text nodes WebKit showed as the page
/// loaded (`slide`, `text`, `dynamic` when a script changed it while the page moved). The core
/// lines the page's static text up with these to decide what can be edited in the file.
struct ForeignFound {
    var slides: [Slide]
    /// The text WebKit showed, or nil when the page was not measured (too much text): such a
    /// page opens for presenting with the usual notice, not as one with no safe text.
    var texts: [[String: Any]]? = []
}
