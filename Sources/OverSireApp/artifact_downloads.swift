import AppKit
import WebKit

// ┊ OVERSIRE-1001 The downloads of a viewer window: each download asks where to save ┊

/// The policy of a navigation of the viewer: a download becomes a `WKDownload`, the rest loads in the web view.
enum DownloadPolicy {
    /// `.download` when the action asks for a download, else `.allow`.
    static func action(shouldDownload: Bool) -> WKNavigationActionPolicy {
        shouldDownload ? .download : .allow
    }

    /// `.download` for an attachment or a type that the web view cannot show, else `.allow`.
    static func response(canShow: Bool, attachment: Bool) -> WKNavigationResponsePolicy {
        attachment || !canShow ? .download : .allow
    }
}

/// The downloads of one viewer window (OVERSIRE-1001). A download asks where to save the file, with the name that the
/// page gives. When the file is saved, the window says so in its bar and offers Reveal.
final class ArtifactDownloads: NSObject, WKDownloadDelegate {
    private let destination: (String) async -> URL?
    private let saved: (URL) -> Void
    private let failed: (String) -> Void
    /// The file of the download in progress.
    private var file: URL?

    init(destination: @escaping (String) async -> URL?, saved: @escaping (URL) -> Void, failed: @escaping (String) -> Void) {
        self.destination = destination
        self.saved = saved
        self.failed = failed
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        await file(named: suggestedFilename)
    }

    func downloadDidFinish(_ download: WKDownload) {
        if let file { finish(at: file) }
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        failed(error.localizedDescription)
    }

    /// The file of a download, or nil to cancel it. An existing file goes away first: the save panel already asked to
    /// replace it. The tests call this seam because `WKDownload` has no public init.
    func file(named name: String) async -> URL? {
        guard let url = await destination(name) else { return nil }
        try? FileManager.default.removeItem(at: url)
        file = url
        return url
    }

    /// The seam of the tests: `WKDownload` has no public init.
    func finish(at url: URL) {
        saved(url)
    }
}

/// Asks where to save a file: a save panel as a sheet on the window, in Downloads, with the suggested name. Cancel
/// gives nil.
@MainActor
func savePanelDestination(for window: NSWindow?) -> (String) async -> URL? {
    { name in
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        let response: NSApplication.ModalResponse = await withCheckedContinuation { cont in
            if let window {
                panel.beginSheetModal(for: window) { cont.resume(returning: $0) }
            } else {
                panel.begin { cont.resume(returning: $0) }
            }
        }
        return response == .OK ? panel.url : nil
    }
}
