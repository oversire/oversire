import OverSireAI
import OverSireCore
import XCTest
@testable import OverSireApp

/// Each action has one CLI decision (OVERSIRE-652). `OVERSIRE_WRITE_CONTRACT=1` writes Contract/schema/cli-access.json again.
final class AppActionsParityTests: XCTestCase {
    /// The vendor calls are not in the catalog.
    static let vendorKinds: [String: ActionKind] = [
        "vendor.list": .read, "vendor.skill": .read, "vendor.run": .change, "vendor.install": .change, "vendor.remove": .change,
    ]

    /// The actions that the app runs. The daemon runs an action with no body, and its command is checked in `cli`.
    static var kinds: [String: ActionKind] {
        var k = Dictionary(TestAppData().actions.all.filter { $0.perform != nil }.map { ($0.id, $0.kind) }, uniquingKeysWith: { a, _ in a })
        k.merge(vendorKinds) { a, _ in a }
        return k
    }

    /// The sets keep the id of an action that moved to the daemon. Here they skip it.
    static var decided: [String] {
        let ids = kinds
        return (Array(AppCalls.allowed) + Array(AppCalls.humanOnly) + Array(AppCalls.excluded.keys)).filter { ids[$0] != nil }
    }

    func testEachActionHasADecision() {
        let ids = Set(Self.kinds.keys)
        XCTAssertEqual(Set(Self.decided), ids)
        XCTAssertEqual(Self.decided.count, Set(Self.decided).count, "An action has two decisions: \(Dictionary(grouping: Self.decided, by: { $0 }).filter { $1.count > 1 }.keys.sorted())")
        XCTAssertEqual(Set(VendorCalls.actions), Set(Self.vendorKinds.keys))
    }

    func testExcludedHaveReasons() {
        for (id, reason) in AppCalls.excluded { XCTAssertFalse(reason.trimmingCharacters(in: .whitespaces).isEmpty, id) }
    }

    /// S9 of OVERSIRE-652: each action has a command or a real reason.
    func testNoGapsLeft() {
        XCTAssertEqual(AppCalls.excluded.filter { $0.value.hasPrefix("gap:") }.keys.sorted(), [])
    }

    func testOutwardNeedsAGuard() {
        let kinds = Self.kinds
        for id in AppCalls.allowed where kinds[id] == .outward { XCTAssertTrue(AppCalls.guarded.contains(id), "\(id) is outward: guard it or make it humanOnly") }
        for id in AppCalls.guarded { XCTAssertTrue(AppCalls.allowed.contains(id), "\(id) is guarded but not allowed") }
    }

    func testContractListMatches() throws {
        let kinds = Self.kinds
        let decisions: [(String, String)] = (AppCalls.allowed.map { ($0, "allowed") } + AppCalls.humanOnly.map { ($0, "humanOnly") } + AppCalls.excluded.keys.map { ($0, "excluded") })
            .filter { kinds[$0.0] != nil }
        let actions: [[String: Any]] = try decisions.sorted { $0.0 < $1.0 }.map { id, cli in
            var o: [String: Any] = ["id": id, "kind": try XCTUnwrap(kinds[id], "\(id) is not in the catalog").rawValue, "cli": cli]
            if let reason = AppCalls.excluded[id] { o["reason"] = reason }
            if AppCalls.stayOnThisMac.contains(id) { o["thisMac"] = true }
            return o
        }
        let doc: [String: Any] = [
            "$schema": "https://json-schema.org/draft/2020-12/schema",
            "$id": "https://oversire.dev/contract/cli-access.json",
            "title": "OverSire CLI access",
            "description": "The decision for each action of the app catalog (OVERSIRE-652): allowed (any caller), humanOnly (a human only) or excluded (no command, with a reason). The cli tests read this list. AppActionsParityTests writes it: OVERSIRE_WRITE_CONTRACT=1. thisMac marks an action that a daemon with no app keeps on its Mac (OVERSIRE-1027).",
            "x-oversire-schema": 1,
            "$defs": [
                "Access": [
                    "type": "object",
                    "required": ["id", "kind", "cli"],
                    "additionalProperties": false,
                    "properties": [
                        "id": ["type": "string"],
                        "kind": ["enum": ["read", "change", "outward", "settings"]],
                        "cli": ["enum": ["allowed", "humanOnly", "excluded"]],
                        "reason": ["type": "string"],
                        "thisMac": ["type": "boolean", "description": "The action is about the app or the setup of the Mac where the command runs. A daemon with no app keeps it on its Mac (OVERSIRE-1027)."],
                    ],
                ],
            ],
            "type": "object",
            "required": ["actions"],
            "properties": ["actions": ["type": "array", "items": ["$ref": "#/$defs/Access"]]],
            "actions": actions,
        ]
        let json = try JSONSerialization.data(withJSONObject: doc, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        // Foundation prints `"key" : value`. The other schema files print `"key": value`.
        let data = Data((String(decoding: json, as: UTF8.self).replacingOccurrences(of: "\" : ", with: "\": ") + "\n").utf8)
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Contract/schema/cli-access.json").standardized
        if ProcessInfo.processInfo.environment["OVERSIRE_WRITE_CONTRACT"] == "1" {
            try data.write(to: url)
            return
        }
        let have = try Data(contentsOf: url)
        XCTAssertEqual(String(decoding: have, as: UTF8.self), String(decoding: data, as: UTF8.self), "Run OVERSIRE_WRITE_CONTRACT=1 swift test --filter AppActionsParityTests")
    }
}
