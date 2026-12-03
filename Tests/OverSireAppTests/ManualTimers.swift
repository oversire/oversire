import Foundation

/// Timers that a test fires by hand. Give `after` to `ProjectStore.after`. The time is virtual.
final class ManualTimers: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [(due: TimeInterval, block: () -> Void)] = []
    private var clock: TimeInterval = 0

    /// The timers that did not fire yet.
    var pending: Int { lock.withLock { list.count } }

    func after(_ seconds: TimeInterval, _ wall: Bool, _ block: @escaping () -> Void) {
        lock.withLock { list.append((clock + max(0, seconds), block)) }
    }

    /// Fires the timers that are due within `seconds` from now, in order. Returns how many fired.
    /// A timer that a fired block makes waits for the next call.
    @MainActor @discardableResult
    func fire(through seconds: TimeInterval) -> Int {
        let due = lock.withLock { () -> [() -> Void] in
            let end = clock + seconds
            let now = list.filter { $0.due <= end }.sorted { $0.due < $1.due }
            list.removeAll { $0.due <= end }
            if end.isFinite { clock = end }
            return now.map(\.block)
        }
        due.forEach { $0() }
        return due.count
    }

    /// Fires each timer that exists now.
    @MainActor @discardableResult
    func fireAll() -> Int { fire(through: .infinity) }
}

/// A wall clock that the test moves. Give `{ clock.now }` to a `now` seam.
final class WallClock: @unchecked Sendable {
    private let lock = NSLock()
    private var date: Date

    init(_ start: Date = Date()) { date = start }

    var now: Date { lock.withLock { date } }

    func advance(_ seconds: TimeInterval) { lock.withLock { date = date.addingTimeInterval(seconds) } }
}
