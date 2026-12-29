import SwiftUI

@main
struct OverSireApp: App {
    @StateObject private var pages = Pages(defaults: .standard)

    var body: some Scene {
        WindowGroup {
            RootView(pages: pages).onOpenURL { pages.open(link: $0) }
        }
        .commands { PageCommands(pages: pages) }
    }
}

/// The keys of the window of the shim, for a keyboard.
struct PageCommands: Commands {
    @ObservedObject var pages: Pages

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Tab", action: pages.newTab).keyboardShortcut("t")
            Button("Close Tab") { if let id = pages.list.selected { pages.close(id) } }.keyboardShortcut("w")
        }
        CommandGroup(after: .toolbar) {
            Button("Back", action: pages.back).keyboardShortcut("[")
            Button("Forward", action: pages.forward).keyboardShortcut("]")
            Button("Reload Page", action: pages.reload).keyboardShortcut("r")
            Button("Actual Size") { pages.zoom = 1 }.keyboardShortcut("0")
            Button("Zoom In") { pages.zoom += 0.1 }.keyboardShortcut("+")
            Button("Zoom Out") { pages.zoom -= 0.1 }.keyboardShortcut("-")
        }
        CommandMenu("Tabs") {
            Button("Show Next Tab") { pages.step(1) }.keyboardShortcut(.tab, modifiers: .control)
            Button("Show Previous Tab") { pages.step(-1) }.keyboardShortcut(.tab, modifiers: [.control, .shift])
            ForEach(1...9, id: \.self) { place in
                Button("Tab \(place)") {
                    if pages.list.tabs.indices.contains(place - 1) { pages.show(pages.list.tabs[place - 1].id) }
                }
                .keyboardShortcut(KeyEquivalent(Character("\(place)")))
            }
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
                    Bar(pages: pages)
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
