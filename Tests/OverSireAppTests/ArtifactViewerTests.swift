import OverSireCore
import XCTest
@testable import OverSireApp

/// The viewer window of an artifact (OVERSIRE-977).
@MainActor
final class ArtifactViewerTests: XCTestCase {
    private let at = Date(timeIntervalSince1970: 1_800_000_000)

    private func row(machine: String = "mbp", live: String? = "http://127.0.0.1:7690/artifacts/t/live",
                     local: String = "http://127.0.0.1:7690/artifacts/t") -> ArtifactRow {
        ArtifactRow(id: "ui-preview-7k2q", name: "ui-preview", tickets: ["FRITZ-17"], machine: machine, kind: "html", tier: "A", latest: 0,
                    target: "mac", local: local, comments: 0, updatedAt: at,
                    draft: ArtifactDraft(files: 1, bytes: 10, at: at), live: live)
    }

    func testURLChoice() {
        let r = row()
        XCTAssertEqual(ArtifactViewerWindow.url(for: r, version: nil, thisMachine: "mbp")?.absoluteString,
                       "http://127.0.0.1:7690/artifacts/t/live")
        let v = ArtifactVersion(n: 3, at: at, by: "claude", files: 2, bytes: 10, tier: "A", local: "http://127.0.0.1:7690/artifacts/v3")
        XCTAssertEqual(ArtifactViewerWindow.url(for: r, version: v, thisMachine: "mbp")?.absoluteString,
                       "http://127.0.0.1:7690/artifacts/v3")
        // With no draft, the stable link of This Mac.
        let noDraft = row(live: nil)
        XCTAssertEqual(ArtifactViewerWindow.url(for: noDraft, version: nil, thisMachine: "mbp")?.absoluteString,
                       "http://127.0.0.1:7690/artifacts/t")
        // A row with no link gives nil.
        let noLink = row(live: nil, local: "")
        XCTAssertNil(ArtifactViewerWindow.url(for: noLink, version: nil, thisMachine: "mbp"))
    }

    func testLoopbackOfOtherMachineIsNil() {
        XCTAssertNil(ArtifactViewerWindow.url(for: row(machine: "mba"), version: nil, thisMachine: "mbp"))
        var remote = row(machine: "mba")
        remote.live = "http://mba.local:7690/artifacts/t/live"
        XCTAssertEqual(ArtifactViewerWindow.url(for: remote, version: nil, thisMachine: "mbp")?.absoluteString,
                       "http://mba.local:7690/artifacts/t/live")
    }

    func testOpenInBrowserUsesSameURL() {
        var opened: [URL] = []
        let w = ArtifactViewerWindow(row: row(), client: nil)
        w.thisMachine = "mbp"
        w.open = { opened.append($0) }
        w.load = { _, _ in }
        w.showWindow(nil)
        XCTAssertEqual(w.current?.absoluteString, "http://127.0.0.1:7690/artifacts/t/live")
        w.openInBrowserNow()
        XCTAssertEqual(opened.map(\.absoluteString), ["http://127.0.0.1:7690/artifacts/t/live"])
    }
}
