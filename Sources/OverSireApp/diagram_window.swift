import Cocoa
import WebKit

/// One Mermaid diagram, large, in its own window: zoom, fit, copy the source. Esc closes it.
final class DiagramWindow: NSWindowController, NSWindowDelegate, WKScriptMessageHandler {
    private static var open: [DiagramWindow] = []
    private let web: WKWebView
    private let source: String
    private let zoomLabel = NSTextField.text("100%", size: 12, color: Palette.mut)

    static func show(svg: String, source: String) {
        let w = DiagramWindow(svg: svg, source: source)
        open.append(w)
        w.showWindow(nil)
    }

    private init(svg: String, source: String) {
        self.source = source
        let cfg = WKWebViewConfiguration()
        let relay = WeakHandler()
        cfg.userContentController.add(relay, name: "zoom")
        web = WKWebView(frame: .zero, configuration: cfg)
        web.setValue(false, forKey: "drawsBackground")
        web.allowsMagnification = true
        let win = EscWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 620), styleMask: [.titled, .closable, .resizable, .miniaturizable],
                            backing: .buffered, defer: false)
        win.title = "Diagram"
        win.isReleasedWhenClosed = false
        win.backgroundColor = Palette.bg
        super.init(window: win)
        relay.target = self
        win.delegate = self

        let bar = NSStackView(h: [
            ActionButton("", symbol: "minus.magnifyingglass") { [weak self] in self?.run("zoomBy(0.8)") },
            zoomLabel,
            ActionButton("", symbol: "plus.magnifyingglass") { [weak self] in self?.run("zoomBy(1.25)") },
            ActionButton("Fit") { [weak self] in self?.run("fit()") },
            Spacer(),
            ActionButton("Copy source", symbol: "doc.on.doc") { [weak self] in self?.copySource() },
            ActionButton("Close") { [weak self] in self?.close() },
        ], spacing: 8)
        for (b, label) in zip(bar.arrangedSubviews.compactMap { $0 as? ActionButton }.prefix(2), ["Zoom out", "Zoom in"]) {
            b.setAccessibilityLabel(label)
            b.toolTip = label
        }
        let hint = NSTextField.text("Drag to move. Pinch to zoom. Esc closes.", size: 12, color: Palette.dim)
        let root = NSStackView(v: [bar, web, hint], spacing: 8)
        root.edgeInsets = NSEdgeInsets(top: 10, left: 14, bottom: 10, right: 14)
        bar.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -28).isActive = true
        web.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -28).isActive = true
        web.setContentHuggingPriority(.defaultLow, for: .vertical)
        win.contentView = root
        win.center()
        web.loadHTMLString(Self.page(svg: svg), baseURL: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    private func run(_ js: String) { web.evaluateJavaScript(js) }

    private func copySource() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(source, forType: .string)
    }

    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        if let z = message.body as? Double { zoomLabel.stringValue = "\(Int((z * 100).rounded()))%" }
    }

    func windowWillClose(_ notification: Notification) {
        web.configuration.userContentController.removeScriptMessageHandler(forName: "zoom")
        Self.open.removeAll { $0 === self }
    }

    // The SVG keeps its own size from the view box. Zoom sets its width and height.
    private static func page(svg: String) -> String {
        """
        <!doctype html><html><head><meta charset="utf-8"><style>
        :root { color-scheme: light dark; }
        html, body { margin: 0; height: 100%; background: transparent; }
        #pane { height: 100%; overflow: auto; cursor: grab; display: grid; place-items: center; }
        #pane.drag { cursor: grabbing; }
        #pane svg { max-width: none !important; display: block; margin: 24px; }
        </style></head><body><div id="pane">\(svg)</div><script>
        const pane = document.getElementById('pane'), svg = pane.querySelector('svg');
        const vb = svg.viewBox.baseVal, w = vb && vb.width || svg.getBBox().width, h = vb && vb.height || svg.getBBox().height;
        svg.removeAttribute('style'); svg.removeAttribute('width'); svg.removeAttribute('height');
        let scale = 1;
        function set(s) {
          scale = Math.max(0.2, Math.min(s, 8));
          svg.style.width = (w * scale) + 'px'; svg.style.height = (h * scale) + 'px';
          window.webkit.messageHandlers.zoom.postMessage(scale);
        }
        function zoomBy(f) { set(scale * f); }
        function fit() { set(Math.min((pane.clientWidth - 48) / w, (pane.clientHeight - 48) / h, 3)); }
        let from = null;
        pane.addEventListener('mousedown', e => { from = { x: e.clientX, y: e.clientY, l: pane.scrollLeft, t: pane.scrollTop }; pane.classList.add('drag'); });
        window.addEventListener('mousemove', e => { if (from) { pane.scrollLeft = from.l - (e.clientX - from.x); pane.scrollTop = from.t - (e.clientY - from.y); } });
        window.addEventListener('mouseup', () => { from = null; pane.classList.remove('drag'); });
        fit();
        </script></body></html>
        """
    }
}

// Esc closes the window.
private final class EscWindow: NSWindow {
    override func cancelOperation(_ sender: Any?) { close() }
}

// The content controller keeps its handlers. A weak link avoids a cycle with the window.
private final class WeakHandler: NSObject, WKScriptMessageHandler {
    weak var target: DiagramWindow?
    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(c, didReceive: message)
    }
}
