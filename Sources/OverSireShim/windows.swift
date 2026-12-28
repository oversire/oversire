import AppKit
import SwiftUI

/// The windows of the shim. Each one opens once and keeps its state while it is open.
@MainActor
final class ShimWindows {
    private var open: [String: NSWindow] = [:]

    func show(_ title: String, _ view: some View) {
        let window = open[title].flatMap { $0.isVisible ? $0 : nil } ?? Self.window(title, view)
        open[title] = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func close(_ title: String) { open.removeValue(forKey: title)?.close() }

    static func window(_ title: String, _ view: some View) -> NSWindow {
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.title = title
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.center()
        return window
    }
}

/// Pairs a Mac that has no daemon with the home.
struct PairView: View {
    let pair: (String, String) async throws -> Void
    let done: () -> Void

    @State private var host = ""
    @State private var code = ""
    @State private var problem = ""
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("On the home: Machines > Add machine, or run `oversire group invite`.")
                .fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .leading) {
                GridRow {
                    Text("Home machine").accessibilityHidden(true)
                    TextField("", text: $host).accessibilityLabel("Home machine")
                }
                GridRow {
                    Text("Code").accessibilityHidden(true)
                    TextField("", text: $code).accessibilityLabel("Code")
                }
            }
            if !problem.isEmpty {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel", action: done).keyboardShortcut(.cancelAction)
                Button(busy ? "Pairing…" : "Pair", action: submit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(busy || host.isEmpty || code.isEmpty)
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(20)
        .frame(width: 380)
    }

    private func submit() {
        busy = true
        Task {
            do {
                try await pair(host, code)
                done()
            } catch {
                problem = error.localizedDescription
            }
            busy = false
        }
    }
}

/// One row for each hotkey, and the clipboard option.
struct HotkeysView: View {
    @ObservedObject var hotkeys: Hotkeys

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(HotAction.allCases, id: \.self) { action in
                HStack {
                    Text(action.title).frame(width: 140, alignment: .leading)
                    Recorder(shortcut: hotkeys.shortcuts[action] ?? .none, name: action.title,
                             set: { hotkeys.set(action, $0) }, recording: hotkeys.suspend)
                        .frame(width: 130)
                    Spacer()
                    Button("Clear") { hotkeys.set(action, .none) }.accessibilityLabel("Clear \(action.title)")
                    Button("Default") { hotkeys.set(action, action.defaultShortcut) }.accessibilityLabel("Default \(action.title)")
                }
                if let problem = hotkeys.problems[action] {
                    Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(Tone.vermillion).font(.system(size: 12))
                }
            }
            Divider()
            Toggle("Put the clipboard text in a new item", isOn: $hotkeys.clipboard)
        }
        .padding(20)
        .frame(width: 460)
    }
}

private struct Recorder: NSViewRepresentable {
    var shortcut: KeyShortcut
    var name: String
    var set: (KeyShortcut) -> Void
    var recording: (Bool) -> Void

    func makeNSView(context: Context) -> ShortcutField { ShortcutField() }

    func updateNSView(_ field: ShortcutField, context: Context) {
        field.shortcut = shortcut
        field.onChange = set
        field.onRecording = recording
        field.setAccessibilityLabel("Shortcut for \(name), \(shortcut.label)")
    }
}
