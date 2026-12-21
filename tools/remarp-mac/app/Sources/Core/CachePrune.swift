import Foundation

/// One removable unit of an on-disk cache: the files that go together and when it was last used.
struct CacheEntry: Equatable {
    let urls: [URL]
    let bytes: Int
    let used: Date
}

/// The pruning rule shared by the home cover cache and the editor thumbnail cache. Foundation
/// only, so the Core-only checks compile it too.
enum CachePrune {
    /// The entries to delete: every entry unused for `maxAge`, then the least recently used
    /// until both the count and the byte total fit their caps.
    static func expired(_ entries: [CacheEntry], now: Date, maxAge: TimeInterval,
                        maxCount: Int, maxBytes: Int) -> [CacheEntry] {
        let cutoff = now.addingTimeInterval(-maxAge)
        var remove = entries.filter { $0.used < cutoff }
        var keep = entries.filter { $0.used >= cutoff }.sorted { $0.used > $1.used }
        var bytes = keep.reduce(0) { $0 + $1.bytes }
        while !keep.isEmpty, keep.count > maxCount || bytes > maxBytes {
            let oldest = keep.removeLast()
            bytes -= oldest.bytes
            remove.append(oldest)
        }
        return remove
    }

    static func delete(_ entries: [CacheEntry]) {
        for entry in entries {
            for url in entry.urls { try? FileManager.default.removeItem(at: url) }
        }
    }

    /// Allocated bytes of a file, or of every file under a directory.
    static func size(of url: URL) -> Int {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .totalFileAllocatedSizeKey, .fileSizeKey]
        guard let values = try? url.resourceValues(forKeys: keys) else { return 0 }
        guard values.isDirectory == true else { return values.totalFileAllocatedSize ?? values.fileSize ?? 0 }
        guard let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys)) else { return 0 }
        var total = 0
        for case let child as URL in walker {
            guard let child = try? child.resourceValues(forKeys: keys), child.isDirectory != true else { continue }
            total += child.totalFileAllocatedSize ?? child.fileSize ?? 0
        }
        return total
    }

    static func modified(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
    }

    /// Mark an entry as used now, for least-recently-used pruning.
    static func touch(_ url: URL, now: Date = Date()) {
        try? FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: url.path)
    }
}
