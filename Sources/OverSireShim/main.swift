import AppKit
import Network

// The menu bar shim (OVERSIRE-1205): the light, the popover, the notices, the hotkeys and the screen capture.

@MainActor
final class Shim: NSObject, NSApplicationDelegate {
    /// The folder of the app. A Mac that ran it keeps its group, its hotkeys and its login item.
    private static let appConfig = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/oversire")

    private let link = HomeLink(transport: URLSessionTransport(), secrets: Keychain(), defaults: .standard, configDir: appConfig)
    private let windows = ShimWindows()
    private let network = NWPathMonitor()
    private let center = SystemNotices()
    private var notices: Notices!
    private var hotkeys: Hotkeys!
    private var capturer: SnapCapturer!
    private var outbox: Outbox!
    private var menu: StatusMenu!
    private var model: PopoverModel!
    private var panel: PopoverPanel!
    private var state = HomeState.connecting("home")
    private var light: StatusLight?
    /// What waits for the end of a connect, for example the link that started the shim.
    private var waiting: [() -> Void] = []
    private var activity: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Without this, macOS slows the socket.
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                         reason: "OverSire keeps its link to the home.")
        NSApp.mainMenu = Self.editMenu()
        model = PopoverModel(fetch: { [link] in try await link.popover() },
                             press: { [link] in try await link.press($0, field: $1, text: $2) }, defaults: .standard)
        panel = PopoverPanel(model)
        menu = StatusMenu(info: { [unowned self] in info }, run: { [unowned self] in run($0) },
                          click: { [unowned self] in panel.toggle($0) })
        model.open = { [unowned self] route in
            panel.close()
            open { $0.page(route: route) }
        }
        model.openOverSire = { [unowned self] in
            panel.close()
            open { $0.ui("") }
        }
        model.more = { [unowned self] in menu.popUp() }
        notices = Notices(center: center, settled: { [unowned self] in await settled() },
                          press: { [link] in try await link.press($0, field: $1, text: $2) },
                          open: { [unowned self] route in open { $0.page(route: route) } },
                          act: { [unowned self] action, file in act(action, file) })
        center.center.delegate = notices
        center.center.requestAuthorization(options: [.alert, .sound]) { [weak self] _, _ in
            Task { @MainActor in self?.sendClient() }
        }
        outbox = Outbox(
            dir: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("OverSire/unsent"),
            group: { [link] in await link.groupID },
            upload: { [link] in try await link.upload($0.data, type: $0.type, app: $0.app, title: $0.title, kind: $0.kind) },
            report: { [weak self] in await self?.report($0) })
        capturer = SnapCapturer { [unowned self] shot, more in
            Task {
                if let basket = await outbox.send(shot), !more { open { $0.page(route: "snap/\(basket)") } }
            }
        }
        hotkeys = Hotkeys(defaults: .standard, appConfig: Self.appConfig.appendingPathComponent("config.json")) { [unowned self] in perform($0) }
        hotkeys.start()
        show()
        Task {
            await link.start()
            for await event in link.events { handle(event) }
        }
        watch()
    }

    private func watch() {
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [link] _ in
            Task { await link.sleep() }
        }
        workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [link] _ in
            Task { await link.wake() }
        }
        workspace.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.show() }
        }
        network.pathUpdateHandler = { [link] path in
            if path.status == .satisfied { Task { await link.wake() } }
        }
        network.start(queue: .global(qos: .utility))
        Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sendClient() }
        }
    }

    /// The daemon gives notices only to a client that can show them.
    private func sendClient() {
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        Task { await link.client(notices: await center.allowed(), idle: Int(idle)) }
    }

    private func settled() async -> HomeState {
        if case .connecting = state {
            await withCheckedContinuation { done in waiting.append { done.resume() } }
        }
        return state
    }

    private func handle(_ event: HomeEvent) {
        switch event {
        case .state(let next):
            state = next
            if next.home == nil { light = nil }
            model.state = next
            show()
            if case .connecting = next { return }
            if next.home != nil {
                sendClient()
                Task { await outbox.flush() }
            }
            let run = waiting
            waiting = []
            run.forEach { $0() }
        case .light(let next):
            light = next
            show()
        case .open(let route):
            open { $0.page(route: route.path, focus: route.focus) }
        case .notice(let notice): notices.post(notice)
        case .removed(let ids): notices.remove(ids)
        case .openNotices(let open): notices.keepOnly(open)
        }
    }

    private var look: LightLook {
        LightLook.of(state, light, reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    private func show() { menu.show(look) }

    private var info: MenuInfo {
        var home: String? = switch state {
        case .connecting(let name), .offline(let name), .old(let name): name
        case .live(let live): live.machine
        case .unpaired, .refused: nil
        }
        if home == "home" { home = nil }
        return MenuInfo(look: look, home: home, shortcuts: hotkeys.shortcuts)
    }

    private func run(_ command: MenuCommand) {
        switch command {
        case .hot(let action): perform(action)
        case .pair:
            let title = "Pair with home"
            windows.show(title, PairView(pair: { [link] in try await link.pair(host: $0, code: $1) },
                                         done: { [windows] in windows.close(title) }))
        case .hotkeys: windows.show("Hotkeys", HotkeysView(hotkeys: hotkeys))
        case .loginItem, .update: break
        case .about:
            NSApp.activate(ignoringOtherApps: true)
            NSApp.orderFrontStandardAboutPanel(nil)
        case .quit: NSApp.terminate(nil)
        }
    }

    private func perform(_ action: HotAction) {
        switch action {
        case .open: open { $0.ui("") }
        case .newItem: newItem()
        case .newSession: open { $0.ui("sessions/new") }
        case .snap:
            // A shot with no pair has no home to go to.
            if case .unpaired = state { return notices.own("shim.offline", look.label.sentence, "") }
            capturer.start()
        case .basket: open { $0.ui("snap") }
        }
    }

    /// The New item page, with the clipboard text when the option is on. The text goes to the home, not into the URL.
    private func newItem() {
        let page = "work?new=item"
        guard hotkeys.clipboard, state.home != nil, let text = NSPasteboard.general.shareableText else { return open { $0.ui(page) } }
        Task {
            let id = (try? await link.handoff(text))?.addingPercentEncoding(withAllowedCharacters: .alphanumerics)
            open { $0.ui(id.map { "\(page)&text=\($0)" } ?? page) }
        }
    }

    private func report(_ problem: Outbox.Problem) {
        switch problem {
        case .kept: notices.own("shim.capture", "Screenshot not sent", "OverSire keeps it and sends it when the home answers.")
        case .full: notices.own("shim.capture.full", "Screenshot not kept", "Too many unsent screenshots wait on this Mac.")
        case .rejected(let file, let text):
            notices.own("shim.capture.\(file)", "Screenshot not sent", text, [.reveal, .delete], file: file)
        }
    }

    private func act(_ action: ShimAction, _ file: String) {
        switch action {
        case .reveal: NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: file)])
        case .delete: Task { await outbox.delete(file) }
        case .install, .later: break
        }
    }

    /// Opens a page of the home. With no home there is no page.
    private func open(_ page: @escaping (Home) -> URL?) {
        if case .connecting = state { return waiting.append { [unowned self] in open(page) } }
        guard let home = state.home else { return notices.own("shim.offline", look.label.sentence, "") }
        if let url = page(home) { NSWorkspace.shared.open(url) }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { open { $0.page(link: url) } }
    }

    /// A second start, for example from Finder, opens the web UI.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // A click on a notice also starts the app again. The click picks the page.
        DispatchQueue.main.async { [self] in
            if Date().timeIntervalSince(notices.clicked) > 1 { open { $0.ui("") } }
        }
        return false
    }

    /// The Edit menu gives the text fields their keys. A menu bar app shows no menu bar.
    private static func editMenu() -> NSMenu {
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let main = NSMenu()
        let item = NSMenuItem()
        item.submenu = edit
        main.addItem(item)
        return main
    }
}

// A copy in a slot of Verify does not start. `open` passes no env of the run, so the guard reads the path.
if Bundle.main.bundlePath.contains("/verify/target/slots/") { exit(0) }

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let shim = Shim()
app.delegate = shim
app.run()
