import AppKit
import OverSireCore
import WebKit

// ┊ OVERSIRE-977 One artifact in its own window: the latest state or a saved version, in a web view ┊

/// A viewer window of one artifact (OVERSIRE-977). It shows the latest state by default, or a saved version from the
/// popup, in a web view. The host page of the daemon runs its own change stream, so the app does no live work. One
/// window for each machine and id: a second call brings it to the front. A plain window: the canvas uses Escape to end
/// Play, so Escape does not close it.
final class ArtifactViewerWindow: NSWindowController, NSWindowDelegate, WKNavigationDelegate {
    private static var windows: [String: ArtifactViewerWindow] = [:]   // machine/id → window
    private let row: ArtifactRow
    private let client: DaemonClient?
    private let web: WKWebView
    private let popup = NSPopUpButton()
    private let openButton = ActionButton("Open in Browser", symbol: "arrow.up.forward.app") {}
    private let errorText = NSTextField.text("", size: 12, color: Palette.bad, lines: 3)
    private let retry = ActionButton("Try again", symbol: "arrow.clockwise") {}
    private let savedText = NSTextField.text("", size: 12, color: .secondaryLabelColor, lines: 1)
    private let revealButton = ActionButton("Reveal", symbol: "folder") {}
    /// Copies a tailnet link of the latest version (OVERSIRE-1006).
    private let tailnetButton = ActionButton("Copy tailnet link", symbol: "link") {}
    /// The file of the last saved download, for Reveal.
    private var savedFile: URL?
    /// The downloads of the web view. Lazy: the closures capture the window.
    private lazy var downloads = ArtifactDownloads(
        destination: { [weak self] name in
            guard let self else { return nil }
            return await self.destination(name)
        },
        saved: { [weak self] url in self?.showSaved(url) },
        failed: { [weak self] text in self?.downloadFailed(text) })
    private var versions: [ArtifactVersion] = []
    private var picked: ArtifactVersion?
    /// The URL of the web view. Nil when the artifact has no link here.
    private(set) var current: URL?
    private var started = false
    /// The name of this Mac in the group. A loopback link of another machine cannot load here.
    var thisMachine = (NSApp?.delegate as? AppData)?.agentPlaces.this ?? ""

    /// Opens a URL in the browser. Tests inject it.
    var open: (URL) -> Void = { NSWorkspace.shared.open($0) }
    /// Loads a URL into the web view. The default calls `load(_:)`; `--uishots` injects a loader that calls
    /// `loadHTMLString(_:baseURL:)`, because a fake URL cannot load.
    var load: (WKWebView, URL) -> Void = { $0.load(URLRequest(url: $1)) }

    /// Where a download goes, with the name that the page gives. The default is a save panel; tests inject a folder.
    var destination: (String) async -> URL? = { _ in nil }
    /// Shows a saved file in Finder. Tests inject it.
    var reveal: (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }

    /// Tells the result of the Copy tailnet link button. The default is the alert of the app; tests inject it.
    var tell: (String) -> Void = { AlertConfirm.tell($0, in: nil) }

    /// The window of the artifact, or a new one. A second call brings the window to the front.
    static func show(_ row: ArtifactRow, client: DaemonClient?) {
        let key = row.machine + "/" + row.id
        if let w = windows[key] {
            w.showWindow(nil)
            w.window?.makeKeyAndOrderFront(nil)
            return
        }
        let w = ArtifactViewerWindow(row: row, client: client)
        windows[key] = w
        w.showWindow(nil)
    }

    init(row: ArtifactRow, client: DaemonClient?) {
        self.row = row
        self.client = client
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()
        web = WKWebView(frame: .zero, configuration: cfg)
        web.allowsMagnification = false
        super.init(window: NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1080, height: 720),
                                    styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false))
        web.navigationDelegate = self
        window?.title = row.name
        window?.isReleasedWhenClosed = false
        window?.backgroundColor = Palette.bg
        window?.delegate = self
        destination = savePanelDestination(for: window)
        build()
    }
    required init?(coder: NSCoder) { fatalError() }

    override func showWindow(_ sender: Any?) {
        if !started {
            started = true
            start()
        }
        super.showWindow(sender)
        window?.makeKeyAndOrderFront(nil)
    }

    // MARK: The URL

    /// The link of the artifact to load. With no version picked, the latest state: `live`, else `local`. A daemon sets
    /// `live` to the stable link when the draft folder exists; a daemon before OVERSIRE-1116 gives `/live`. With a picked
    /// version, its local link from `ArtifactDetail.versions`: the app does not build `/v/<n>` itself, because an old
    /// daemon gives 404 on it.
    static func link(for row: ArtifactRow, version: ArtifactVersion?) -> String? {
        if let v = version { return v.local }
        if let live = row.live, !live.isEmpty { return live }
        return row.local.isEmpty ? nil : row.local
    }

    /// The URL to load, or nil when the artifact has no link, or when the link is loopback on another machine: a
    /// loopback link of another machine cannot load here.
    static func url(for row: ArtifactRow, version: ArtifactVersion?, thisMachine: String) -> URL? {
        guard let link = link(for: row, version: version), let u = URL(string: link), u.host != nil else { return nil }
        if isLoopback(u), row.machine != thisMachine { return nil }
        return u
    }

    private static func isLoopback(_ u: URL) -> Bool {
        guard let host = u.host?.lowercased() else { return false }
        return host == "127.0.0.1" || host == "::1" || host == "[::1]" || host == "localhost"
    }

    // MARK: The window

    /// The titles of the popup: "Latest", then each version as "v5 · snapshot" or "v4".
    static func popupTitles(_ versions: [ArtifactVersion]) -> [String] {
        ["Latest"] + versions.map(\.listTitle)
    }

    private func build() {
        popup.addItems(withTitles: Self.popupTitles([]))
        popup.target = self
        popup.action = #selector(pickVersion)
        popup.setAccessibilityLabel("Version of \(row.name)")
        openButton.onClick = { [weak self] in self?.openInBrowserNow() }
        retry.onClick = { [weak self] in self?.retryNow() }
        let copy = ActionButton("Copy link", symbol: "doc.on.doc") { [weak self] in self?.copyLinkNow() }
        tailnetButton.onClick = { [weak self] in self?.copyTailnetNow() }
        updateTailnetButton()
        let reload = ActionButton("Reload", symbol: "arrow.clockwise") { [weak self] in self?.reloadNow() }
        errorText.isHidden = true
        errorText.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        retry.isHidden = true
        savedText.isHidden = true
        revealButton.isHidden = true
        revealButton.onClick = { [weak self] in self?.revealNow() }
        let bar = NSStackView(h: [popup, openButton, copy, tailnetButton, reload, savedText, revealButton, errorText, retry, Spacer()], spacing: 8)
        let root = NSStackView(v: [bar, web], spacing: 8)
        root.edgeInsets = NSEdgeInsets(top: 10, left: 14, bottom: 10, right: 14)
        root.translatesAutoresizingMaskIntoConstraints = false
        bar.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -28).isActive = true
        web.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -28).isActive = true
        web.setContentHuggingPriority(.defaultLow, for: .vertical)
        window?.contentView = root
        window?.center()
    }

    private func start() {
        let raw = Self.link(for: row, version: nil)
        current = Self.url(for: row, version: nil, thisMachine: thisMachine)
        openButton.isEnabled = current != nil
        if let current {
            load(web, current)
        } else if let raw, let u = URL(string: raw), Self.isLoopback(u) {
            fail("Tailscale is off on \(row.machine).")
        } else {
            fail("\(row.name) has no link yet.")
        }
        loadVersions()
    }

    private func loadVersions() {
        guard let client else { return }
        Task { [weak self] in
            guard let d = try? await client.artifact(row.id) else { return }
            await MainActor.run { self?.setVersions(d.versions) }
        }
    }

    private func setVersions(_ list: [ArtifactVersion]) {
        versions = list.sorted { $0.n > $1.n }
        popup.removeAllItems()
        popup.addItems(withTitles: Self.popupTitles(versions))
        popup.selectItem(at: 0)
        updateTailnetButton()
    }

    @objc private func pickVersion() {
        let i = popup.indexOfSelectedItem
        picked = i > 0 && i - 1 < versions.count ? versions[i - 1] : nil
        updateTailnetButton()
        current = Self.url(for: row, version: picked, thisMachine: thisMachine)
        openButton.isEnabled = current != nil
        if let current {
            clearError()
            load(web, current)
        } else {
            fail(picked == nil ? "The latest state has no link." : "Version v\(picked?.n ?? 0) has no local copy.")
        }
    }

    /// Opens the URL of the web view in the browser.
    func openInBrowserNow() {
        guard let current else { return }
        open(current)
    }

    private func copyLinkNow() {
        guard let current else { return }
        RowActions.copy(current.absoluteString)
    }

    /// The Copy tailnet link button is off while the window shows the latest state of an artifact with no version: the
    /// daemon makes a link of a version, so there is nothing to share yet.
    private func updateTailnetButton() {
        tailnetButton.gate = picked == nil && row.copy == nil ? "Save a version first" : nil
    }

    /// Copies a tailnet link of the latest version: the active share, or a new one. An old daemon answers 404, which
    /// the app cannot tell from an unknown artifact: it says to update the daemon.
    private func copyTailnetNow() {
        guard let client else { tell("\(row.machine) is not in the group."); return }
        Task { [weak self] in
            guard let self else { return }
            do {
                let share = try await client.makeArtifactShare(row.id, ArtifactShareNew(scope: .tailnet, reuse: true))
                let text = "Copied a tailnet link of \(row.name). It opens on each device of your Tailscale network."
                await MainActor.run {
                    RowActions.copy(share.url)
                    self.tell(text)
                }
            } catch {
                let text = ArtifactActions.tailnetLinkError(error, machine: row.machine)
                await MainActor.run { self.tell(text) }
            }
        }
    }

    private func reloadNow() {
        guard let current else { return }
        clearError()
        load(web, current)
    }

    private func retryNow() {
        if let current {
            clearError()
            load(web, current)
        } else {
            start()
        }
    }

    private func fail(_ text: String) {
        errorText.stringValue = text
        errorText.isHidden = false
        retry.isHidden = false
    }

    private func clearError() {
        errorText.isHidden = true
        retry.isHidden = true
    }

    /// A download was saved: the bar says so, with the name of the file, and offers Reveal.
    func showSaved(_ url: URL) {
        savedFile = url
        savedText.stringValue = "Saved \(url.lastPathComponent)"
        savedText.isHidden = false
        revealButton.isHidden = false
        clearError()
    }

    /// A download failed: its text shows in the bar, with Try again.
    func downloadFailed(_ text: String) {
        fail(text)
    }

    /// Shows the saved file in Finder.
    func revealNow() {
        guard let savedFile else { return }
        reveal(savedFile)
    }

    /// The text of the bar about the last saved download (the tests and `--uishots` read it).
    var savedName: String { savedText.stringValue }
    /// True when Reveal shows.
    var revealVisible: Bool { !revealButton.isHidden }
    /// The text of the error of the bar.
    var errorShown: String { errorText.stringValue }
    /// True when the Copy tailnet link button can run.
    var tailnetEnabled: Bool { tailnetButton.isEnabled }
    /// The reason the Copy tailnet link button is off, else nil.
    var tailnetGate: String? { tailnetButton.gate }

    // MARK: WKNavigationDelegate

    /// A download of the page becomes a `WKDownload`: the bar asks where to save it (OVERSIRE-1001).
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        decisionHandler(DownloadPolicy.action(shouldDownload: navigationAction.shouldPerformDownload))
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        let attachment = (navigationResponse.response as? HTTPURLResponse)?
            .value(forHTTPHeaderField: "Content-Disposition")?.lowercased().contains("attachment") == true
        decisionHandler(DownloadPolicy.response(canShow: navigationResponse.canShowMIMEType, attachment: attachment))
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = downloads
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = downloads
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        fail(error.localizedDescription)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        fail(error.localizedDescription)
    }

    // MARK: NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        Self.windows = Self.windows.filter { $0.value !== self }
    }
}

extension ArtifactVersion {
    /// The name of the version in a list: "v5", or "v5 · snapshot" with a label.
    var listTitle: String {
        guard let label, !label.isEmpty else { return "v\(n)" }
        return "v\(n) · \(label)"
    }
}
