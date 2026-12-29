import AppKit
import Carbon.HIToolbox
import SwiftUI
import WebKit

// The window for the web pages of the home (OVERSIRE-1501): one web view for each tab, and no logic of its own.

/// The window, its tabs and their downloads. A download can live longer than its tab.
@MainActor
final class WebPages: NSObject, ObservableObject, NSWindowDelegate, NSMenuItemValidation, WKDownloadDelegate, WKScriptMessageHandler {
    private static let name = "OverSireWeb"
    private let defaults: UserDefaults
    /// The last live home. It stays after a loss of the link, so a reload still knows the origin.
    var home: Home?
    @Published private(set) var list: TabList { didSet { list.save(defaults) } }
    /// The mark of the sidebar that each page gives for its tab.
    @Published private(set) var icons: [Int: NSImage] = [:]
    /// A tab with no web view loads its page when it is selected.
    private var webs: [Int: WebTab] = [:]
    /// The closed tabs, the last one at the end. Each keeps its history for Reopen.
    private var closed: [(page: String, title: String, history: Any?)] = []
    /// The window is open, also when it is in the Dock.
    private var shown = false
    private var asked: Task<URL?, Never>?
    private lazy var bar = NSHostingView(rootView: TabBar(pages: self))
    private lazy var window = makeWindow()

    init(defaults: UserDefaults) {
        self.defaults = defaults
        _list = Published(wrappedValue: TabList(defaults: defaults))
    }

    /// The option "Open pages in OverSire".
    var on: Bool {
        get { defaults.object(forKey: "openPagesInOverSire") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "openPagesInOverSire") }
    }

    /// All tabs have the same zoom.
    var zoom: Double {
        get { defaults.object(forKey: "pageZoom") as? Double ?? 1 }
        set {
            defaults.set(min(max(newValue, 0.5), 3), forKey: "pageZoom")
            webs.values.forEach { $0.web.pageZoom = zoom }
        }
    }

    func open(_ url: URL) {
        if on { select(url) } else { NSWorkspace.shared.open(url) }
    }

    /// Shows the tab that has this page, else a new tab.
    func select(_ url: URL) {
        guard let id = list.tabs.last(where: { $0.page == Self.path(url) })?.id else { return add(url) }
        show(id)
        if webs[id]?.failed == true { webs[id]?.load(url) }
    }

    func add(_ url: URL) { show(list.add(Self.path(url))) }

    /// Brings the window to the front. False when there is none, and the pinned tabs must not open one.
    func front() -> Bool {
        guard let id = list.selected ?? list.tabs.first?.id, shown || on && home != nil else { return false }
        show(id)
        return true
    }

    /// Selects a tab and brings the window to the front.
    func show(_ id: Int) {
        list.select(id)
        guard let tab = web(id) else { return }
        place(tab)
        if NSApp.activationPolicy() != .regular {
            // An app that is active during the change keeps the menu bar of the app before it.
            if NSApp.isActive { NSApp.hide(nil) }
            NSApp.setActivationPolicy(.regular)
        }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        shown = true
        fit()
        DispatchQueue.main.async { NSApp.activate(ignoringOtherApps: true) }
    }

    func close(_ id: Int) {
        guard let tab = list[id], list.close(id) else { return }
        drop(tab)
        if let next = list.selected { show(next) } else { window.close() }
    }

    func closeOthers(_ id: Int) {
        let before = list
        list.closeOthers(id).compactMap { before[$0] }.forEach(drop)
        if let next = list.selected { show(next) }
    }

    private func drop(_ tab: TabList.Tab) {
        closed.append((tab.page, tab.title, webs[tab.id]?.web.interactionState))
        webs[tab.id] = nil
        icons[tab.id] = nil
    }

    @objc func reopenTab(_ sender: Any?) {
        guard let tab = closed.popLast() else { return }
        let id = list.add(tab.page)
        list.update(id, title: tab.title)
        if let history = tab.history {
            let web = WebTab(self, id: id)
            webs[id] = web
            web.web.interactionState = history
        }
        show(id)
    }

    func pin(_ id: Int, _ on: Bool) {
        list.pin(id, on)
        webs[id]?.mark()
    }

    func move(_ id: Int, by: Int) { list.move(id, by: by) }

    private func link(_ id: Int) -> URL? { webs[id]?.page ?? list[id].flatMap { home?.page(saved: $0.page) } }

    func copyLink(_ id: Int) {
        guard let url = link(id) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
    }

    func openInBrowser(_ id: Int) { if let url = link(id) { NSWorkspace.shared.open(url) } }

    private static func path(_ url: URL) -> String {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return url.path }
        let query = parts.percentEncodedQuery.map { "?\($0)" } ?? ""
        return parts.percentEncodedPath + query + (parts.percentEncodedFragment.map { "#\($0)" } ?? "")
    }

    private func web(_ id: Int) -> WebTab? {
        if let tab = webs[id] { return tab }
        guard let saved = list[id] else { return nil }
        let tab = WebTab(self, id: id)
        webs[id] = tab
        if let url = home?.page(saved: saved.page) { tab.load(url) }
        return tab
    }

    /// Puts the view of the selected tab into the window.
    private func place(_ tab: WebTab) {
        window.title = list[tab.id].map { $0.title.isEmpty ? "OverSire" : $0.title } ?? "OverSire"
        paint(tab.web.themeColor)
        guard window.contentView !== tab.view else { return }
        window.contentView = tab.view
        // The keys of the page and of the menu go to the first responder.
        window.makeFirstResponder(tab.view)
    }

    /// The title bar has the ground color of the page.
    private func paint(_ color: NSColor?) {
        window.backgroundColor = color ?? .windowBackgroundColor
        // Not on the window: the page inherits that, and it must follow the system.
        bar.appearance = color?.usingColorSpace(.sRGB).flatMap {
            let dark = 0.299 * $0.redComponent + 0.587 * $0.greenComponent + 0.114 * $0.blueComponent < 0.5
            return NSAppearance(named: dark ? .darkAqua : .aqua)
        }
    }

    /// A tab has another page, title or view.
    fileprivate func changed(_ tab: WebTab) {
        list.update(tab.id, page: tab.page.map(Self.path), title: tab.title)
        if list.selected == tab.id, webs[tab.id] === tab { place(tab) }
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let id = webs.first(where: { $0.value.web === message.webView })?.key,
              let said = TabMessage(message.body, mainFrame: message.frameInfo.isMainFrame, from: message.webView?.url, home: home)
        else { return }
        switch said {
        case .mark(let view, let data, let template):
            list.update(id, view: view)
            let icon = data.flatMap(NSImage.init(data:))
            icon?.isTemplate = template
            icons[id] = icon
        case .open(let url): select(url)
        }
    }

    // MARK: Menu

    private var current: WebTab? { list.selected.flatMap { webs[$0] } }

    @objc func newTab(_ sender: Any?) { if let home { add(home.ui("")) } }
    @objc func closeTab(_ sender: Any?) { if let id = list.selected { close(id) } }
    /// The tag of the item is the place of the tab, from 1.
    @objc func selectTab(_ sender: NSMenuItem) {
        if list.tabs.indices.contains(sender.tag - 1) { show(list.tabs[sender.tag - 1].id) }
    }
    @objc func nextTab(_ sender: Any?) { step(1) }
    @objc func previousTab(_ sender: Any?) { step(-1) }

    private func step(_ by: Int) {
        list.step(by)
        if let id = list.selected { show(id) }
    }

    var canGoBack: Bool { current?.web.canGoBack == true }
    var canGoForward: Bool { current?.web.canGoForward == true }

    /// The Back list of the selected tab, the nearest page first.
    var backRows: [(place: Int, title: String)] {
        guard let current else { return [] }
        let items = current.backList
        return BackList.rows(items, current: current.web.url).map { ($0, items[$0].title) }
    }

    func goBack(to place: Int) {
        guard let web = current?.web, web.backForwardList.backList.indices.contains(place) else { return }
        web.go(to: web.backForwardList.backList[place])
    }

    @objc func back(_ sender: Any?) { current?.web.goBack() }
    @objc func forward(_ sender: Any?) { current?.web.goForward() }
    @objc func reloadPage(_ sender: Any?) { current?.reload() }
    @objc func zoomIn(_ sender: Any?) { zoom += 0.1 }
    @objc func zoomOut(_ sender: Any?) { zoom -= 0.1 }
    @objc func actualSize(_ sender: Any?) { zoom = 1 }
    @objc func openInBrowser(_ sender: Any?) { if let id = list.selected { openInBrowser(id) } }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(back): canGoBack
        case #selector(forward): canGoForward
        case #selector(closeTab): list.selected.flatMap { list[$0] }?.pinned == false
        case #selector(selectTab): list.tabs.indices.contains(item.tag - 1)
        case #selector(reopenTab): !closed.isEmpty
        default: true
        }
    }

    // MARK: Window

    private func makeWindow() -> NSWindow {
        let window = PageWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800),
                                styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "OverSire"
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .line
        // The empty toolbar makes the title bar high enough for the tabs.
        window.toolbar = NSToolbar()
        window.toolbarStyle = .unifiedCompact
        // The view must not change the size of the window.
        bar.sizingOptions = []
        bar.frame = NSRect(x: 0, y: 0, width: 400, height: 38)
        let accessory = NSTitlebarAccessoryViewController()
        accessory.view = bar
        accessory.layoutAttribute = .leading
        window.addTitlebarAccessoryViewController(accessory)
        if !window.setFrameUsingName(Self.name) { window.center() }
        window.delegate = self
        return window
    }

    /// A leading accessory does not stretch. 90 is the space of the window buttons and of the margin.
    private func fit() { bar.setFrameSize(NSSize(width: window.frame.width - 90, height: bar.frame.height)) }

    func windowDidMove(_ notification: Notification) { saveFrame() }

    func windowDidResize(_ notification: Notification) {
        fit()
        saveFrame()
    }

    private func saveFrame() {
        if !window.styleMask.contains(.fullScreen) { window.saveFrame(usingName: Self.name) }
    }

    /// The tabs with no pin go away. The pinned tabs load again when they are selected.
    func windowWillClose(_ notification: Notification) {
        shown = false
        // A release of a view during the close can crash the app.
        DispatchQueue.main.async { [self] in
            guard !shown else { return }
            list.tabs.forEach { list.close($0.id) }
            webs = [:]
            window.contentView = nil
            NSApp.setActivationPolicy(.accessory)
        }
    }

    // MARK: Downloads

    /// The panels come one after the other: a basket downloads each picture.
    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        let next = Task { [asked] in
            _ = await asked?.value
            return await askPlace(suggestedFilename)
        }
        asked = next
        return await next.value
    }

    private func askPlace(_ name: String) async -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        guard await panel.begin() == .OK, let url = panel.url else { return nil }
        do {
            // WebKit does not write to a file that exists. The panel asked the user.
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            return url
        } catch {
            NSAlert(error: error).runModal()
            return nil
        }
    }

    func download(_ download: WKDownload, didFailWithError error: any Error, resumeData: Data?) {
        if (error as? URLError)?.code != .cancelled { NSAlert(error: error).runModal() }
    }
}

/// One web view: the page of one tab.
@MainActor
final class WebTab: NSObject, WKNavigationDelegate, WKUIDelegate {
    let id: Int
    let web: WKWebView
    /// The web view, or `ProblemView` in place of the page.
    private(set) var view: NSView
    private unowned let pages: WebPages
    /// The last `/ui/` page that the main frame asked for. The web view forgets a page that did not load.
    private var wanted: URL?
    /// The title of each page for the Back list. The history of WebKit can keep an old one.
    private var titles: [URL: String] = [:]
    private var watches: [NSKeyValueObservation] = []
    private var ended = Date.distantPast

    init(_ pages: WebPages, id: Int) {
        self.pages = pages
        self.id = id
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.applicationNameForUserAgent = "OverSire/\(Bundle.main.version) Safari/605.1.15"
        config.userContentController.add(pages, name: "oversireTab")
        // A frame of an artifact can ask the page for a window. With no click there must be none.
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        web = WKWebView(frame: .zero, configuration: config)
        view = web
        super.init()
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsBackForwardNavigationGestures = true
        web.pageZoom = pages.zoom
        watches = [
            web.observe(\.title) { [weak self] _, _ in MainActor.assumeIsolated { self?.report() } },
            web.observe(\.url) { [weak self] _, _ in MainActor.assumeIsolated { self?.report() } },
            web.observe(\.canGoBack) { [weak self] _, _ in MainActor.assumeIsolated { self?.report() } },
            web.observe(\.canGoForward) { [weak self] _, _ in MainActor.assumeIsolated { self?.report() } },
            web.observe(\.themeColor) { [weak self] _, _ in MainActor.assumeIsolated { self?.report() } },
        ]
    }

    private func report() {
        if let url = web.url, let title { titles[url] = title }
        pages.changed(self)
    }

    /// The pages before this one, oldest first.
    var backList: [(url: URL, title: String)] {
        web.backForwardList.backList.map { ($0.url, titles[$0.url] ?? $0.title ?? $0.url.path) }
    }

    /// The page that the user sees or waits for.
    var page: URL? { failed ? wanted : web.url ?? wanted }

    /// The title of the page with no name of the app. Nil while there is none.
    var title: String? {
        guard let title = web.title, !title.isEmpty else { return nil }
        let app = " · OverSire"
        return title.hasSuffix(app) ? String(title.dropLast(app.count)) : title
    }

    var failed: Bool { view !== web }

    func load(_ url: URL) {
        wanted = url
        if failed {
            view = web
            report()
        }
        web.load(URLRequest(url: url))
    }

    private func fail(_ text: String) {
        let host = NSHostingView(rootView: ProblemView(text: text) { [weak self] in self?.reload() })
        // The view must not change the size of the window.
        host.sizingOptions = []
        view = host
        report()
    }

    func reload() {
        guard let page, let home = pages.home else { return }
        if case .page = home.place(page) {
            // A web view with no URL has nothing to reload.
            if failed || web.url == nil { load(page) } else { web.reload() }
        } else if var parts = URLComponents(url: page, resolvingAgainstBaseURL: true),
                  let base = URLComponents(url: home.pages, resolvingAgainstBaseURL: true) {
            // The home moved, or HTTPS is on now.
            (parts.scheme, parts.host, parts.port) = (base.scheme, base.host, base.port)
            if let url = parts.url { load(url) }
        }
    }

    /// The web app of a pinned tab opens each other page in another tab.
    func mark() {
        let pinned = pages.list[id]?.pinned == true
        web.evaluateJavaScript(pinned ? "document.documentElement.dataset.tab = 'pinned'" : "delete document.documentElement.dataset.tab")
    }

    // MARK: Navigation

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { mark() }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url, let home = pages.home else { return .cancel }
        if action.shouldPerformDownload, url.scheme == "blob" { return .download }
        // `createWebViewWith` decides for a new window. The CSP of the page holds the rule for a frame in it.
        guard action.targetFrame?.isMainFrame == true else { return .allow }
        let link = action.navigationType == .linkActivated
        switch home.place(url) {
        case .page(url):
            if link, action.modifierFlags.contains(.command) {
                pages.add(url)
                return .cancel
            }
            wanted = url
            return .allow
        case .page(let page): pages.select(page)
        case .browser: if link { NSWorkspace.shared.open(url) }
        case .refuse: break
        }
        return .cancel
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard let url = action.request.url else { return nil }
        switch pages.home?.place(url) {
        case .page(let page):
            // "Pop out" opens its own page, and that needs a new tab.
            if page != webView.url, pages.list[id]?.pinned == true { pages.select(page) } else { pages.add(page) }
        case .browser: NSWorkspace.shared.open(url)
        case .refuse, nil: break
        }
        return nil
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo) async -> [URL]? {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        return await panel.begin() == .OK ? panel.urls : nil
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { download.delegate = pages }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        let error = error as NSError
        switch (error.domain, error.code) {
        // 102: a policy or a download stopped the load.
        case (NSURLErrorDomain, NSURLErrorCancelled), ("WebKitErrorDomain", 102): break
        default: fail(error.localizedDescription)
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        defer { ended = Date() }
        if Date().timeIntervalSince(ended) > 10 { return reload() }
        wanted = page
        fail("The page stopped two times.")
    }
}

private struct ProblemView: View {
    let text: String
    let retry: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Label(text, systemImage: "exclamationmark.triangle")
            Button("Try again", action: retry).keyboardShortcut(.defaultAction)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private final class PageWindow: NSWindow {
    /// The web view takes Ctrl-Tab for itself, so the menu gets it first.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if Int(event.keyCode) == kVK_Tab, NSApp.mainMenu?.performKeyEquivalent(with: event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }
}
