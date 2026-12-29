import SwiftUI

@main
struct OverSireApp: App {
    @StateObject private var pages = Pages(defaults: .standard)

    var body: some Scene {
        WindowGroup {
            RootView(pages: pages).onOpenURL { pages.open(link: $0) }
        }
    }
}

private struct RootView: View {
    @ObservedObject var pages: Pages
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Group {
            if pages.home == nil {
                HomeView(pages: pages)
            } else {
                VStack(spacing: 0) {
                    if let tab = pages.current {
                        if let problem = tab.problem {
                            ProblemView(text: problem, retry: tab.reload) { pages.changing = true }
                        } else {
                            WebHost(web: tab.web)
                        }
                    }
                }
                // The page handles the bottom edge and the keyboard.
                .ignoresSafeArea(.container, edges: .bottom)
                .ignoresSafeArea(.keyboard)
                .fullScreenCover(isPresented: $pages.changing) { HomeView(pages: pages) }
            }
        }
        .onChange(of: phase) { _, now in if now == .active { pages.active() } }
    }
}
