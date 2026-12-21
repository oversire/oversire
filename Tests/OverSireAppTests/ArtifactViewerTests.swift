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
        // With a new daemon, live is the stable link itself (OVERSIRE-1116).
        XCTAssertEqual(ArtifactViewerWindow.url(for: row(live: "http://127.0.0.1:7690/artifacts/t"), version: nil, thisMachine: "mbp")?.absoluteString,
                       "http://127.0.0.1:7690/artifacts/t")
    }

    /// OVERSIRE-1116: the popup says "Latest" in place of "Live draft", and shows the label of a version.
    func testPopupTitlesSayLatestAndLabel() {
        let v5 = ArtifactVersion(n: 5, at: at, by: "you", files: 4, bytes: 10, tier: "A", label: "snapshot")
        let v4 = ArtifactVersion(n: 4, at: at, by: "claude", files: 4, bytes: 10, tier: "A")
        XCTAssertEqual(ArtifactViewerWindow.popupTitles([v5, v4]), ["Latest", "v5 · snapshot", "v4"])
        XCTAssertEqual(ArtifactViewerWindow.popupTitles([]), ["Latest"])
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

    // MARK: Tailnet link (OVERSIRE-1006)

    func testViewerTailnetButtonOffWithNoVersion() {
        let w = ArtifactViewerWindow(row: row(), client: nil)
        w.load = { _, _ in }
        w.showWindow(nil)
        XCTAssertFalse(w.tailnetEnabled, "the latest state of an artifact with no version has nothing to share")
        XCTAssertEqual(w.tailnetGate, "Save a version first")
    }

    func testViewerTailnetButtonOnWithAVersion() {
        var r = row()
        r.copy = ArtifactCopy(target: "mac", state: .published, version: 3, at: at)
        let w = ArtifactViewerWindow(row: r, client: nil)
        w.load = { _, _ in }
        w.showWindow(nil)
        XCTAssertTrue(w.tailnetEnabled)
        XCTAssertNil(w.tailnetGate)
    }

    // MARK: Downloads (OVERSIRE-1001)

    func testDownloadPolicyAction() {
        XCTAssertEqual(DownloadPolicy.action(shouldDownload: true), .download)
        XCTAssertEqual(DownloadPolicy.action(shouldDownload: false), .allow)
    }

    func testDownloadPolicyResponse() {
        XCTAssertEqual(DownloadPolicy.response(canShow: true, attachment: true), .download)
        XCTAssertEqual(DownloadPolicy.response(canShow: false, attachment: false), .download)
        XCTAssertEqual(DownloadPolicy.response(canShow: true, attachment: false), .allow)
    }

    func testDownloadsDestinationAndSaved() async throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("oversire-dl-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var saved: [URL] = []
        let d = ArtifactDownloads(destination: { name in dir.appendingPathComponent(name) },
                                  saved: { saved.append($0) }, failed: { _ in })
        // An existing file is replaced.
        let file = dir.appendingPathComponent("ui-preview-v2.pdf")
        try Data("old".utf8).write(to: file)
        let url = await d.file(named: "ui-preview-v2.pdf")
        XCTAssertEqual(url, file)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        d.finish(at: file)
        XCTAssertEqual(saved, [file])
    }

    func testDownloadsCancel() async {
        var saved: [URL] = []
        let d = ArtifactDownloads(destination: { _ in nil }, saved: { saved.append($0) }, failed: { _ in })
        let url = await d.file(named: "ui-preview-v2.pdf")
        XCTAssertNil(url)
        XCTAssertTrue(saved.isEmpty)
    }

    func testSavedBarShowsNameAndReveal() {
        var revealed: [URL] = []
        let w = ArtifactViewerWindow(row: row(), client: nil)
        w.load = { _, _ in }
        w.reveal = { revealed.append($0) }
        let file = URL(fileURLWithPath: "/Users/fritz/Downloads/ui-preview-v2.pdf")
        w.showSaved(file)
        XCTAssertEqual(w.savedName, "Saved ui-preview-v2.pdf")
        XCTAssertTrue(w.revealVisible)
        w.revealNow()
        XCTAssertEqual(revealed, [file])
    }

    func testFailedDownloadShowsError() {
        let w = ArtifactViewerWindow(row: row(), client: nil)
        w.load = { _, _ in }
        w.downloadFailed("The file could not be saved.")
        XCTAssertEqual(w.errorShown, "The file could not be saved.")
    }
}
