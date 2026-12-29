import AppKit
import SwiftUI
import WebKit

// The windows for the web pages of the home (OVERSIRE-1498): one web view for each tab, and no logic of its own.

/// The tabs and their downloads. A download can live longer than its tab.
@MainActor
final class WebPages: NSObject, WKDownloadDelegate {
    private let defaults: UserDefaults
    /// The last live home. It stays after a loss of the link, so a reload still knows the origin.
    var home: Home?
    /// The last used tab is the last one. A tab that is not selected is not visible, so only this list counts.
    private var tabs: [WebTab] = []
    private var asked: Task<URL?, Never>?

    init(defaults: UserDefaults) { self.defaults = defaults }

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
            tabs.forEach { $0.web.pageZoom = zoom }
        }
    }

    func open(_ url: URL) {
        if on { select(url) } else { NSWorkspace.shared.open(url) }
    }

    /// Shows the tab that has this page, else a new tab.
    func select(_ url: URL) {
        guard let tab = tabs.last(where: { $0.page == url }) else { return add(url) }
        show(tab)
        if tab.failed { tab.load(url) }
    }

    func add(_ url: URL) {
        let tab = WebTab(self)
        if let last = tabs.last {
            restore(last)
            last.window.addTabbedWindow(tab.window, ordered: .above)
        }
        tabs.append(tab)
        show(tab)
        tab.load(url)
    }

    /// Brings the last used window to the front. False when there is none.
    func front() -> Bool {
        guard let tab = tabs.last else { return false }
        show(tab)
        return true
    }

    private func show(_ tab: WebTab) {
        if NSApp.activationPolicy() != .regular {
            // An app that is active during the change keeps the menu bar of the app before it.
            if NSApp.isActive { NSApp.hide(nil) }
            NSApp.setActivationPolicy(.regular)
        }
        restore(tab)
        tab.window.makeKeyAndOrderFront(nil)
        DispatchQueue.main.async { NSApp.activate(ignoringOtherApps: true) }
    }

    /// Takes the window out of the Dock. Only the selected tab of a group is there.
    private func restore(_ tab: WebTab) {
        for window in tab.window.tabbedWindows ?? [tab.window] where window.isMiniaturized { window.deminiaturize(nil) }
    }

    fileprivate func used(_ tab: WebTab) {
        guard let index = tabs.firstIndex(of: tab) else { return }
        tabs.append(tabs.remove(at: index))
    }

    fileprivate func closed(_ tab: WebTab) {
        tabs.removeAll { $0 === tab }
        if tabs.isEmpty { NSApp.setActivationPolicy(.accessory) }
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

/// One window with one web view. The windows are the tabs of one group.
@MainActor
final class WebTab: NSObject, NSWindowDelegate, WKNavigationDelegate, WKUIDelegate {
    private static let name = "OverSireWeb"

    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
    let web: WKWebView
    private unowned let pages: WebPages
    /// The last `/ui/` page that the main frame asked for. The web view forgets a page that did not load.
    private var wanted: URL?
    private var title: NSKeyValueObservation?
    private var ended = Date.distantPast

    init(_ pages: WebPages) {
        self.pages = pages
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.applicationNameForUserAgent = "OverSire/\(Bundle.main.version) Safari/605.1.15"
        web = WKWebView(frame: .zero, configuration: config)
        super.init()
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsBackForwardNavigationGestures = true
        web.pageZoom = pages.zoom
        title = web.observe(\.title) { [weak self] web, _ in
            MainActor.assumeIsolated { self?.window.title = web.title.flatMap { $0.isEmpty ? nil : $0 } ?? "OverSire" }
        }
        window.title = "OverSire"
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .preferred
        window.tabbingIdentifier = Self.name
        // An autosave name goes to one window only, and each tab is a window.
        if !window.setFrameUsingName(Self.name) { window.center() }
        window.delegate = self
    }

    /// The page that the user sees or waits for.
    var page: URL? { failed ? wanted : web.url ?? wanted }

    /// `ProblemView` shows in place of the page.
    var failed: Bool { window.contentView !== web }

    func load(_ url: URL) {
        wanted = url
        if failed {
            window.contentView = web
            // The keys of the page and of the menu go to the first responder.
            window.makeFirstResponder(web)
        }
        web.load(URLRequest(url: url))
    }

    private func fail(_ text: String) {
        let view = NSHostingView(rootView: ProblemView(text: text) { [weak self] in self?.reloadPage(nil) })
        // The view must not change the size of the window.
        view.sizingOptions = []
        window.contentView = view
    }

    // MARK: Menu

    @objc func reloadPage(_ sender: Any?) {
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

    @objc func zoomIn(_ sender: Any?) { pages.zoom += 0.1 }
    @objc func zoomOut(_ sender: Any?) { pages.zoom -= 0.1 }
    @objc func actualSize(_ sender: Any?) { pages.zoom = 1 }
    @objc func openInBrowser(_ sender: Any?) { if let page { NSWorkspace.shared.open(page) } }

    // MARK: Window

    func windowDidBecomeKey(_ notification: Notification) { pages.used(self) }
    func windowDidMove(_ notification: Notification) { saveFrame() }
    func windowDidResize(_ notification: Notification) { saveFrame() }

    private func saveFrame() {
        if !window.styleMask.contains(.fullScreen) { window.saveFrame(usingName: Self.name) }
    }

    func windowWillClose(_ notification: Notification) {
        // A release of the window during its close can crash the app.
        DispatchQueue.main.async { [self] in pages.closed(self) }
    }

    // MARK: Navigation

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

    /// "Pop out" opens the URL of its own page, so a page always gets a new tab here.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard let url = action.request.url else { return nil }
        switch pages.home?.place(url) {
        case .page(let page): pages.add(page)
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
        if Date().timeIntervalSince(ended) > 10 { return reloadPage(nil) }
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
