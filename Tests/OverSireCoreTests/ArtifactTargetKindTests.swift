import XCTest
@testable import OverSireCore

/// The target of a copy (OVERSIRE-686): mac, trebi, or claude:<name>.
final class ArtifactTargetKindTests: XCTestCase {
    func testParses() {
        XCTAssertEqual(ArtifactTargetKind("mac"), .mac)
        XCTAssertEqual(ArtifactTargetKind("trebi"), .trebi)
        XCTAssertEqual(ArtifactTargetKind("claude:btd"), .claude("btd"))
        XCTAssertEqual(ArtifactTargetKind("claude:a"), .claude("a"))
        XCTAssertEqual(ArtifactTargetKind("claude:btd-2"), .claude("btd-2"))
        XCTAssertEqual(ArtifactTargetKind("claude:" + String(repeating: "a", count: 48)), .claude(String(repeating: "a", count: 48)))
    }

    func testRefuses() {
        for raw in ["claude:BTD", "claude:", "claude:login", "cloud", "", "claude:a_b", "claude:a/b", "claude:-a"] {
            XCTAssertNil(ArtifactTargetKind(raw), raw)
        }
        XCTAssertNil(ArtifactTargetKind("claude:" + String(repeating: "a", count: 49)))
    }

    func testRaw() {
        XCTAssertEqual(ArtifactTargetKind.mac.raw, "mac")
        XCTAssertEqual(ArtifactTargetKind.trebi.raw, "trebi")
        XCTAssertEqual(ArtifactTargetKind.claude("btd").raw, "claude:btd")
        for raw in ["mac", "trebi", "claude:btd"] {
            XCTAssertEqual(ArtifactTargetKind(raw)?.raw, raw)
        }
    }
}
