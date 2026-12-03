import OverSireTestKit
import XCTest

extension XCTestCase {
    /// Waits until `ok` holds, or fails after the timeout. `ok` runs on the main actor, as the stores do.
    func until(_ what: String = "", timeout: Duration = .seconds(3), file: StaticString = #filePath, line: UInt = #line,
               _ ok: @MainActor () async -> Bool) async {
        if await Wait.until(timeout: timeout, isolation: MainActor.shared, ok) { return }
        XCTFail("timeout: \(what)", file: file, line: line)
    }

    /// Lets the main queue and the tasks that wait run. A call that would start has started after it.
    func flush() async {
        for _ in 0..<20 {
            await MainActor.run {}
            await Task.yield()
        }
    }
}
