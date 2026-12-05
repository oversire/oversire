import XCTest
import OverSireCore
import OverSireTestKit
@testable import GitHubKit
@testable import CodeHostGitHub

/// The files of a pull request, from `repos/{repo}/pulls/{n}/files`.
final class GitHubChangeFilesTests: XCTestCase {
    var gh: ReplayGH!
    var host: GitHubCodeHost!

    override func setUp() {
        gh = ReplayGH()
        host = GitHubCodeHost(owner: "acme", repos: ["acme/app"], client: GitHubClient(commands: gh, http: NoHTTP(), gh: "/bin/sh"))
    }

    private func change(_ repo: String = "acme/app", _ n: Int = 7) -> ChangeRef {
        ChangeRef(repo: host.repoRef(repo), number: n, url: URL(string: "https://github.com/\(repo)/pull/\(n)")!)
    }

    private func row(_ name: String, patch: String? = "@@ -1 +1 @@\n-a\n+b") -> String {
        let p = patch.map { #","patch":"\#($0.replacingOccurrences(of: "\n", with: "\\n"))""# } ?? ""
        return #"{"filename":"\#(name)","status":"modified","additions":1,"deletions":1\#(p)}"#
    }

    func testPagesUntilShortPage() async throws {
        let first = "[" + (0..<100).map { row("f\($0).txt") }.joined(separator: ",") + "]"
        let second = "[" + (100..<103).map { row("f\($0).txt") }.joined(separator: ",") + "]"
        gh.on("GET", "repos/acme/app/pulls/7/files?per_page=100&page=1", answer("200 OK", first))
        gh.on("GET", "repos/acme/app/pulls/7/files?per_page=100&page=2", answer("200 OK", second))
        let files = try await host.files(change())
        XCTAssertEqual(files.count, 103)
        XCTAssertEqual(files.last?.path, "f102.txt")
        XCTAssertEqual(gh.calls.count, 2)
    }

    func testMapsStatusAndRename() async throws {
        let body = """
        [{"filename":"gone.txt","status":"removed","additions":0,"deletions":4,"patch":"@@ -1,4 +0,0 @@\\n-a\\n-b\\n-c\\n-d"},
         {"filename":"new/name.txt","previous_filename":"old/name.txt","status":"renamed","additions":1,"deletions":0,"patch":"@@ -1 +1,2 @@\\n a\\n+b"},
         {"filename":"copy.txt","previous_filename":"orig.txt","status":"copied","additions":1,"deletions":0,"patch":"@@ -0,0 +1 @@\\n+a"},
         {"filename":"logo.png","status":"added","additions":0,"deletions":0},
         {"filename":"big.json","status":"modified","additions":9000,"deletions":2},
         {"filename":"mode.sh","status":"changed","additions":0,"deletions":0,"patch":""}]
        """
        gh.on("GET", "repos/acme/app/pulls/7/files?per_page=100&page=1", answer("200 OK", body))
        let files = try await host.files(change())
        XCTAssertEqual(gh.calls.count, 1)
        XCTAssertEqual(files.map(\.status), [.deleted, .renamed, .added, .added, .modified, .modified])
        XCTAssertEqual(files[0].removed, 4)
        XCTAssertEqual(files[1].oldPath, "old/name.txt")
        XCTAssertNil(files[2].oldPath, "only a rename has an old path")
        XCTAssertTrue(files[3].binary && files[3].patch == nil, "no patch and no lines is binary")
        XCTAssertTrue(!files[4].binary && files[4].patch == nil, "a large file has lines, so it is not binary")
        XCTAssertFalse(files[5].binary)
    }

    func testErrorsOfTheClient() async {
        gh.on("GET", "repos/acme/app/pulls/7/files?per_page=100&page=1", answer("404 Not Found", #"{"message":"Not Found"}"#))
        do { _ = try await host.files(change()); XCTFail("no error") } catch { XCTAssertEqual(error as? ProviderError, .notFound) }
    }

    /// An answer that `gh api -i` recorded for a small merged pull request.
    func testReplayFixture() async throws {
        let runner = ReplayCommandRunner(dir: fixtureDir("github"), record: false)
        let bin = FileManager.default.temporaryDirectory.appendingPathComponent("oversire-gh-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: bin) }
        let ghBin = bin.appendingPathComponent("gh")
        try Data("#!/bin/sh\nexit 1\n".utf8).write(to: ghBin)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ghBin.path)
        let replay = GitHubCodeHost(owner: "oversire", client: GitHubClient(commands: runner, http: NoHTTP(), gh: ghBin.path))
        let ref = ChangeRef(repo: replay.repoRef("oversire/oversire"), number: 13, url: URL(string: "https://github.com/oversire/oversire/pull/13")!)
        let files = try await replay.files(ref)
        XCTAssertEqual(runner.missing, [])
        XCTAssertEqual(files.count, 3)
        XCTAssertEqual(files.reduce(0) { $0 + $1.added }, 11)
        XCTAssertEqual(files.reduce(0) { $0 + $1.removed }, 2)
        for f in files {
            let d = FileDiff.parse(patch: f.patch, repo: "oversire", path: f.path, status: f.status, binary: f.binary)
            XCTAssertFalse(d.hunks.isEmpty, f.path)
            XCTAssertEqual(d.hunks.flatMap(\.lines).filter { $0.kind == .add }.count, f.added, f.path)
            XCTAssertEqual(d.hunks.flatMap(\.lines).filter { $0.kind == .del }.count, f.removed, f.path)
        }
    }
}
