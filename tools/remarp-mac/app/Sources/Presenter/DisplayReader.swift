import CoreGraphics

/// Reads which displays mirror each other, and picks where the slide and the notes go. The checks
/// replace the CoreGraphics calls, because a CI Mac has one display.
struct DisplayReader {
    var isBuiltin: (CGDirectDisplayID) -> Bool = { CGDisplayIsBuiltin($0) != 0 }
    var isInMirrorSet: (CGDirectDisplayID) -> Bool = { CGDisplayIsInMirrorSet($0) != 0 }
    /// The display this one copies; null for the source of a mirror set and for a separate display.
    var source: (CGDirectDisplayID) -> CGDirectDisplayID = { CGDisplayMirrorsDisplay($0) }
    /// Every connected display, including the copies that NSScreen leaves out.
    var online: () -> [CGDirectDisplayID] = {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16), count: UInt32 = 0
        guard CGGetOnlineDisplayList(UInt32(ids.count), &ids, &count) == .success else { return [] }
        return Array(ids.prefix(Int(count)))
    }

    /// The same picture is on another display, so the audience may see it: never show notes there.
    func isMirrored(_ id: CGDirectDisplayID) -> Bool {
        isInMirrorSet(id) || source(id) != kCGNullDirectDisplay || online().contains { source($0) == id }
    }

    /// Indexes into `ids`: the presenter's display (the built-in one, or the first) and the first
    /// display with a different picture. Projectors that mirror only each other count as one.
    func roles(_ ids: [CGDirectDisplayID]) -> (home: Int, external: Int?)? {
        guard !ids.isEmpty else { return nil }
        func picture(_ id: CGDirectDisplayID) -> CGDirectDisplayID {
            let from = source(id)
            return from == kCGNullDirectDisplay ? id : from
        }
        let home = ids.firstIndex(where: isBuiltin) ?? 0
        return (home, ids.indices.first { picture(ids[$0]) != picture(ids[home]) })
    }
}
