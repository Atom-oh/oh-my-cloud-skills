import Foundation
import os

/// Home loading timings for Console and Instruments. Logs carry no email, customer name or token;
/// a slug is private. Watch with:
///   log stream --level info --predicate 'subsystem == "studio.reactive.presenter" AND category == "home"'
enum HomeMetrics {
    static let subsystem = "studio.reactive.presenter"
    static let log = Logger(subsystem: subsystem, category: "home")
    static let signposter = OSSignposter(subsystem: subsystem, category: "home")

    static func milliseconds(since start: TimeInterval) -> Int {
        Int(((ProcessInfo.processInfo.systemUptime - start) * 1000).rounded())
    }
}

/// One catalog load of the gallery, from `reload()` until the catalog request has finished and its
/// visible covers are ready (`visibleDone`). Times are milliseconds since the load started.
struct HomeLoadMetrics {
    enum Source: String { case memory, disk, render }
    var started: TimeInterval?
    var firstRows: Int?
    var firstRowsSource: String?
    var complete: Int?
    var visibleDone: Int?
    /// When rows first showed, and how long their covers then took. `visibleDone` also counts the
    /// catalog request and the time another home section was open.
    var shown: TimeInterval?
    var visibleReady: Int?
    var visibleCount = 0
    var covers: [Source: Int] = [:]
    /// Rows whose cover arrived from disk or a render during this load.
    var found = Set<HomePublication.Identity>()

    var summary: [String: Any] {
        var result: [String: Any] = ["covers": Dictionary(uniqueKeysWithValues: covers.map { ($0.key.rawValue, $0.value) })]
        if let firstRows { result["firstRowsMs"] = firstRows }
        if let firstRowsSource { result["firstRowsSource"] = firstRowsSource }
        if let complete { result["completeMs"] = complete }
        if let visibleReady { result["visibleReadyMs"] = visibleReady }
        if let visibleDone { result["visibleDoneMs"] = visibleDone; result["visibleCount"] = visibleCount }
        return result
    }
}
