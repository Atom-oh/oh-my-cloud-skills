// The display timer can stop firing while macOS is asleep. Only instants own time.
struct SessionClock {
    private var started: ContinuousClock.Instant?
    private var accumulated: Duration = .zero

    init(now: ContinuousClock.Instant = .now) { started = now }
    var paused: Bool { started == nil }
    var elapsed: Duration { elapsed(at: .now) }

    func elapsed(at now: ContinuousClock.Instant) -> Duration {
        accumulated + (started?.duration(to: now) ?? .zero)
    }
    mutating func toggle(at now: ContinuousClock.Instant = .now) {
        if let start = started {
            accumulated += start.duration(to: now)
            started = nil
        } else {
            started = now
        }
    }
}
