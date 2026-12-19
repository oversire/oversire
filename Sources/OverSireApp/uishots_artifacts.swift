import Cocoa
import OverSireCore

// ┊ OVERSIRE-977 The artifact-viewer scene of `--uishots` ┊

extension UIShots {
    /// The scene artifact-viewer: the viewer window with a static page, so the shot needs no daemon. With `saved`, the
    /// bar says that a download was saved and shows Reveal (OVERSIRE-1001).
    func artifactViewerScene(saved: Bool = false) {
        let at = Date()
        let row = ArtifactRow(id: "ui-preview-7k2q", name: "ui-preview", tickets: ["FRITZ-17"], machine: "mbp", kind: "html", tier: "A",
                              latest: 3, target: "mac", copy: ArtifactCopy(target: "mac", state: .published, version: 3, at: at),
                              local: "http://127.0.0.1:7690/artifacts/0123456789abcdef0123456789abcdef",
                              path: "/Users/fritz/.local/share/oversire/artifacts/store/ui-preview-7k2q/3", comments: 2, updatedAt: at,
                              draft: ArtifactDraft(files: 3, bytes: 2048, at: at.addingTimeInterval(-60)),
                              live: "http://127.0.0.1:7690/artifacts/0123456789abcdef0123456789abcdef/live")
        let w = ArtifactViewerWindow(row: row, client: nil)
        w.load = { web, _ in web.loadHTMLString(Self.viewerPage, baseURL: nil) }
        w.showWindow(nil)
        if saved {
            w.showSaved(URL(fileURLWithPath: "/Users/fritz/Downloads/ui-preview-v2.pdf"))
        }
        glance = w.window
    }

    /// A static page for the viewer: the host page of a daemon needs a daemon.
    private static let viewerPage = """
    <!doctype html><html><head><meta charset="utf-8"><title>ui-preview</title><style>
    :root { color-scheme: light dark; }
    body { font: 15px -apple-system, system-ui, sans-serif; padding: 40px; max-width: 720px; }
    h1 { font-size: 24px; margin: 0 0 12px; }
    p { line-height: 1.5; }
    .box { border: 1px solid rgba(128,128,128,.4); border-radius: 8px; padding: 16px; margin-top: 20px; }
    </style></head><body>
    <h1>Sign-in flow</h1>
    <p>The sign-in page of ACME, with the passkey button and the recovery link.</p>
    <div class="box"><strong>Canvas</strong><p>Three frames: the form, the passkey prompt, and the recovery sheet.</p></div>
    </body></html>
    """
}
