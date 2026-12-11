import Cocoa
import OverSireCore
import WebKit

// Markdown with markdown-it and highlight.js from the app bundle. No network.
// Rendered mode shows the document. Code mode shows the Markdown source, highlighted.
final class MarkdownView: NSView, WKNavigationDelegate {
    enum Mode: Int { case rendered, code }

    var onHeight: ((CGFloat) -> Void)?
    /// A double-click on the text. A double-click on a link does not call it.
    var onDoubleClick: (() -> Void)?
    private(set) var contentHeight: CGFloat = 0
    private(set) var text = ""
    private(set) var mode = Mode.rendered
    private let web: WheelPassingWebView
    private var ready = false
    private let assets: URL?

    /// `assets` is the folder of the scripts. The tests give `assets/markdown` of the repository.
    init(width: CGFloat, assets: URL? = MarkdownView.bundleAssets) {
        self.assets = assets
        let cfg = WKWebViewConfiguration()
        let relay = HeightRelay()
        cfg.userContentController.add(relay, name: "height")
        cfg.userContentController.add(relay, name: "edit")
        cfg.userContentController.add(relay, name: "mermaid")
        cfg.userContentController.add(relay, name: "diagram")
        web = WheelPassingWebView(frame: NSRect(x: 0, y: 0, width: width, height: 20), configuration: cfg)
        super.init(frame: web.frame)
        relay.view = self
        web.setValue(false, forKey: "drawsBackground")
        web.navigationDelegate = self
        web.autoresizingMask = [.width, .height]
        addSubview(web)
        web.loadHTMLString(assets == Self.bundleAssets ? Self.bundlePage : Self.page(assets: assets), baseURL: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ text: String, mode: Mode) {
        guard text != self.text || mode != self.mode else { return }
        if text != self.text { contentHeight = 0 }
        self.text = text
        self.mode = mode
        if ready { render() }
    }

    private func render() {
        guard let json = try? JSONSerialization.data(withJSONObject: [text]),
              let arg = String(data: json, encoding: .utf8) else { return }
        web.evaluateJavaScript("render(\(arg)[0], \(mode.rawValue))")
    }

    fileprivate func reported(_ h: CGFloat) {
        let h = ceil(h)
        guard abs(h - contentHeight) > 1 else { return }
        contentHeight = h
        onHeight?(h)
    }

    fileprivate func doubleClicked() { onDoubleClick?() }

    /// Runs a script in the page and gives its result. For tests.
    func evaluate(_ js: String) async -> Any? {
        await withCheckedContinuation { c in web.evaluateJavaScript(js) { r, _ in c.resume(returning: r) } }
    }

    // The page asks for Mermaid when it has a diagram. The script is large, so it loads only then.
    fileprivate func loadMermaid() {
        let script = assets == Self.bundleAssets ? Self.mermaidScript : Self.asset("mermaid.min.js", in: assets)
        guard !script.isEmpty else { return }
        web.evaluateJavaScript(script) { [weak self] _, _ in
            self?.web.evaluateJavaScript("mermaidReady()")
        }
    }

    fileprivate func openDiagram(_ body: Any) {
        guard let d = body as? [String: Any], let svg = d["svg"] as? String, !svg.isEmpty else { return }
        DiagramWindow.show(svg: svg, source: d["source"] as? String ?? "")
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        ready = true
        render()
    }

    // Links open in the browser. The view itself never navigates.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if action.navigationType == .linkActivated, let url = action.request.url {
            NSWorkspace.shared.open(url)
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    static let bundleAssets = Bundle.main.resourceURL?.appendingPathComponent("markdown")
    private static let bundlePage = page(assets: bundleAssets)
    private static let mermaidScript = asset("mermaid.min.js", in: bundleAssets)

    private static func asset(_ name: String, in dir: URL?) -> String {
        dir.flatMap { try? String(contentsOf: $0.appendingPathComponent(name), encoding: .utf8) } ?? ""
    }

    // The scripts and styles come from one folder: Contents/Resources/markdown, or assets/markdown in the tests.
    static func page(assets dir: URL?) -> String {
        func asset(_ name: String) -> String { MarkdownView.asset(name, in: dir) }
        return """
        <!doctype html><html><head><meta charset="utf-8">
        <style>\(asset("github.min.css"))</style>
        <style>@media (prefers-color-scheme: dark) { \(asset("github-dark.min.css")) }</style>
        <style>
        :root { color-scheme: light dark; }
        html, body { margin: 0; padding: 0; background: transparent; overflow: hidden; }
        body { font: 12.5px/1.5 -apple-system, system-ui, sans-serif; color: #1f2328; -webkit-user-select: text; }
        @media (prefers-color-scheme: dark) { body { color: #e6edf3; } a { color: #58a6ff; } }
        #root > :first-child { margin-top: 0; }
        #root > :last-child { margin-bottom: 0; }
        h1, h2, h3, h4 { margin: 14px 0 6px; line-height: 1.25; }
        h1 { font-size: 17px; } h2 { font-size: 15px; } h3 { font-size: 13.5px; } h4 { font-size: 12.5px; }
        p, ul, ol, blockquote, table, pre { margin: 0 0 8px; }
        ul, ol { padding-left: 20px; }
        li.task-list-item { list-style: none; margin-left: -18px; }
        li.task-list-item input { margin: 0 6px 0 0; vertical-align: -1px; }
        a { color: #0969da; text-decoration: none; }
        code { font: 11.5px ui-monospace, SFMono-Regular, Menlo, monospace; background: rgba(127,127,127,.15);
               padding: 1px 4px; border-radius: 4px; }
        pre { padding: 8px 10px; border-radius: 6px; overflow-x: auto; background: rgba(127,127,127,.1); }
        pre code, pre.hljs code { background: none; padding: 0; }
        pre.hljs { background: rgba(127,127,127,.1); }
        pre.src { white-space: pre-wrap; word-break: break-word; }
        blockquote { padding: 0 10px; border-left: 3px solid rgba(127,127,127,.4); opacity: .85; }
        table { border-collapse: collapse; display: block; overflow-x: auto; max-width: 100%; }
        th, td { border: 1px solid rgba(127,127,127,.3); padding: 3px 8px; vertical-align: top; }
        th { background: rgba(127,127,127,.08); text-align: left; }
        td.short, th.short { white-space: nowrap; }
        hr { border: 0; border-top: 1px solid rgba(127,127,127,.3); }
        img { max-width: 100%; }
        .img-wait { display: inline-flex; align-items: center; justify-content: center; width: 240px; height: 140px; max-width: 100%;
                    border-radius: 6px; background: rgba(127,127,127,.12); }
        .img-wait::after { content: ""; width: 16px; height: 16px; border-radius: 50%; border: 2px solid rgba(127,127,127,.35);
                           border-top-color: rgba(127,127,127,.9); animation: spin .8s linear infinite; }
        .img-wait img { display: none; }
        @keyframes spin { to { transform: rotate(360deg); } }
        @media (prefers-reduced-motion: reduce) { .img-wait::after { animation: none; } }
        .mm { position: relative; margin: 0 0 8px; padding: 36px 12px 12px; border: 1px solid rgba(127,127,127,.3);
              border-radius: 8px; background: #fff; overflow-x: auto; }
        @media (prefers-color-scheme: dark) { .mm { background: #15161A; } }
        .mm-body svg { display: block; margin: 0 auto; max-width: 100%; height: auto; }
        .mm-body svg .node rect, .mm-body svg .cluster rect { rx: 8px; ry: 8px; }
        .mm-bar { position: absolute; top: 6px; right: 6px; display: flex; gap: 6px; opacity: 0; transition: opacity .12s; }
        .mm:hover .mm-bar, .mm:focus-within .mm-bar, .mm.mm-failed .mm-bar { opacity: 1; }
        .mm-seg { display: flex; border: 1px solid rgba(127,127,127,.35); border-radius: 6px; overflow: hidden; }
        .mm-bar button { font: 11.5px -apple-system, system-ui, sans-serif; color: inherit; background: transparent; border: 0;
                         padding: 2px 9px; cursor: pointer; }
        .mm-seg button + button { border-left: 1px solid rgba(127,127,127,.35); }
        .mm-bar button[aria-pressed="true"] { background: rgba(127,127,127,.18); }
        .mm-x { display: inline-flex; align-items: center; border: 1px solid rgba(127,127,127,.35) !important; border-radius: 6px; }
        .mm-bar button:focus-visible { outline: 2px solid #0072B2; outline-offset: 1px; }
        .mm-wait { height: 120px; display: flex; align-items: center; justify-content: center; gap: 8px; opacity: .75; }
        .mm-spin { width: 14px; height: 14px; border-radius: 50%; border: 2px solid rgba(127,127,127,.35);
                   border-top-color: rgba(127,127,127,.9); animation: spin .8s linear infinite; }
        @media (prefers-reduced-motion: reduce) { .mm-spin { animation: none; } }
        .mm-src, .mm-lines { margin: 0; background: none; padding: 0; }
        .mm-err { display: flex; align-items: center; gap: 6px; margin-bottom: 6px; color: #A86F00; }
        @media (prefers-color-scheme: dark) { .mm-err { color: #E9A21A; } }
        .mm-ln { display: block; white-space: pre; }
        .mm-no { display: inline-block; width: 2.2em; padding-right: 8px; text-align: right; opacity: .6; }
        .mm-bad { background: rgba(233,162,26,.16); box-shadow: inset 3px 0 #A86F00; }
        details.plan { margin: 0 0 8px; }
        details.plan > summary { list-style: none; cursor: pointer; display: flex; align-items: baseline; gap: 8px; }
        details.plan > summary::-webkit-details-marker { display: none; }
        details.plan > summary::before { content: "▸"; display: inline-block; width: 10px; opacity: .6; transition: transform .12s; }
        details.plan[open] > summary::before { transform: rotate(90deg); }
        details.plan > summary h2 { display: inline; margin: 0; }
        .plan-count { font-size: 12px; opacity: .7; }
        details.plan > div { padding: 6px 0 0 18px; }
        </style>
        <script>\(asset("highlight.min.js"))</script>
        <script>\(asset("markdown-it.min.js"))</script>
        <script>\(asset("markdown-it-task-lists.min.js"))</script>
        <script>\(asset("diagrams.js"))</script>
        </head><body><div id="root"></div>
        <script>
        function block(html) { return '<pre class="hljs"><code>' + html + '</code></pre>'; }
        const md = window.markdownit({ html: false, linkify: true, breaks: false,
          highlight: function (src, lang) {
            try {
              if (lang && hljs.getLanguage(lang)) return block(hljs.highlight(src, { language: lang, ignoreIllegals: true }).value);
              return block(hljs.highlightAuto(src).value);
            } catch (e) { return ''; }
          } });
        if (window.markdownitTaskLists) md.use(window.markdownitTaskLists);
        if (window.mermaidFence) window.mermaidFence(md);
        const root = document.getElementById('root');
        function report() { window.webkit.messageHandlers.height.postMessage(root.getBoundingClientRect().height); }
        function render(src, mode) {
          if (mode === 1) {
            root.innerHTML = '<pre class="hljs src"><code>' + hljs.highlight(src, { language: 'markdown' }).value + '</code></pre>';
          } else {
            root.innerHTML = md.render(src);
            // Short cells, for example keys like TREBI-297, do not wrap.
            root.querySelectorAll('td, th').forEach(c => { if (c.textContent.trim().length <= 14) c.classList.add('short'); });
            // A fixed-size box with a spinner holds the place of an image that loads.
            root.querySelectorAll('img').forEach(i => {
              if (i.complete) return;
              const w = document.createElement('span');
              w.className = 'img-wait';
              w.setAttribute('role', 'img');
              w.setAttribute('aria-label', 'Loading image');
              i.replaceWith(w); w.appendChild(i);
              const done = () => { w.replaceWith(i); report(); };
              i.addEventListener('load', done); i.addEventListener('error', done);
            });
            if (window.afterRender) window.afterRender(root);
          }
          report();
        }
        new ResizeObserver(report).observe(root);
        document.addEventListener('dblclick', e => {
          if (!e.target.closest('a, button, summary, .mm')) window.webkit.messageHandlers.edit.postMessage(1);
        });
        </script></body></html>
        """
    }
}

// The page fits its content, so vertical wheel events go to the scroll view around it.
private final class WheelPassingWebView: WKWebView {
    override func scrollWheel(with event: NSEvent) {
        if abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) { nextResponder?.scrollWheel(with: event) }
        else { super.scrollWheel(with: event) }
    }
}

// The content controller keeps its handlers. A weak link avoids a cycle with the view.
private final class HeightRelay: NSObject, WKScriptMessageHandler {
    weak var view: MarkdownView?
    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        if message.name == "edit" { view?.doubleClicked() }
        else if message.name == "mermaid" { view?.loadMermaid() }
        else if message.name == "diagram" { view?.openDiagram(message.body) }
        else if let h = message.body as? Double { view?.reported(CGFloat(h)) }
    }
}
