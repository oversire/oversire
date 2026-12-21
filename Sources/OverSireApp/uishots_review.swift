import Cocoa
import OverSireCore

// ─── --uishots: reviews ──────────────────────────────────────────────────────
// Sample reviews on two machines (OVERSIRE-371, OVERSIRE-372). The app does not link the test kit,
// so the samples go straight into REVIEWS, with no daemon reads.

/// A fake Arbor host for the samples. The hubs of the shots do not run.
struct ShotArborHost: ArborHosting {
    let base: ArborBase?
    let refusal: String?
    func arbor() async -> (base: ArborBase?, refusal: String?) { (base, refusal) }
}

extension UIShots {
    /// review:list, changes, select, menu, split, wrap, plan, submit, approve, merge, conflict or empty.
    /// max: the large view with the file panel (OVERSIRE-440, OVERSIRE-461). max-nofiles: the large view with the file panel hidden.
    /// switch: the file switch from the path, in the large view.
    /// full: a full diff with fold buttons. expand: the same after "Show 20 lines below". old-daemon: a partial diff (OVERSIRE-441).
    /// steps: the second change of a full diff is the current change. ruler: the full file in the large view, with the ruler (OVERSIRE-442).
    /// viewed: the large view of a file that changed since it was viewed, with Next. unviewed: the Viewed chip hides the viewed files (OVERSIRE-447).
    /// diff-failed: the diff of cli/review/routes.go did not load, try 2 of 3 (OVERSIRE-462). diff-stale: a new read failed and the old diff shows.
    /// refresh-menu: the ▾ menu of the toolbar with the failed diff, and the dot on the button.
    /// long: a file of 4000 lines, with the widest line at line 3938 (OVERSIRE-439).
    /// stale and stale-list: the last read of mba failed 3 h after its last good read (OVERSIRE-424).
    /// The file panel (OVERSIRE-386): files (list view), search, filters (one repo, no changed files), pending (the popover) and hover.
    /// fold-list, fold-changes, fold-child, fold-off: the review of OVERSIRE-589 with the groups of its sub-items (OVERSIRE-591).
    /// fold-merge and fold-submit: the merge and submit sheets of that review (OVERSIRE-592).
    /// merged-local: the Changes tab of a merged local review, read only. merged-overview: the Landed card of its item.
    /// merged-many: the Changes tab of a merged review in 4 repos, with one compact row for each repo (OVERSIRE-678).
    /// merged-pr: the Changes tab of a merged pull request review, with the files from GitHub (OVERSIRE-676).
    func reviewState(_ scene: String, in w: AppWindow) {
        if scene.hasPrefix("fold-") { return foldState(scene, in: w) }
        if scene == "arbor" || scene == "arbor-off" {
            Self.seedFold(on: true)
            let base = ArborBase(machine: "mba", url: URL(string: "http://127.0.0.1:7691")!)
            if let d = REVIEWS.review("OVERSIRE-589", kind: .code).flatMap({ REVIEWS.desk($0) }) {
                if scene == "arbor" {
                    d.arbor = base
                    d.arborHost = ShotArborHost(base: base, refusal: nil)
                } else {
                    d.arborRefusal = "Arbor is off on mba."
                    d.arborHost = ShotArborHost(base: nil, refusal: "Arbor is off on mba.")
                }
            }
            w.router.go(.item("OVERSIRE-589", .changes))
            return
        }
        if scene == "merged-arbor" {
            Self.seedMerged()
            let base = ArborBase(machine: "mba", url: URL(string: "http://127.0.0.1:7691")!)
            if let d = REVIEWS.review("FRITZ-21", kind: .code).flatMap({ REVIEWS.desk($0) }) {
                d.arbor = base
                d.arborHost = ShotArborHost(base: base, refusal: nil)
            }
            w.router.go(.item("FRITZ-21", .changes))
            return
        }
        if scene == "merged-pr" {
            Self.seedMergedPR()
            w.router.go(.item("FRITZ-22", .changes))
            return
        }
        if scene.hasPrefix("merged-") {
            Self.seedMerged(many: scene == "merged-many")
            w.router.go(.item("FRITZ-21", scene == "merged-overview" ? .overview : .changes))
            return
        }
        let failed = ["mba": ReviewHealth(read: Date().addingTimeInterval(-3 * 3600), error: "The request timed out.")]
        Self.seedReviews(empty: scene == "empty", health: scene.hasPrefix("stale") ? failed : [:], long: scene == "long" || scene == "old-daemon", full: ["full", "expand", "steps", "ruler", "viewed", "diff-stale"].contains(scene), stale: scene == "viewed")
        guard let code = REVIEWS.review("FRITZ-17", kind: .code).flatMap({ REVIEWS.desk($0) }),
              let plan = REVIEWS.review("OVERSIRE-349", kind: .plan).flatMap({ REVIEWS.desk($0) }) else {
            w.router.go(.work(.review))
            return
        }
        code.split = scene == "split"
        code.wrap = scene == "wrap"
        code.maximized = ["max", "max-nofiles", "switch", "ruler", "viewed"].contains(scene)
        code.maxFiles = scene != "max-nofiles"
        code.wholeFile = scene == "ruler"
        code.view = scene == "files" ? .list : .tree
        if scene == "search" { code.filter.query = "review" }
        if scene == "unviewed" { code.filter.hideViewed = true }
        if scene == "viewed" { code.file = "cli/review/routes.go" }
        if scene == "filters" {
            code.filter.repo = "oversire"
            code.filter.hidden = [.changed]
        }
        code.pick = scene == "changes" ? LinePick(repo: "oversire", path: "Sources/OverSireApp/review_tab.swift", side: .new, line: 41).click(43, side: .new, shift: true) : nil
        plan.block = scene == "plan" ? "risks" : nil
        if ["long", "full", "expand", "old-daemon", "steps", "ruler", "diff-failed", "diff-stale", "refresh-menu"].contains(scene) { code.file = "cli/review/routes.go" }
        if let f = code.files.first(where: { $0.id == "cli/review/routes.go" }) {
            let error = "The request timed out."
            switch scene {
            case "diff-failed", "refresh-menu": code.diffRead(f).seed(Read(error: error, tries: 2))
            case "diff-stale": code.diffRead(f).seed(Read(value: code.shownDiff(f), at: Date().addingTimeInterval(-4 * 60), error: error, tries: 1))
            default: break
            }
        }
        code.change = scene == "steps" || scene == "ruler" ? 1 : nil
        if scene == "expand", let f = code.files.first(where: { $0.id == "cli/review/routes.go" }),
           let g = code.fold(f)?.items(split: false, threads: []).lazy.compactMap({ i -> DiffGap? in if case .gap(let g) = i, g.edge == .middle { return g }; return nil }).first {
            _ = code.expand(f, g, .down)
        }
        switch scene {
        case "long":
            w.router.go(.item("FRITZ-17", .changes))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                guard let root = w.window?.contentView, let t = root.descendant({ $0 is DiffTableView }) as? DiffTableView else { return }
                t.scrollRowToVisible(t.numberOfRows - 1)
            }
        case "refresh-menu":
            w.router.go(.item("FRITZ-17", .changes))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                guard let more = (w.window?.toolbar?.items.first { $0.itemIdentifier.rawValue == "refresh" }?.view as? NSStackView)?.arrangedSubviews.last else { return }
                self.shootMenu(RefreshButton.menu(for: w.page?.parts ?? [], page: {}, everything: {}), under: more, name: "review-refresh-menu")
            }
        case "changes", "diff-failed", "diff-stale", "split", "wrap", "files", "search", "filters", "stale", "max", "max-nofiles", "viewed", "unviewed", "full", "expand", "old-daemon", "steps", "ruler": w.router.go(.item("FRITZ-17", .changes))
        case "switch":
            w.router.go(.item("FRITZ-17", .changes))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                guard let root = w.window?.contentView else { return }
                (root.descendant { $0 is DiffPanel } as? DiffPanel)?.showFiles()
            }
        case "select":
            w.router.go(.item("FRITZ-17", .changes))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                guard let root = w.window?.contentView else { return }
                (root.descendant { $0 is DiffTableView } as? DiffTableView)?.show(from: (row: 2, at: 4), to: (row: 5, at: 20))
                (root.descendant { $0 is PathHead } as? PathHead)?.showButton()
            }
        case "menu":
            w.router.go(.item("FRITZ-17", .changes))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                guard let root = w.window?.contentView, let row = root.descendant({ ($0 as? TreeRow)?.selected == true }) as? TreeRow,
                      let items = row.menuItems?() else { return }
                let menu = NSMenu()
                items.forEach { menu.addItem($0) }
                self.shootMenu(menu, under: row, name: "review-file-menu")
            }
        case "pending", "hover":
            w.router.go(.item("FRITZ-17", .changes))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                guard let root = w.window?.contentView else { return }
                if scene == "hover" {
                    (root.descendant { $0 is DiffTableView } as? DiffTableView)?.owner?.showPlus()
                } else {
                    (root.descendant { ($0 as? Chiplet)?.onClick != nil && ($0.accessibilityLabel() ?? "").contains("pending") } as? Chiplet)?.onClick?()
                }
            }
        case "plan": w.router.go(.item("OVERSIRE-349", .plan))
        case "submit", "approve", "merge":
            w.router.go(.item("FRITZ-17", .changes))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                if scene == "merge" {
                    ReviewMergeSheet(desk: code) {}.present(over: w.window)
                } else {
                    ReviewSubmitSheet(desk: code, verdict: scene == "approve" ? .approve : .requestChanges) { _ in }.present(over: w.window)
                }
            }
        case "conflict":
            w.router.go(.work(.review))
            if let s = REVIEWS.review("SLING-88", kind: .code), let d = REVIEWS.desk(s) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { ReviewMergeSheet(desk: d) {}.present(over: w.window) }
            }
        default: w.router.go(.work(.review))
        }
    }

    /// The sample rows and desks. They replace the rows of the last scene.
    static func seedReviews(empty: Bool = false, health: [String: ReviewHealth] = [:], long: Bool = false, full: Bool = false, stale: Bool = false) {
        REVIEWS.reads = false
        guard !empty else {
            REVIEWS.set([:], health: health)
            return
        }
        let now = Date()
        func ago(_ m: Double) -> Date { now.addingTimeInterval(-m * 60) }
        let tab = "Sources/OverSireApp/review_tab.swift"

        // FRITZ-17: code, round 1 answered, the agent handed off again. Two repos; the base of cli moved.
        let oversire = ReviewRepo(name: "oversire", branch: "fritz-17", base: "main", ahead: 3, added: 214, removed: 38, files: 3,
                                  commits: [ReviewCommit(sha: "4f1c2a9e", subject: "Review tab: group rows and counts"),
                                            ReviewCommit(sha: "9b7d01c3", subject: "Review tab: arrows move between rows"),
                                            ReviewCommit(sha: "c0ffee12", subject: "Answer review round 1")])
        let cli = ReviewRepo(name: "cli", branch: "fritz-17", base: "main", ahead: 1, behind: 2, added: 41, removed: 6, files: 1, merge: .rebase,
                             commits: [ReviewCommit(sha: "77aa31b0", subject: "review: list route")])
        let fritz = ReviewSummary(key: "FRITZ-17", kind: .code, title: "Review gate for agent work", machine: "mba", state: .ready, round: 1,
                                  pending: 1, root: "/Users/ada/src/oversire-workspace", group: "/Users/ada/src/oversire-workspace/.wt/fritz-17",
                                  repos: [oversire, cli], subitems: ["FRITZ-18", "FRITZ-19"],
                                  session: ReviewSession(id: "s_1", state: .idle, harness: "claude", canSend: true),
                                  note: "Fixed both comments of round 1. Tests pass.", readyAt: ago(14), updatedAt: ago(12))
        let files = [
            ReviewFile(repo: "oversire", path: tab, status: .added, added: 180, removed: 0),
            ReviewFile(repo: "oversire", path: "Sources/OverSireApp/work_page.swift", status: .modified, added: 22, removed: 30, viewed: true),
            ReviewFile(repo: "oversire", path: "Sources/OverSireApp/status_icon.swift", status: .modified, added: 12, removed: 8, viewedStale: true),
            ReviewFile(repo: "oversire", path: "Sources/OverSireApp/review_list.swift", status: .deleted, added: 0, removed: 64),
            ReviewFile(repo: "oversire", path: "Sources/OverSireCore/Review.swift", status: .added, added: 96, removed: 0),
            ReviewFile(repo: "oversire", path: "Tests/OverSireAppTests/ReviewTabTests.swift", status: .added, added: 58, removed: 0),
            ReviewFile(repo: "oversire", path: "docs/reviews.md", status: .modified, added: 14, removed: 2),
            ReviewFile(repo: "cli", path: "review/routes.go", status: .modified, added: 41, removed: 6, viewedStale: stale ? true : nil),
            ReviewFile(repo: "cli", path: "review/routes_test.go", status: .added, added: 33, removed: 0),
            ReviewFile(repo: "cli", path: "server/old_review.go", status: .deleted, added: 0, removed: 21),
        ]
        let comments = [
            ReviewComment(id: "c_00000001", key: "FRITZ-17", round: 1, state: .answered,
                          anchor: .code(repo: "oversire", path: tab, line: 22, side: .new), text: "Use the Okabe-Ito orange here, not red.",
                          reply: "Changed to Palette.warn, with the ◆ glyph.", createdAt: ago(80), answeredAt: ago(15)),
            ReviewComment(id: "c_00000002", key: "FRITZ-17", round: 1, state: .answered,
                          anchor: .code(repo: "oversire", path: tab, line: 36, from: 34, side: .new), text: "Say how many commits the base has.",
                          reply: "The rebase line now shows the count.", createdAt: ago(79), answeredAt: ago(15)),
            ReviewComment(id: "c_00000003", key: "FRITZ-17", round: 2, state: .pending,
                          anchor: .code(repo: "oversire", path: tab, line: 30, side: .new), excerpt: "    init(_ r: ReviewRepo) {",
                          text: "Add a doc comment: this is the merge of one repo, not the review.", createdAt: ago(3)),
        ]
        let rounds = [ReviewRound(n: 1, verdict: .requestChanges, count: 2, submittedAt: ago(78), delivery: .sent, session: "s_1",
                                  deliveredAt: ago(78), answeredAt: ago(15))]
        let diff = FileDiff(repo: "oversire", path: tab, status: .added, hunks: [
            DiffHunk(oldStart: 18, oldLines: 9, newStart: 18, newLines: 12, header: "struct ReviewMark: Hashable {", lines: [
                DiffLine(kind: .ctx, old: 18, new: 18, text: "    }"),
                DiffLine(kind: .ctx, old: 19, new: 19, text: ""),
                DiffLine(kind: .ctx, old: 20, new: 20, text: "    init(_ s: ReviewSummary) {"),
                DiffLine(kind: .ctx, old: 21, new: 21, text: "        switch s.state {"),
                DiffLine(kind: .del, old: 22, text: "        case .ready: self.init(\"◆\", Palette.bad, \"Your turn\")"),
                DiffLine(kind: .add, new: 22, text: "        case .ready: self.init(\"◆\", Palette.warn, \"Your turn\")"),
                DiffLine(kind: .ctx, old: 23, new: 23, text: "        case .waiting: self.init(\"●\", Palette.run, \"Agent working\")"),
                DiffLine(kind: .ctx, old: 24, new: 24, text: "        case .conflict: self.init(\"✕\", Palette.bad, \"Conflict\")"),
                DiffLine(kind: .ctx, old: 25, new: 25, text: "        case .merged: self.init(\"✓\", Palette.ok, \"Merged\")"),
                DiffLine(kind: .ctx, old: 26, new: 26, text: "        }"),
            ]),
            DiffHunk(oldStart: 28, oldLines: 6, newStart: 28, newLines: 16, header: "struct ReviewMark: Hashable {", lines: [
                DiffLine(kind: .ctx, old: 28, new: 28, text: ""),
                DiffLine(kind: .add, new: 29, text: "    /// The merge of a repo into its base."),
                DiffLine(kind: .add, new: 30, text: "    init(_ r: ReviewRepo) {"),
                DiffLine(kind: .add, new: 31, text: "        switch r.merge {"),
                DiffLine(kind: .add, new: 32, text: "        case .fastForward: self.init(\"✓\", Palette.ok, \"\\(r.base) fast-forward\")"),
                DiffLine(kind: .del, old: 29, text: "        case .rebase: self.init(\"▲\", Palette.warn, \"base moved\")"),
                DiffLine(kind: .add, new: 33, text: "        case .rebase: self.init(\"▲\", Palette.warn, \"\\(r.base) moved \\(r.behind)\")"),
                DiffLine(kind: .add, new: 34, text: "        case .conflict: self.init(\"✕\", Palette.bad, \"Conflict with \\(r.base)\")"),
                DiffLine(kind: .add, new: 35, text: "        }"),
                DiffLine(kind: .add, new: 36, text: "    }"),
                DiffLine(kind: .ctx, old: 30, new: 37, text: ""),
                DiffLine(kind: .ctx, old: 31, new: 38, text: "    func view(size: CGFloat = 12.5) -> NSTextField {"),
                DiffLine(kind: .del, old: 32, text: "        NSTextField.text(glyph, size: size, color: color)"),
                DiffLine(kind: .add, new: 39, text: "        let f = NSTextField.text(glyph, size: size, weight: .bold, color: color)"),
                DiffLine(kind: .add, new: 40, text: "        f.setAccessibilityLabel(word) // The word reads the state, so color is never the only signal. A long line shows the wrap toggle."),
                DiffLine(kind: .add, new: 41, text: "        return f"),
                DiffLine(kind: .ctx, old: 33, new: 42, text: "    }"),
                DiffLine(kind: .add, new: 43, text: ""),
            ]),
        ])
        let fritzDesk = ReviewDesk(detail: ReviewDetail(summary: fritz, files: files, comments: comments, rounds: rounds), diffs: [diff] + (long ? [longDiff] : []) + (full ? [fullDiff] : []))

        // OVERSIRE-349: a plan, version 2, with one answered round.
        let plan = ReviewSummary(key: "OVERSIRE-349", kind: .plan, title: "Runbooks: steps with gates", machine: "mba", state: .ready, round: 1,
                                 root: "/Users/ada/src/oversire-workspace", subitems: ["OVERSIRE-350", "OVERSIRE-351", "OVERSIRE-352"],
                                 session: ReviewSession(state: .ended, harness: "claude", canSend: false),
                                 note: "Split the editor into its own sub-item.", readyAt: ago(40), updatedAt: ago(40))
        let doc = PlanDoc(key: "OVERSIRE-349", version: 2, title: "Runbooks", blocks: [
            PlanBlock(id: "goal", heading: "Goal", markdown: "Run the work of an item as **steps**: plan, implement, review. A gate stops the run until you say go."),
            PlanBlock(id: "steps", heading: "Steps", markdown: "1. The daemon keeps each run in `<data>/runbooks/<run>.json`.\n2. Each step is a keyed session.\n3. An agent ends its step with `oversire step done`."),
            PlanBlock(id: "risks", heading: "Risks", markdown: "A daemon restart in a step. The run must find its session again, or mark the step *failed*."),
        ], subitems: [PlanSubitem(key: "OVERSIRE-350", title: "Engine and routes"), PlanSubitem(key: "OVERSIRE-351", title: "Runbook tab"),
                      PlanSubitem(title: "Runbook editor in Settings")])
        let planComments = [ReviewComment(id: "c_00000010", key: "OVERSIRE-349", round: 1, state: .answered, anchor: .plan(block: "steps"),
                                          text: "Name the file of each run.", reply: "Added the path.", createdAt: ago(120), answeredAt: ago(41))]
        let planDesk = ReviewDesk(detail: ReviewDetail(summary: plan, comments: planComments,
                                                       rounds: [ReviewRound(n: 1, verdict: .requestChanges, count: 1, submittedAt: ago(110), delivery: .newSession,
                                                                            deliveredAt: ago(110), answeredAt: ago(41))], plan: doc))

        // The other groups: the agent works on a round, and a conflict.
        let waiting = ReviewSummary(key: "TOWERTAIL-2", kind: .code, title: "Import the tower list", machine: "mini", state: .waiting, round: 2,
                                    unanswered: 3, root: "/Users/ada/src/towertail",
                                    repos: [ReviewRepo(name: "towertail", branch: "towertail-2", base: "main", ahead: 4, added: 96, removed: 12, files: 5)],
                                    session: ReviewSession(id: "s_9", state: .working, harness: "codex", canSend: true), readyAt: ago(30), updatedAt: ago(5))
        let conflict = ReviewSummary(key: "SLING-88", kind: .code, title: "Retry the S3 upload", machine: "mini", state: .conflict, round: 1,
                                     root: "/Users/ada/src/sling", group: "/Users/ada/src/sling/.wt/sling-88",
                                     repos: [ReviewRepo(name: "sling-cli", branch: "sling-88", base: "main", ahead: 2, behind: 5, added: 30, removed: 4, files: 2,
                                                        merge: .conflict, conflictFiles: ["core/s3.go"]),
                                             ReviewRepo(name: "sling-docs", branch: "sling-88", base: "main", ahead: 1, added: 8, files: 1)],
                                     readyAt: ago(200), updatedAt: ago(60))
        let older = ReviewSummary(key: "FRITZ-12", kind: .code, title: "Menu bar count of reviews", machine: "mini", state: .ready,
                                  root: "/Users/ada/src/oversire", repos: [ReviewRepo(name: "oversire", branch: "fritz-12", base: "main", ahead: 1, added: 9, removed: 2, files: 1)],
                                  session: ReviewSession(state: .ended, canSend: false), note: "One file. The count shows in the label.", readyAt: ago(300), updatedAt: ago(300))
        REVIEWS.set([
            "mba": ReviewsPage(reviews: [fritz, plan], notPushed: [NotPushed(root: "/Users/ada/src/oversire", repo: "oversire", base: "main", ahead: 4)]),
            "mini": ReviewsPage(reviews: [waiting, conflict, older]),
        ], health: health)
        for d in [fritzDesk, planDesk, ReviewDesk(detail: ReviewDetail(summary: conflict)), ReviewDesk(detail: ReviewDetail(summary: older))] { REVIEWS.put(d) }
    }

    /// FRITZ-21 on mba: a merged local review with a landed range that is not on origin. Its group folder is gone.
    /// many: 3 more repos landed too.
    static func seedMerged(many: Bool = false) {
        seedReviews()
        let now = Date()
        func ago(_ m: Double) -> Date { now.addingTimeInterval(-m * 60) }
        let landed = LandedRepo(name: "oversire", path: "/Users/ada/src/oversire", base: "main", branch: "fritz-21",
                                from: "829100e4b1c0a77d5e0c1f4f2d3b5a6978879aab", to: "dadb83a90e12c4f5a6b7c8d9e0f1a2b3c4d5e6f7", commits: 2,
                                files: 2, added: 41, removed: 6, mode: "fastForward", source: .merge,
                                ref: "refs/oversire/landed/fritz-21/oversire", web: "https://github.com/oversire/oversire", pushed: false)
        let repo = ReviewRepo(name: "oversire", branch: "fritz-21", base: "main", ahead: 2, added: 41, removed: 6, files: 2)
        var all = [landed]
        if many {
            for (i, name) in ["cli", "cloud", "agent-binder"].enumerated() {
                all.append(LandedRepo(name: name, path: "/Users/ada/src/\(name)", base: "main", branch: "fritz-21",
                                      from: "4f1c2d\(i)e8a9b0c1d2e3f4a5b6c7d8e9f0a1b2c3d", to: "9a8b7c\(i)d6e5f4a3b2c1d0e9f8a7b6c5d4e3f2a1b", commits: i + 1,
                                      files: i + 2, added: 12 * (i + 1), removed: 3, mode: "fastForward", source: .merge,
                                      ref: "refs/oversire/landed/fritz-21/\(name)", web: "https://github.com/oversire/\(name)", pushed: i == 0))
            }
        }
        let s = ReviewSummary(key: "FRITZ-21", kind: .code, title: "Show the changes of a merged review", machine: "mba", state: .merged, round: 2,
                              root: "/Users/ada/src/oversire", repos: [repo], note: "Both comments of round 2 are fixed. Tests pass.",
                              updatedAt: ago(40), mergedAt: ago(40), landed: all)
        let tab = "Sources/OverSireApp/review_landed.swift"
        var files = [ReviewFile(repo: "oversire", path: tab, status: .added, added: 36, removed: 0),
                     ReviewFile(repo: "oversire", path: "Sources/OverSireApp/review_changes_tab.swift", status: .modified, added: 5, removed: 6)]
        if many {
            files += [ReviewFile(repo: "cli", path: "review/landed.go", status: .modified, added: 12, removed: 3),
                      ReviewFile(repo: "cloud", path: "src/contract/schema/review.json", status: .modified, added: 20, removed: 1),
                      ReviewFile(repo: "agent-binder", path: "Sources/AgentBinder/Harness.swift", status: .modified, added: 30, removed: 2)]
        }
        let comments = [
            ReviewComment(id: "c_00000201", key: "FRITZ-21", round: 1, state: .answered, anchor: .code(repo: "oversire", path: tab, line: 12, side: .new),
                          text: "Say \"estimate\" when the range is a guess.", reply: "The link ends with \" · estimate\".", createdAt: ago(300), answeredAt: ago(120)),
            ReviewComment(id: "c_00000202", key: "FRITZ-21", round: 2, state: .answered, anchor: .code(repo: "oversire", path: tab, line: 20, side: .new),
                          text: "Quote a path with a space.", reply: "The command quotes it.", createdAt: ago(110), answeredAt: ago(60)),
            ReviewComment(id: "c_00000203", key: "FRITZ-21", round: 2, state: .answered, anchor: .code(repo: "oversire", path: tab, line: 28, side: .new),
                          text: "Name the push state with a glyph.", reply: "Done: ● and ○.", createdAt: ago(108), answeredAt: ago(60)),
        ]
        let rounds = [ReviewRound(n: 1, verdict: .requestChanges, count: 1, submittedAt: ago(290), delivery: .sent, deliveredAt: ago(290), answeredAt: ago(120)),
                      ReviewRound(n: 2, verdict: .requestChanges, count: 2, submittedAt: ago(100), delivery: .sent, deliveredAt: ago(100), answeredAt: ago(60))]
        let diff = FileDiff(repo: "oversire", path: tab, status: .added, hunks: [
            DiffHunk(oldStart: 0, oldLines: 0, newStart: 10, newLines: 8, header: "extension ReviewChangesTab {", lines: [
                DiffLine(kind: .ctx, old: 10, new: 10, text: "    /// `mba:/Users/ada/app @ 829100e..dadb83a`. An estimate adds \" · estimate\"."),
                DiffLine(kind: .add, new: 11, text: "    static func localLink(_ l: LandedRepo, machine: String) -> String {"),
                DiffLine(kind: .add, new: 12, text: "        let place = \"\\(machine):\\(l.path)\""),
                DiffLine(kind: .add, new: 13, text: "        guard let range = l.range else { return place }"),
                DiffLine(kind: .add, new: 14, text: "        return \"\\(place) @ \\(range)\" + (l.isEstimate ? \" · estimate\" : \"\")"),
                DiffLine(kind: .add, new: 15, text: "    }"),
                DiffLine(kind: .ctx, old: 11, new: 16, text: ""),
            ]),
        ])
        var page = REVIEWS.pages["mba"] ?? ReviewsPage()
        page.reviews.append(s)
        REVIEWS.set(REVIEWS.pages.merging(["mba": page]) { $1 })
        REVIEWS.put(ReviewDesk(detail: ReviewDetail(summary: s, files: files, comments: comments, rounds: rounds), diffs: [diff]))
    }

    /// FRITZ-22 on mba: a merged pull request. The files and the patches come from GitHub, so a seeded desk has no daemon.
    static func seedMergedPR() {
        seedReviews()
        let now = Date()
        func ago(_ m: Double) -> Date { now.addingTimeInterval(-m * 60) }
        let pr = ReviewPR(repo: "oversire/oversire", folder: "oversire", number: 7, url: "https://github.com/oversire/oversire/pull/7",
                          branch: "fritz-22", base: "main", headSha: "dadb83a90e12c4f5a6b7c8d9e0f1a2b3c4d5e6f7", state: .merged)
        let repo = ReviewRepo(name: "oversire", branch: "fritz-22", base: "main", ahead: 2, added: 142, removed: 5, files: 2)
        let s = ReviewSummary(key: "FRITZ-22", kind: .code, title: "Show the GitHub diff of a merged pull request", machine: "mba", state: .merged, round: 1,
                              root: "/Users/ada/src/oversire", repos: [repo], note: "The comment of round 1 is fixed. Tests pass.",
                              updatedAt: ago(35), mode: .pr, prs: [pr], mergedAt: ago(35))
        let files = [ReviewFile(repo: "oversire", path: "Sources/OverSireCore/Review.swift", status: .modified, added: 52, removed: 0),
                     ReviewFile(repo: "oversire", path: "Sources/Providers/CodeHostGitHub/GitHubCodeHost.swift", status: .modified, added: 90, removed: 5)]
        let comments = [ReviewComment(id: "c_00000301", key: "FRITZ-22", round: 1, state: .answered,
                                      anchor: .code(repo: "oversire", path: files[0].path, line: 12, side: .new), text: "A nil patch must not look empty.",
                                      reply: "A nil patch gives truncated, or binary.", createdAt: ago(200), answeredAt: ago(90))]
        let rounds = [ReviewRound(n: 1, verdict: .requestChanges, count: 1, submittedAt: ago(190), delivery: .sent, deliveredAt: ago(190), answeredAt: ago(90))]
        let patch = FileDiff(repo: "oversire", path: files[1].path, status: .modified, hunks: [
            DiffHunk(oldStart: 24, oldLines: 5, newStart: 24, newLines: 8, header: "public final class GitHubCodeHost: ChangeOpening {", lines: [
                DiffLine(kind: .ctx, old: 24, new: 24, text: "    public let account: AccountID"),
                DiffLine(kind: .ctx, old: 25, new: 25, text: "    public let repoPaths: [String]"),
                DiffLine(kind: .del, old: 26, text: "    public var capabilities: Set<Capability> { [.changeActions, .openChange] }"),
                DiffLine(kind: .add, new: 26, text: "    public var capabilities: Set<Capability> { [.changeActions, .openChange, .changeFiles] }"),
                DiffLine(kind: .add, new: 27, text: "    public var pollPolicy: PollPolicy { PollPolicy(minInterval: .seconds(15), requestsPerHour: 5000) }"),
                DiffLine(kind: .add, new: 28, text: ""),
                DiffLine(kind: .ctx, old: 27, new: 29, text: "    let client: GitHubClient"),
                DiffLine(kind: .ctx, old: 28, new: 30, text: "    private let lock = NSLock()"),
            ]),
        ])
        let core = FileDiff(repo: "oversire", path: files[0].path, status: .modified, hunks: [
            DiffHunk(oldStart: 360, oldLines: 3, newStart: 360, newLines: 6, header: "public struct FileDiff: Codable, Hashable, Sendable {", lines: [
                DiffLine(kind: .ctx, old: 360, new: 360, text: "    /// The diff as a unified patch, as `git diff` writes it."),
                DiffLine(kind: .add, new: 361, text: "    /// Reads a unified patch, with or without the head. It is the inverse of `patch`."),
                DiffLine(kind: .add, new: 362, text: "    public static func parse(patch: String?, repo: String, path: String, status: FileStatus) -> FileDiff {"),
                DiffLine(kind: .add, new: 363, text: "        FileDiff(repo: repo, path: path, status: status, truncated: patch == nil, hunks: [])"),
                DiffLine(kind: .add, new: 364, text: "    }"),
                DiffLine(kind: .add, new: 365, text: ""),
                DiffLine(kind: .ctx, old: 361, new: 366, text: "    public var patch: String {"),
                DiffLine(kind: .ctx, old: 362, new: 367, text: "        let from = status == .added ? \"/dev/null\" : \"a/\" + (oldPath ?? path)"),
            ]),
        ])
        var page = REVIEWS.pages["mba"] ?? ReviewsPage()
        page.reviews.append(s)
        REVIEWS.set(REVIEWS.pages.merging(["mba": page]) { $1 })
        REVIEWS.put(ReviewDesk(detail: ReviewDetail(summary: s, files: files, comments: comments, rounds: rounds), diffs: [core, patch]))
    }

    func foldState(_ scene: String, in w: AppWindow) {
        Self.seedReviews()
        Self.seedFold(on: scene != "fold-off")
        switch scene {
        case "fold-changes":
            if let d = REVIEWS.review("OVERSIRE-589", kind: .code).flatMap({ REVIEWS.desk($0) }) {
                d.file = "OVERSIRE-591/oversire/Sources/OverSireApp/review_file_tree.swift"
                d.pick = LinePick(item: "OVERSIRE-591", repo: "oversire", path: "Sources/OverSireApp/review_file_tree.swift", side: .new, line: 52)
            }
            w.router.go(.item("OVERSIRE-589", .changes))
        case "fold-child": w.router.go(.item("OVERSIRE-591", .changes))
        case "fold-merge", "fold-submit":
            w.router.go(.item("OVERSIRE-589", .changes))
            guard let d = REVIEWS.review("OVERSIRE-589", kind: .code).flatMap({ REVIEWS.desk($0) }) else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                if scene == "fold-merge" {
                    ReviewMergeSheet(desk: d) {}.present(over: w.window)
                } else {
                    ReviewSubmitSheet(desk: d, verdict: .requestChanges) { _ in }.present(over: w.window)
                }
            }
        default: w.router.go(.work(.review))
        }
    }

    /// OVERSIRE-589 on mba: three sub-items with groups, and the group of the parent. Off: a row for each group.
    static func seedFold(on: Bool) {
        let now = Date()
        func ago(_ m: Double) -> Date { now.addingTimeInterval(-m * 60) }
        let root = "/Users/ada/src/oversire-workspace"
        func repo(_ name: String, _ key: String, ahead: Int, behind: Int = 0, merge: MergeMode = .fastForward, files: Int, _ subject: String) -> ReviewRepo {
            ReviewRepo(name: name, branch: key.lowercased(), base: "main", ahead: ahead, behind: behind, added: 40 * files, removed: 6 * files, files: files,
                       merge: merge, commits: [ReviewCommit(sha: "c\(key.suffix(3))a19e", subject: subject)], item: on ? key : nil)
        }
        let groups: [(key: String, title: String, state: ReviewState, pending: Int, repos: [ReviewRepo])] = [
            ("OVERSIRE-590", "Daemon folds sub-item reviews", .ready, 0, [repo("cli", "OVERSIRE-590", ahead: 2, files: 2, "Fold the reviews of sub-items into the parent")]),
            ("OVERSIRE-591", "Changes tab of a folded review", .ready, 1, [repo("oversire", "OVERSIRE-591", ahead: 3, files: 3, "Group the file tree by sub-item")]),
            ("OVERSIRE-592", "Merge sheet for many groups", .waiting, 0, [repo("oversire", "OVERSIRE-592", ahead: 1, behind: 2, merge: .rebase, files: 1, "Merge the groups in key order"),
                                                                         repo("cli", "OVERSIRE-592", ahead: 1, files: 1, "Merge many groups")]),
            ("OVERSIRE-589", "Sub-item reviews fold into the parent", .ready, 0, [repo("oversire", "OVERSIRE-589", ahead: 1, files: 1, "Add the review fold to the contract")]),
        ]
        let parts = groups.map { g in
            ReviewPart(key: g.key, root: root, group: ".wt/\(g.key.lowercased())", state: g.state, round: g.key == "OVERSIRE-590" ? 1 : 0, pending: g.pending,
                       session: ReviewSession(state: g.state == .waiting ? .working : .idle, harness: "claude", canSend: true), readyAt: ago(20))
        }
        let files = [
            ReviewFile(repo: "cli", path: "review/fold.go", status: .added, added: 260, removed: 0, item: "OVERSIRE-590"),
            ReviewFile(repo: "cli", path: "review/engine.go", status: .modified, added: 48, removed: 22, viewed: true, item: "OVERSIRE-590"),
            ReviewFile(repo: "oversire", path: "Sources/OverSireApp/review_file_tree.swift", status: .modified, added: 86, removed: 20, item: "OVERSIRE-591"),
            ReviewFile(repo: "oversire", path: "Sources/OverSireApp/review_file_panel.swift", status: .modified, added: 44, removed: 6, item: "OVERSIRE-591"),
            ReviewFile(repo: "oversire", path: "Sources/OverSireApp/review_desk.swift", status: .modified, added: 40, removed: 14, item: "OVERSIRE-591"),
            ReviewFile(repo: "oversire", path: "Sources/OverSireApp/review_merge_sheet.swift", status: .modified, added: 70, removed: 12, item: "OVERSIRE-592"),
            ReviewFile(repo: "cli", path: "review/merge.go", status: .modified, added: 120, removed: 8, item: "OVERSIRE-592"),
            ReviewFile(repo: "oversire", path: "Contract/schema/review.json", status: .modified, added: 52, removed: 4, item: "OVERSIRE-589"),
        ]
        let tree = "Sources/OverSireApp/review_file_tree.swift"
        let comments = [
            ReviewComment(id: "c_00000101", key: "OVERSIRE-590", round: 1, state: .answered, anchor: .code(repo: "cli", path: "review/fold.go", line: 40, side: .new),
                          text: "Sort the keys by number, not by text.", reply: "keyCompare sorts X-9 before X-10.", createdAt: ago(90), answeredAt: ago(25)),
            ReviewComment(id: "c_00000102", key: "OVERSIRE-591", round: 1, state: .pending, anchor: .code(repo: "oversire", path: tree, line: 49, side: .new),
                          excerpt: "    var item: String?", text: "Say that nil shows all sub-items.", createdAt: ago(2)),
        ]
        let rounds = [ReviewRound(n: 1, verdict: .requestChanges, count: 1, submittedAt: ago(88), delivery: .sent, session: "s_590", deliveredAt: ago(88), answeredAt: ago(25), item: "OVERSIRE-590")]
        let diff = FileDiff(repo: "oversire", path: tree, status: .modified, hunks: [
            DiffHunk(oldStart: 44, oldLines: 6, newStart: 44, newLines: 12, header: "struct FileFilter: Hashable {", lines: [
                DiffLine(kind: .ctx, old: 44, new: 44, text: "struct FileFilter: Hashable {"),
                DiffLine(kind: .ctx, old: 45, new: 45, text: "    /// Nil shows all repos."),
                DiffLine(kind: .ctx, old: 46, new: 46, text: "    var repo: String?"),
                DiffLine(kind: .add, new: 47, text: "    /// Nil shows the files of all sub-items."),
                DiffLine(kind: .add, new: 48, text: "    var item: String?"),
                DiffLine(kind: .ctx, old: 47, new: 49, text: "    var query = \"\""),
                DiffLine(kind: .ctx, old: 48, new: 50, text: "    var hidden: Set<FileGroup> = []"),
                DiffLine(kind: .ctx, old: 49, new: 51, text: ""),
                DiffLine(kind: .ctx, old: 50, new: 52, text: "    func matches(_ f: ReviewFile) -> Bool {"),
                DiffLine(kind: .ctx, old: 51, new: 53, text: "        if let repo, f.repo != repo { return false }"),
                DiffLine(kind: .add, new: 54, text: "        if let item, f.item != item { return false }"),
                DiffLine(kind: .ctx, old: 52, new: 55, text: "        if hidden.contains(FileGroup(f.status)) { return false }"),
            ]),
        ])
        var page = REVIEWS.pages["mba"] ?? ReviewsPage()
        if on {
            let s = ReviewSummary(key: "OVERSIRE-589", kind: .code, title: "Sub-item reviews fold into the parent", machine: "mba", state: .ready, round: 1, pending: 1,
                                  root: root, group: ".wt/oversire-589", repos: groups.flatMap(\.repos), subitems: ["OVERSIRE-590", "OVERSIRE-591", "OVERSIRE-592"],
                                  readyAt: ago(20), updatedAt: ago(2), parts: parts)
            page.reviews.insert(s, at: 0)
            REVIEWS.set(REVIEWS.pages.merging(["mba": page]) { $1 })
            REVIEWS.put(ReviewDesk(detail: ReviewDetail(summary: s, files: files, comments: comments, rounds: rounds), diffs: [diff]))
        } else {
            for g in groups {
                let s = ReviewSummary(key: g.key, kind: .code, title: g.title, machine: "mba", state: g.state, pending: g.pending, root: root,
                                      group: ".wt/\(g.key.lowercased())", repos: g.repos, readyAt: ago(20), updatedAt: ago(2))
                page.reviews.insert(s, at: 0)
            }
            REVIEWS.set(REVIEWS.pages.merging(["mba": page]) { $1 })
        }
    }

    /// A full diff of a Go file of 120 lines: one added line at 40, one changed line at 100.
    static var fullDiff: FileDiff {
        func text(_ n: Int) -> String {
            switch n {
            case 1: return "package review"
            case 3: return "import \"context\""
            case 10: return "func (h *Handler) Run(ctx context.Context) error {"
            case 70: return "func (h *Handler) readChanges(ctx context.Context, g *Group) error {"
            default: return n < 10 ? "" : "\t\th.log(ctx, \"step %d\", \(n))"
            }
        }
        var lines: [DiffLine] = []
        for n in 1...120 {
            switch n {
            case 40: lines.append(DiffLine(kind: .add, new: 40, text: "\t\th.retries++"))
            case 100: lines += [DiffLine(kind: .del, old: 99, text: "\t\treturn err"), DiffLine(kind: .add, new: 100, text: "\t\treturn h.onError(err)")]
            default: lines.append(DiffLine(kind: .ctx, old: n > 40 ? n - 1 : n, new: n, text: text(n)))
            }
        }
        return FileDiff(repo: "cli", path: "review/routes.go", status: .modified, full: true,
                        hunks: [DiffHunk(oldStart: 1, oldLines: 119, newStart: 1, newLines: 120, lines: lines)])
    }

    /// A partial diff of a Go file of 4000 lines. Line 3938 is the widest line.
    static var longDiff: FileDiff {
        func ctx(_ n: Int, _ shift: Int = 0) -> DiffLine { DiffLine(kind: .ctx, old: n - shift, new: n, text: "\t\th.log(ctx, \"step %d\", \(n))") }
        let top = DiffHunk(oldStart: 1197, oldLines: 7, newStart: 1197, newLines: 8, header: "func (h *Handler) Run(ctx context.Context) error {",
                           lines: (1197...1199).map { ctx($0) } + [DiffLine(kind: .add, new: 1200, text: "\t\th.retries++")] + (1201...1204).map { ctx($0, 1) })
        let wide = "\t\treturn h.onError(h.runner.fail(ctx, g.Error(err, \"could not read CDC changes for group %s\", h.GroupKey)))"
        let end = DiffHunk(oldStart: 3934, oldLines: 7, newStart: 3935, newLines: 7, header: "func (h *Handler) readChanges(ctx context.Context, g *Group) error {",
                           lines: (3935...3937).map { ctx($0, 1) } + [DiffLine(kind: .del, old: 3937, text: "\t\treturn err"), DiffLine(kind: .add, new: 3938, text: wide)]
                               + (3939...3941).map { ctx($0, 1) })
        return FileDiff(repo: "cli", path: "review/routes.go", status: .modified, hunks: [top, end])
    }
}
