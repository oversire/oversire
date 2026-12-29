import SwiftUI
import WebKit

@main
struct OverSireApp: App {
    var body: some Scene {
        WindowGroup { FirstView() }
    }
}

private struct FirstView: UIViewRepresentable {
    func makeUIView(context: Context) -> WKWebView {
        let web = WKWebView()
        if let home = UserDefaults.standard.string(forKey: "homeAddress").flatMap(Home.base(address:)) {
            web.load(URLRequest(url: home.appending(path: "ui/")))
        }
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {}
}
