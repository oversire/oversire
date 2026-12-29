import SwiftUI
import WebKit

/// One web view: the page of one tab. The twin of `WebTab` of the shim.
@MainActor
final class WebTab: NSObject, WKNavigationDelegate, WKUIDelegate {
    let id: Int
    let web: WKWebView
    /// The text of `ProblemView`, which shows in place of the page.
    private(set) var problem: String?
    private unowned let pages: Pages
    /// The last `/ui/` page that the main frame asked for. The web view forgets a page that did not load.
    private var wanted: URL?
    /// The title of each page for the Back list. The history of WebKit can keep an old one.
    private var titles: [URL: String] = [:]
    private var watches: [NSKeyValueObservation] = []
    private var ended = Date.distantPast
    /// The web process ended in the background.
    private var lost = false

    init(_ pages: Pages, id: Int) {
        self.pages = pages
        self.id = id
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        config.applicationNameForUserAgent = "OverSire/\(version) Safari/605.1.15"
        config.userContentController.add(pages, name: "oversireTab")
        // The daemon names the browser from the User-Agent. The default on iPad says "Macintosh".
        config.defaultWebpagePreferences.preferredContentMode = .mobile
        // A frame of an artifact can ask the page for a window. With no tap there must be none.
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        web = WKWebView(frame: .zero, configuration: config)
        super.init()
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsBackForwardNavigationGestures = true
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
    var page: URL? { problem != nil ? wanted : web.url ?? wanted }

    /// The title of the page with no name of the app. Nil while there is none.
    var title: String? {
        guard let title = web.title, !title.isEmpty else { return nil }
        let app = " · OverSire"
        return title.hasSuffix(app) ? String(title.dropLast(app.count)) : title
    }

    func load(_ url: URL) {
        wanted = url
        if problem != nil {
            problem = nil
            report()
        }
        web.load(URLRequest(url: url))
    }

    private func fail(_ text: String) {
        problem = text
        report()
    }

    func reload() {
        guard let page else { return }
        // A web view with no URL has nothing to reload.
        if problem != nil || web.url == nil { load(page) } else { web.reload() }
    }

    /// The web app of a pinned tab opens each other page in another tab.
    func mark() {
        let pinned = pages.list[id]?.pinned == true
        web.evaluateJavaScript(pinned ? "document.documentElement.dataset.tab = 'pinned'" : "delete document.documentElement.dataset.tab")
    }

    /// `pageZoom` on iOS draws the fixed bars of a page off the screen, so the viewport of the page gets the scale.
    func scale() {
        web.evaluateJavaScript("""
            document.querySelector('meta[name=viewport]')?.setAttribute('content', 'initial-scale=\(pages.zoom), viewport-fit=cover')
            """)
    }

    // MARK: Navigation

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        mark()
        scale()
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url, let home = pages.home else { return .cancel }
        if action.shouldPerformDownload, url.scheme == "blob" { return .download }
        // `createWebViewWith` decides for a new window. The CSP of the page holds the rule for a frame in it.
        guard action.targetFrame?.isMainFrame == true else { return .allow }
        switch home.place(url) {
        case .page(url):
            wanted = url
            return .allow
        case .page(let page): pages.select(page)
        case .browser: if action.navigationType == .linkActivated { await UIApplication.shared.open(url) }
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
        case .browser: UIApplication.shared.open(url)
        case .refuse, nil: break
        }
        return nil
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { download.delegate = pages }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        let error = error as NSError
        switch (error.domain, error.code) {
        // 102: a policy or a download stopped the load.
        case (NSURLErrorDomain, NSURLErrorCancelled), ("WebKitErrorDomain", 102): break
        case (NSURLErrorDomain, NSURLErrorAppTransportSecurityRequiresSecureConnection): fail("This address must use https.")
        case (NSURLErrorDomain, NSURLErrorCannotFindHost), (NSURLErrorDomain, NSURLErrorTimedOut),
             (NSURLErrorDomain, NSURLErrorCannotConnectToHost), (NSURLErrorDomain, NSURLErrorNotConnectedToInternet):
            fail("The home does not answer. Check that Tailscale is on.")
        default: fail(error.localizedDescription)
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // In the background a load can fail or end again.
        if UIApplication.shared.applicationState == .background {
            lost = true
            return
        }
        defer { ended = Date() }
        if Date().timeIntervalSince(ended) > 10 { return reload() }
        wanted = page
        fail("The page stopped two times.")
    }

    func active() {
        guard lost else { return }
        lost = false
        reload()
    }
}

/// Holds only the web view of the selected tab.
struct WebHost: UIViewRepresentable {
    let web: WKWebView

    func makeUIView(context: Context) -> UIView { UIView() }

    func updateUIView(_ host: UIView, context: Context) {
        // A web view that leaves and comes back loses its focus and its scroll position.
        guard web.superview !== host else { return }
        host.subviews.forEach { $0.removeFromSuperview() }
        web.frame = host.bounds
        web.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.addSubview(web)
    }
}
