@main struct ClockCheck {
    static func main() {
        let start = ContinuousClock.now
        var clock = SessionClock(now: start)
        let later = start.advanced(by: .seconds(7200))
        precondition(clock.elapsed(at: later) == .seconds(7200))
        clock.toggle(at: later)
        let resumed = later.advanced(by: .seconds(1800))
        precondition(clock.paused && clock.elapsed(at: resumed) == .seconds(7200))
        clock.toggle(at: resumed)
        precondition(clock.elapsed(at: resumed.advanced(by: .seconds(17))) == .seconds(7217))
        print("Session clock passed")
    }
}
