import Foundation

public enum Wait {
    /// Calls `ok` until it gives true or the timeout ends. Returns the last result.
    /// It yields first, so a fast signal does not pay for a sleep.
    public static func until(
        timeout: Duration = .seconds(3), every: Duration = .milliseconds(1),
        isolation: isolated (any Actor)? = #isolation, _ ok: () async -> Bool
    ) async -> Bool {
        let end = ContinuousClock.now + timeout
        repeat {
            for _ in 0..<20 {
                if await ok() { return true }
                await Task.yield()
            }
            if await ok() { return true }
            try? await Task.sleep(for: every)
        } while ContinuousClock.now < end
        return await ok()
    }
}
