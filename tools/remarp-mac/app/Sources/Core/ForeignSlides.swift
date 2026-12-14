import Foundation

/// Finding the slides of an HTML deck Remarp did not build needs WebKit (the adapter in
/// app/compat.js reads what is shown). The core layer only holds the hook; the app sets it to
/// `ForeignProbe.slides` at launch, and checks set it themselves. Unset, such a deck is refused.
enum ForeignSlides {
    static let refusal = "이 HTML에서 슬라이드를 찾지 못해 발표할 수 없습니다."
    @MainActor static var probe: ((URL) async -> [Slide]?)?

    static func find(at url: URL) async -> [Slide]? {
        guard let probe = await probe else { return nil }
        return await probe(url)
    }
}
