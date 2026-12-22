import Cocoa
import OverSireCore

// Settings › Agents › Pacing (OVERSIRE-1146): the switch, the reserve, the rules, and one row for each account.
// The pace settings live on the home daemon (OVERSIRE-1144), so all Macs use them. The daemon owns the model.
extension SettingsPage {
    /// The text of the last pace change that did not save.
    static var paceError: String?
    static let reserveFive = [0, 5, 10, 20, 30, 50]
    static let reserveLong = [0, 10, 20]
    /// The reserves that one account can keep on its own, in place of the settings.
    static let accountReserves = [30, 40, 50]

    func pacingTab(_ b: NSStackView) {
        let book = LIMITS
        if book.status == .idle { book.refreshSoon() }
        b.addArrangedSubview(AlertsWatch(LimitsBook.changed) { [weak self] in self?.reloadWhenIdle() })
        guard let page = book.pace else { return noPace(b) }
        let s = page.settings
        if let e = Self.paceError { b.addFull(Banner(.warning, title: "Not saved", body: e)) }
        b.addFull(section(.pacing, paceRows(s)))
        b.addFull(section(.paceAccounts, accountRows(page)))
        // The canvas puts the two cards in a column at the right. The window can be 820 pt wide, so they go under the table, side by side when there is room.
        b.addFull(CardGrid([
            info("How it decides", [
                line([("For each window of an account:", .regular, Palette.mut)]),
                line([("pace line", .semibold, Palette.fg), (" = (100% − reserve) × time gone ÷ window length", .regular, Palette.fg)]),
                state(.onPace, "use is at or under the line. Starts go."),
                state(.ahead, "use is over the line by more than the margin. No new automatic start on that account. Running work goes on."),
                state(.atReserve, "use reached 100% − reserve. Workers park at a safe point."),
                state(.off, "pacing is off for the account."),
                line([("The worst window of an account sets its state. A held start goes to another account when the agent of the run allows it.", .regular, Palette.mut)]),
            ]),
            info("Quota sources", [
                line([("The account limits read that exists now: Claude, Codex, OpenCode (agent-visor) and z.ai (zaiquota). "
                       + "A new vendor adds one reader that gives its windows: key, length, used %, reset time.", .regular, Palette.mut)]),
            ]),
        ], minWidth: 380, gap: 14))
    }

    /// The home has no pace, or this Mac has no daemon. The text of the Limits book says what to do.
    private func noPace(_ b: NSStackView) {
        let home = LIMITS.page?.home?.rawValue ?? "home"
        switch LIMITS.status {
        case .idle, .loading:
            b.addFull(NSTextField.text("OverSire reads the pace from the home daemon…", size: 12, color: Palette.dim))
        case .ok:
            // The accounts route answers but the pace route does not: the home has an old oversire.
            b.addFull(Banner(.warning, title: "The home daemon on \(home) has no pacing yet. Update oversire on \(home)."))
        case let s:
            b.addFull(Banner(.warning, title: "OverSire cannot show the pace. \(s.text ?? "")"))
        }
    }

    /// Each change goes to home with the revision that the book read.
    private func savePace(_ edit: @escaping (inout PaceSettings) -> Void) {
        Task { @MainActor [weak self] in
            guard var s = LIMITS.pace?.settings else { return }
            edit(&s)
            Self.paceError = await LIMITS.setPace(s)
            self?.reloadSoon()
        }
    }

    // MARK: Settings

    private func paceRows(_ s: PaceSettings) -> [NSView] {
        let five = LimitsBook.steps(Self.reserveFive, keeping: s.reserve.fiveHour)
        let long = LimitsBook.steps(Self.reserveLong, keeping: s.reserve.week)
        let margins = [5, 10, 0] + (s.margin == 5 || s.margin == 10 || s.margin == 0 ? [] : [s.margin])
        let atReserve: [(PaceAtReserve, String)] = [(.park, "Park workers at their next safe point"), (.hold, "Hold new starts only; running work finishes")]
        let wake: [(PaceWake, String)] = [(.pace, "When the account is back on pace"), (.reset, "At the reset of the window")]
        var rows: [NSView] = [
            SwitchRow("Pace automatic work", note: "Runs, autopilot and delegated tickets wait when an account goes too fast.", on: s.on, saves: false) { [weak self] on in
                self?.savePace { $0.on = on }
            },
            caption("Keep for you"),
            FieldRow("5 hour window", Segmented(five.map { "\($0)%" }, selected: five.firstIndex(of: s.reserve.fiveHour) ?? 0, label: "5 hour window", saves: false) { [weak self] i in
                self?.savePace { $0.reserve.fiveHour = five[i] }
            }),
            Padded(NSTextField.text("Automatic work never uses the last \(s.reserve.fiveHour)% of a 5 hour window. You keep it for your own sessions and other workflows.",
                                    size: 11.5, color: Palette.dim, lines: 2), vertical: 0),
            FieldRow("Week and month", Segmented(long.map { "\($0)%" }, selected: long.firstIndex(of: s.reserve.week) ?? 0, label: "Week and month", saves: false) { [weak self] i in
                self?.savePace { $0.reserve.week = long[i]; $0.reserve.month = long[i] }
            }),
            caption("What pacing does"),
            FieldRow("Hold new starts when use is ahead of the pace line by",
                     PopUp(margins.map { $0 == 0 ? "0 points (strict)" : "\($0) points" }, selected: margins.firstIndex(of: s.margin) ?? 0, label: "Margin") { [weak self] i in
                         self?.savePace { $0.margin = margins[i] }
                     }),
            FieldRow("When an account reaches your reserve",
                     PopUp(atReserve.map(\.1), selected: atReserve.firstIndex { $0.0 == s.atReserve } ?? 0, label: "At the reserve") { [weak self] i in
                         self?.savePace { $0.atReserve = atReserve[i].0 }
                     }),
            FieldRow("Wake parked workers", PopUp(wake.map(\.1), selected: wake.firstIndex { $0.0 == s.wake } ?? 0, label: "Wake parked workers") { [weak self] i in
                self?.savePace { $0.wake = wake[i].0 }
            }),
            Padded(ChipGroup([
                .init("Runs", on: s.applies.runs) { [weak self] on in self?.savePace { $0.applies.runs = on } },
                .init("Autopilot", on: s.applies.autopilot) { [weak self] on in self?.savePace { $0.applies.autopilot = on } },
                .init("Delegated tickets", on: s.applies.delegated) { [weak self] on in self?.savePace { $0.applies.delegated = on } },
            ], label: "Pace", saves: false, note: "Your own sessions are never held. They use the reserve.")),
        ]
        // The rules apply only while pacing is on.
        for i in 1..<rows.count { rows[i].alphaValue = s.on ? 1 : 0.5 }
        return rows
    }

    private func caption(_ title: String) -> NSView {
        Row([NSTextField.text(title.uppercased(), size: 11, weight: .semibold, color: Palette.dim)], height: 34, label: title)
    }

    // MARK: Accounts

    /// Account | Windows read | Pacing | Now | Automatic work. The columns are shares of the width, so the table fits a narrow window.
    private func accountRows(_ page: PacePage) -> [NSView] {
        guard !page.accounts.isEmpty else {
            return [EmptyNote("No account yet. OverSire adds one when a Mac of the group runs a session or has a harness login.", symbol: "person.2")]
        }
        let held = LIMITS.held()
        let table = ColumnTable(shares: [0.29, 0.18, 0.21, 0.16, 0.16])
        table.head(["Account", "Windows read", "Pacing", "Now", "Automatic work"])
        for a in page.accounts {
            let row = accountRow(a, held: held[a.account] ?? 0)
            table.add(row, cells: row.stack.arrangedSubviews)
        }
        return [table]
    }

    private func accountRow(_ a: PaceState, held: Int) -> Row {
        let name = [AgentLimitsBoard.harnessTitle(a.harness), a.plan.map { $0.prefix(1).uppercased() + $0.dropFirst() }].compactMap { $0 }.joined(separator: " ")
        let account = TwoLine(name, "…" + a.account.rawValue.suffix(4) + " · " + a.machines.map(\.rawValue).joined(separator: ", "))
        let read = a.windows.map(\.title).joined(separator: " · ")
        let pacing: NSView
        if a.state == .unread {
            pacing = NSTextField.text("Not paced", size: 12, color: Palette.mut)
        } else {
            // Follow, Off, or a reserve of its own. A reserve from the CLI stays as one more item.
            let custom = a.override == .custom ? a.reserve.fiveHour : nil
            let reserves = custom.map { LimitsBook.steps(Self.accountReserves, keeping: $0) } ?? Self.accountReserves
            let selected = a.override == .off ? 1 : custom.flatMap { reserves.firstIndex(of: $0) }.map { $0 + 2 } ?? 0
            let popup = PopUp(["Follow", "Off"] + reserves.map { "Reserve \($0)%" }, selected: selected, label: "Pacing of \(name)") { [weak self] i in
                self?.savePace { p in
                    p.accounts = (p.accounts ?? []).filter { $0.account != a.account }
                    if i == 1 { p.accounts?.append(PaceAccountSetting(account: a.account, off: true)) }
                    else if i >= 2 { p.accounts?.append(PaceAccountSetting(account: a.account, reserve: PaceReserve(fiveHour: reserves[i - 2], week: p.reserve.week, month: p.reserve.month))) }
                }
            }
            // The column gives the width. A narrow one cuts the title of the pop-up.
            popup.setContentCompressionResistancePriority(.init(1), for: .horizontal)
            pacing = popup
        }
        let now = NSStackView(v: [NSTextField.text("\(a.state.mark) \(a.state.word)", size: 12, weight: .semibold, color: paceColor(a.state))]
                              + (a.worstWindow.map { [NSTextField.text($0.title.lowercased(), size: 11.5, color: Palette.mut)] } ?? []), spacing: 1)
        now.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        let workers = LIMITS.workers(on: a.account)
        let workText = [(workers > 0 ? "\(workers) \(workers == 1 ? "worker" : "workers")" : nil), (held > 0 ? "\(held) held start\(held == 1 ? "" : "s")" : nil)].compactMap { $0 }
            .joined(separator: " · ")
        let cells = [account,
                     NSTextField.text(read.isEmpty ? "none" : read, size: 11.5, color: read.isEmpty ? Palette.dim : Palette.mut, lines: 2),
                     pacing, now,
                     NSTextField.text(workText.isEmpty ? "—" : workText, size: 11.5, color: Palette.mut, lines: 2)]
        return Row(cells, height: 44, inset: ColumnTable.inset,
                   label: "\(name), account ending \(a.account.rawValue.suffix(4)), windows read \(read.isEmpty ? "none" : read). \(a.state.word)\(a.worstWindow.map { ", \($0.title)" } ?? ""). \(workText)")
    }

    // MARK: Info cards

    private func info(_ title: String, _ lines: [NSView]) -> NSView {
        let card = Card(title: title, spacing: 6)
        lines.forEach { card.add($0) }
        return card
    }

    private func state(_ l: PaceLevel, _ text: String) -> NSView {
        line([("\(l.mark) \(l.word)", .semibold, paceColor(l)), (" · " + text, .regular, Palette.mut)])
    }

    /// One line of 12 pt runs that wraps to three lines at most.
    private func line(_ parts: [(String, NSFont.Weight, NSColor)]) -> NSView {
        NSTextField.rich(parts.map { (text: $0.0, weight: $0.1, color: $0.2, size: 12) }, lines: 3)
    }
}
