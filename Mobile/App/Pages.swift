import SwiftUI
import WebKit

/// The home, the tabs and one web view for each loaded tab. The twin of `WebPages` of the shim.
@MainActor
final class Pages: NSObject, ObservableObject, WKScriptMessageHandler, WKDownloadDelegate {
    private let defaults: UserDefaults
    @Published private(set) var home: Home?
    /// `HomeView` shows over the pages.
    @Published var changing = false
    @Published private(set) var list: TabList {
        didSet {
            list.save(defaults)
            if let page = list.selected.flatMap({ list[$0] })?.page { defaults.set(page, forKey: "lastPage") }
        }
    }
    /// The mark of the sidebar that each page gives for its tab.
    @Published private(set) var icons: [Int: UIImage] = [:]
    /// A tab with no web view loads its page when it is selected.
    private var webs: [Int: WebTab] = [:]
    private var files: [ObjectIdentifier: URL] = [:]
    private var sheets: Task<Void, Never>?

    init(defaults: UserDefaults) {
        self.defaults = defaults
        _list = Published(wrappedValue: TabList(defaults: defaults))
        super.init()
        home = Self.home(address)
        if let home { select(defaults.string(forKey: "lastPage").flatMap(home.page(saved:)) ?? home.ui("")) }
    }

    /// The address as the user typed it.
    var address: String { defaults.string(forKey: "homeAddress") ?? "" }

    private static func home(_ address: String) -> Home? {
        Home.base(address: address).map { Home(machine: $0.host() ?? "", api: $0, token: nil, pages: $0) }
    }

    /// False for a text that is not an address. A new origin keeps only the pinned tabs.
    func connect(_ address: String) -> Bool {
        guard let new = Self.home(address) else { return false }
        if new.pages != home?.pages {
            list.tabs.forEach { list.close($0.id) }
            webs = [:]
            icons = [:]
        }
        home = new
        defaults.set(address, forKey: "homeAddress")
        changing = false
        select(new.ui(""))
        return true
    }

    func open(link: URL) {
        guard let url = home?.page(link: link) else { return }
        changing = false
        select(url)
    }

    /// All tabs have the same zoom.
    var zoom: Double {
        get { defaults.object(forKey: "pageZoom") as? Double ?? 1 }
        set {
            defaults.set(min(max(newValue, 0.5), 3), forKey: "pageZoom")
            webs.values.forEach { $0.scale() }
        }
    }

    // MARK: Tabs

    var current: WebTab? { list.selected.flatMap { webs[$0] } }

    /// Shows the tab that has this page, else a new tab.
    func select(_ url: URL) {
        guard let id = list.tabs.last(where: { $0.page == Self.path(url) })?.id else { return add(url) }
        show(id)
        if webs[id]?.problem != nil { webs[id]?.load(url) }
    }

    func add(_ url: URL) { show(list.add(Self.path(url))) }

    func show(_ id: Int) {
        list.select(id)
        guard webs[id] == nil, let saved = list[id] else { return }
        let tab = WebTab(self, id: id)
        webs[id] = tab
        if let url = home?.page(saved: saved.page) { tab.load(url) }
    }

    func close(_ id: Int) {
        guard list.close(id) else { return }
        webs[id] = nil
        icons[id] = nil
        if let next = list.selected { show(next) } else { newTab() }
    }

    func newTab() { if let home { add(home.ui("")) } }

    func pin(_ id: Int, _ on: Bool) {
        list.pin(id, on)
        webs[id]?.mark()
    }

    func move(_ id: Int, by: Int) { list.move(id, by: by) }

    func step(_ by: Int) {
        list.step(by)
        if let id = list.selected { show(id) }
    }

    /// A tab has another page or title.
    func changed(_ tab: WebTab) {
        list.update(tab.id, page: tab.page.map(Self.path), title: tab.title)
    }

    private static func path(_ url: URL) -> String {
        url.path(percentEncoded: true) + (url.query(percentEncoded: true).map { "?\($0)" } ?? "")
            + (url.fragment(percentEncoded: true).map { "#\($0)" } ?? "")
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let id = webs.first(where: { $0.value.web === message.webView })?.key,
              let said = TabMessage(message.body, mainFrame: message.frameInfo.isMainFrame, from: message.webView?.url, home: home)
        else { return }
        switch said {
        case .mark(let view, let data, let template):
            list.update(id, view: view)
            icons[id] = data.flatMap(UIImage.init(data:))?.withRenderingMode(template ? .alwaysTemplate : .alwaysOriginal)
        case .open(let url): select(url)
        }
    }

    // MARK: The selected page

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

    func back() { current?.web.goBack() }
    func forward() { current?.web.goForward() }
    func reload() { current?.reload() }

    /// Loads each page again whose web process ended in the background.
    func active() { webs.values.forEach { $0.active() } }

    private func link(_ id: Int) -> URL? { webs[id]?.page ?? list[id].flatMap { home?.page(saved: $0.page) } }

    func openInSafari(_ id: Int) { if let url = link(id) { UIApplication.shared.open(url) } }

    func copyLink(_ id: Int) { if let url = link(id) { UIPasteboard.general.url = url } }

    // MARK: Downloads

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        } catch {
            alert(error)
            return nil
        }
        let file = folder.appending(path: suggestedFilename)
        files[ObjectIdentifier(download)] = file
        return file
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let file = files.removeValue(forKey: ObjectIdentifier(download)) else { return }
        // The sheet has "Save to Files".
        present(UIActivityViewController(activityItems: [file], applicationActivities: nil)) { Self.remove(file) }
    }

    func download(_ download: WKDownload, didFailWithError error: any Error, resumeData: Data?) {
        if let file = files.removeValue(forKey: ObjectIdentifier(download)) { Self.remove(file) }
        if (error as? URLError)?.code != .cancelled { alert(error) }
    }

    private static func remove(_ file: URL) { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }

    private func alert(_ error: any Error) {
        let alert = UIAlertController(title: "The download failed", message: error.localizedDescription, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert)
    }

    /// The sheets come one after the other: a basket downloads each picture.
    private func present(_ sheet: UIViewController, closed: @escaping @MainActor () -> Void = {}) {
        sheets = Task { [sheets] in
            await sheets?.value
            let window = UIApplication.shared.connectedScenes.lazy.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
            var top = window?.rootViewController
            while let next = top?.presentedViewController { top = next }
            // On iPad the sheet is a popover and must have an anchor.
            if let anchor = current?.web.window == nil ? top?.view : current?.web, let popover = sheet.popoverPresentationController {
                popover.sourceView = anchor
                popover.sourceRect = CGRect(x: anchor.bounds.midX, y: anchor.bounds.midY, width: 0, height: 0)
                popover.permittedArrowDirections = []
            }
            top?.present(sheet, animated: true)
            // The completion handler of a share sheet can also run while the sheet stays open.
            // The first test comes late: a share sheet sets `presentingViewController` after `present` returns.
            repeat { try? await Task.sleep(for: .milliseconds(500)) } while sheet.presentingViewController != nil
            closed()
        }
    }
}
