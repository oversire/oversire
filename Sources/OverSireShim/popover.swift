import AppKit
import SwiftUI

// The small popover. It draws only what GET /v1/popover gives: it holds no rule about a run, a limit or an item.

@MainActor
final class PopoverModel: ObservableObject {
    enum Content: Equatable { case loading, tabs(Popover), note(String) }

    @Published private(set) var content = Content.loading
    @Published private(set) var updated: Date?
    @Published var tab: String { didSet { defaults.set(tab, forKey: Self.tabKey) } }
    /// The row of the keyboard, an index into `rows`.
    @Published var selected: Int?
    /// The problem of a button, keyed by row id.
    @Published private(set) var problems: [String: String] = [:]
    var state = HomeState.connecting("home") {
        didSet { if state.home == nil { drop(LightLook.of(state, nil, reduceMotion: true).label) } }
    }
    var open: (String) -> Void = { _ in }
    var openOverSire: () -> Void = {}
    var more: () -> Void = {}
    var close: () -> Void = {}

    private static let tabKey = "popoverTab"
    private let fetch: () async throws -> Popover
    private let press: (NoticeCall, String?, String?) async throws -> Void
    private let defaults: UserDefaults
    private let now: () -> Date
    private let pause: @Sendable (TimeInterval) async throws -> Void
    private var last: Popover?
    private var loop: Task<Void, Never>?

    init(fetch: @escaping () async throws -> Popover, press: @escaping (NoticeCall, String?, String?) async throws -> Void,
         defaults: UserDefaults, now: @escaping () -> Date = Date.init,
         pause: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1e9)) }) {
        self.fetch = fetch
        self.press = press
        self.defaults = defaults
        self.now = now
        self.pause = pause
        tab = defaults.string(forKey: Self.tabKey) ?? "now"
    }

    var tabs: [Popover.Tab] { if case .tabs(let popover) = content { return popover.tabs }; return [] }
    var current: Popover.Tab? { tabs.first { $0.id == tab } ?? tabs.first }
    var rows: [Popover.Row] { current?.sections.flatMap(\.rows) ?? [] }

    /// Reads the route now and each 5 s, until `closed`.
    func opened() {
        if let last, let updated, now().timeIntervalSince(updated) < 60 {
            content = .tabs(last)
        } else if state.home != nil {
            content = .loading
        }
        loop?.cancel()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.read()
                guard let pause = self?.pause else { return }
                do { try await pause(5) } catch { return }
            }
        }
    }

    func closed() {
        loop?.cancel()
        loop = nil
        selected = nil
        problems = [:]
    }

    func read() async {
        guard let home = state.home else { return }
        do {
            let popover = try await fetch()
            guard state.home != nil else { return }
            last = popover
            updated = now()
            content = .tabs(popover)
            if let row = selected, row >= rows.count { selected = nil }
        } catch let error as HomeError where error.status == 404 {
            drop("update oversire on \(home.machine)")
        } catch let error as HomeError where error.status > 0 {
            drop(error.text)
        } catch {
            drop("no connection to \(home.machine)")
        }
    }

    /// No old row stays after a problem.
    private func drop(_ note: String) {
        last = nil
        updated = nil
        selected = nil
        content = .note(note.sentence)
    }

    func press(_ button: NoticeButton, of row: Popover.Row, text: String? = nil) async {
        guard let call = button.call else {
            if let route = button.route { open(route) }
            return
        }
        problems[row.id] = nil
        do {
            try await press(call, button.input?.field, text)
            await read()
        } catch {
            problems[row.id] = error.localizedDescription
        }
    }

    /// The route of "Refresh now" of the web. Only the home takes it, so a member only reads again.
    func refresh() async {
        try? await press(NoticeCall(method: "POST", path: "/v1/vendor-data/refresh"), nil, nil)
        await read()
    }

    /// The keys of the popover. False lets the key go on.
    func key(_ code: UInt16) -> Bool {
        switch code {
        case 123, 124:  // Left, Right
            guard let index = tabs.firstIndex(where: { $0.id == current?.id }) else { return false }
            tab = tabs[(index + (code == 124 ? 1 : tabs.count - 1)) % tabs.count].id
            selected = nil
        case 125, 126:  // Down, Up
            guard !rows.isEmpty else { return false }
            let next = selected.map { $0 + (code == 125 ? 1 : -1) } ?? 0
            selected = min(max(next, 0), rows.count - 1)
        case 36, 76:  // Return, Enter
            guard let selected, rows.indices.contains(selected) else { return false }
            open(rows[selected].route)
        case 48:  // Tab goes to the buttons, so Enter then belongs to the button with the focus.
            selected = nil
            return false
        case 53:  // Esc
            close()
        default:
            return false
        }
        return true
    }

    func updatedText(at date: Date) -> String {
        guard let updated else { return "Not connected" }
        let minutes = Int(date.timeIntervalSince(updated) / 60)
        return minutes < 1 ? "Updated now" : "Updated \(minutes) min ago"
    }
}

// MARK: - Views

/// Status colors with a text contrast of 4.5:1 in light and in dark mode. Each one comes with a shape and a word.
enum Tone {
    static let green = dynamic(0x007253, 0x2FBD92)
    static let vermillion = dynamic(0xAD4300, 0xF0803C)
    static let sky = dynamic(0x0069A6, 0x5BB8EE)
    static let orange = dynamic(0x8A5D00, 0xEDA81A)
    static let mute = dynamic(0x5A606B, 0x9DA3AE)

    static func of(_ tone: String) -> (symbol: String, word: String, color: Color) {
        switch tone {
        case "run": ("hourglass", "running", sky)
        case "ok": ("checkmark", "passed", green)
        case "fail": ("xmark", "failed", vermillion)
        case "warn": ("exclamationmark.triangle.fill", "warning", orange)
        case "wait": ("clock", "waits", orange)
        default: ("circle", "idle", mute)
        }
    }

    static func level(_ level: String) -> (word: String, color: Color) {
        switch level {
        case "warn": ("Warning", orange)
        case "high": ("High", vermillion)
        case "reached": ("Reached", vermillion)
        default: ("OK", sky)
        }
    }

    private static func dynamic(_ light: Int, _ dark: Int) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        })
    }
}

struct PopoverView: View {
    static let size = CGSize(width: 420, height: 560)

    @ObservedObject var model: PopoverModel

    var body: some View {
        VStack(spacing: 0) {
            head
            Divider()
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            foot
        }
        .frame(width: Self.size.width, height: Self.size.height)
    }

    private var head: some View {
        HStack(spacing: 4) {
            ForEach(model.tabs) { tab in
                let on = tab.id == model.current?.id
                Button {
                    model.tab = tab.id
                    model.selected = nil
                } label: {
                    Text(tab.title)
                        .fontWeight(on ? .semibold : .regular)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .overlay(alignment: .bottom) { if on { Rectangle().frame(height: 2) } }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
            Spacer()
            Button("Open OverSire") { model.openOverSire() }
            Button { model.more() } label: { Image(systemName: "ellipsis.circle") }
                .accessibilityLabel("More")
                .help("More")
        }
        .padding(.horizontal, 10)
        .frame(height: 44)
    }

    @ViewBuilder private var content: some View {
        switch model.content {
        case .loading:
            Text("Loading").foregroundStyle(Tone.mute)
        case .note(let note):
            VStack(spacing: 10) {
                Image(systemName: "questionmark.circle").font(.system(size: 34)).foregroundStyle(Tone.mute).accessibilityHidden(true)
                Text(note).font(.headline).multilineTextAlignment(.center)
                if note.hasPrefix("No connection") {
                    Text("OverSire shows no old state. It connects again by itself.").foregroundStyle(Tone.mute).multilineTextAlignment(.center)
                }
            }
            .padding(30)
        case .tabs:
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(Array((model.current?.sections ?? []).enumerated()), id: \.offset) { _, section in
                            self.section(section)
                        }
                    }
                    .padding(12)
                }
                .onChange(of: model.selected) { row in
                    if let row, model.rows.indices.contains(row) { scroll.scrollTo(model.rows[row].id) }
                }
            }
        }
    }

    private func section(_ section: Popover.Section) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(section.title).accessibilityAddTraits(.isHeader)
                if section.count > 0 { Text("\(section.count)") }
                Spacer()
                if let more = section.more {
                    Button(more.label) { model.open(more.route) }.buttonStyle(.link)
                }
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Tone.mute)
            if section.rows.isEmpty {
                Text(section.empty).foregroundStyle(Tone.mute)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(section.rows.enumerated()), id: \.element.id) { index, row in
                        if index > 0 { Divider() }
                        RowView(model: model, row: row).id(row.id)
                    }
                }
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color(nsColor: .separatorColor)))
            }
        }
    }

    private var foot: some View {
        HStack {
            TimelineView(.periodic(from: .now, by: 10)) { time in
                Text(model.updatedText(at: time.date)).foregroundStyle(Tone.mute)
            }
            Spacer()
            Button("Refresh") { Task { await model.refresh() } }
            Button("Settings") { model.open("settings/general") }
        }
        .font(.system(size: 12))
        .padding(.horizontal, 10)
        .frame(height: 40)
    }
}

private struct RowView: View {
    @ObservedObject var model: PopoverModel
    let row: Popover.Row
    /// The button that waits for its text.
    @State private var asks: NoticeButton?
    @State private var text = ""

    private var selected: Bool { model.selected.map { model.rows.indices.contains($0) && model.rows[$0].id == row.id } ?? false }

    var body: some View {
        let tone = Tone.of(row.tone)
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: tone.symbol).foregroundStyle(tone.color).frame(width: 16).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Button { model.open(row.route) } label: { title }
                    .buttonStyle(.plain)
                    .accessibilityLabel([tone.word, row.title, row.chip, row.detail, row.note].compactMap { $0 }.joined(separator: ", "))
                ForEach(Array((row.bars ?? []).enumerated()), id: \.offset) { _, bar in BarView(bar: bar) }
                buttons
                if let problem = model.problems[row.id] {
                    Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(Tone.vermillion).font(.system(size: 12))
                }
            }
            Spacer(minLength: 0)
            if let since = row.since { clock(since) }
        }
        .padding(8)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .onTapGesture { model.open(row.route) }
        .overlay { if selected { RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: 2) } }
    }

    private var title: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(row.title).fontWeight(.medium).lineLimit(2).multilineTextAlignment(.leading)
                if let chip = row.chip {
                    Text(chip).font(.system(size: 11)).padding(.horizontal, 5).padding(.vertical, 1)
                        .overlay(Capsule().strokeBorder(Color(nsColor: .separatorColor)))
                }
            }
            ForEach([row.detail, row.note].compactMap { $0 }, id: \.self) {
                Text($0).font(.system(size: 12)).foregroundStyle(Tone.mute).lineLimit(2).multilineTextAlignment(.leading)
            }
        }
    }

    @ViewBuilder private var buttons: some View {
        if let buttons = row.buttons, !buttons.isEmpty {
            HStack {
                ForEach(buttons) { button in
                    Button(button.label, role: button.destructive == true ? .destructive : nil) {
                        if button.input != nil {
                            asks = button
                        } else {
                            Task { await model.press(button, of: row) }
                        }
                    }
                }
            }
            .controlSize(.small)
            if let asks, let input = asks.input {
                HStack {
                    TextField(input.placeholder, text: $text).textFieldStyle(.roundedBorder).onSubmit { send(asks) }
                    Button("Send") { send(asks) }.disabled(text.isEmpty)
                }
                .controlSize(.small)
            }
        }
    }

    private func send(_ button: NoticeButton) {
        let sent = text
        guard !sent.isEmpty else { return }
        asks = nil
        text = ""
        Task { await model.press(button, of: row, text: sent) }
    }

    private func clock(_ since: Date) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { time in
            let seconds = max(0, Int(time.date.timeIntervalSince(since)))
            VStack(alignment: .trailing, spacing: 3) {
                Text(String(format: "%d:%02d", seconds / 60, seconds % 60)).font(.system(size: 12).monospacedDigit())
                if let expected = row.expected, expected > 0 {
                    ProgressView(value: min(Double(seconds) / Double(expected), 1)).tint(Tone.sky).frame(width: 46)
                        .accessibilityHidden(true)
                }
            }
            .foregroundStyle(Tone.mute)
        }
    }
}

private struct BarView: View {
    let bar: Popover.Bar

    var body: some View {
        let level = Tone.level(bar.level)
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(bar.label)
                Spacer()
                Text("\(Int(bar.percent.rounded()))% · \(level.word)")
            }
            GeometryReader { space in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color(nsColor: .quaternaryLabelColor))
                    Capsule().fill(level.color).frame(width: space.size.width * min(max(bar.percent / 100, 0), 1))
                    // The pace mark: where the use is now if it goes evenly.
                    if let mark = bar.mark {
                        Rectangle().fill(Color.primary).frame(width: 2, height: 10)
                            .offset(x: space.size.width * min(max(mark / 100, 0), 1) - 1)
                    }
                }
            }
            .frame(height: 6)
            .accessibilityHidden(true)
            Text(bar.text).foregroundStyle(Tone.mute)
        }
        .font(.system(size: 11))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Panel

/// The NSPopover of the status item, and its keys.
@MainActor
final class PopoverPanel: NSObject, NSPopoverDelegate {
    private let popover = NSPopover()
    private let model: PopoverModel
    private var monitor: Any?
    private var closed = Date.distantPast

    init(_ model: PopoverModel) {
        self.model = model
        super.init()
        let controller = NSHostingController(rootView: PopoverView(model: model))
        controller.view.frame.size = PopoverView.size
        popover.contentViewController = controller
        popover.contentSize = PopoverView.size
        popover.behavior = .transient
        popover.delegate = self
        model.close = { [weak self] in self?.close() }
    }

    func toggle(_ button: NSView) {
        // A click on the light closes a transient popover before this call. Do not open it again.
        if popover.isShown || Date().timeIntervalSince(closed) < 0.3 { return close() }
        model.opened()
        // With a web window open, an activation moves that window to the front.
        if NSApp.activationPolicy() != .regular { NSApp.activate(ignoringOtherApps: true) }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === popover.contentViewController?.view.window, !(event.window?.firstResponder is NSText),
                  event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return event }
            return model.key(event.keyCode) ? nil : event
        }
    }

    func close() { popover.performClose(nil) }

    func popoverDidClose(_ notification: Notification) {
        closed = Date()
        model.closed()
        monitor.map(NSEvent.removeMonitor)
        monitor = nil
    }
}
