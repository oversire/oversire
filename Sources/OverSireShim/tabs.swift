import AppKit
import SwiftUI

// The tabs of the web window (OVERSIRE-1501): their order, their pins and the strip in the title bar.

/// The strip in the title bar.
struct TabBar: View {
    @ObservedObject var pages: WebPages
    @Environment(\.colorScheme) private var scheme
    @State private var hover: Int?
    @FocusState private var focus: Int?

    var body: some View {
        HStack(spacing: 2) {
            Menu { backRows } label: {
                Image(systemName: "chevron.left").frame(width: 30, height: 28).contentShape(Rectangle())
            } primaryAction: {
                pages.back(nil)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .modifier(BarButton())
            .contextMenu { backRows }
            .disabled(!pages.canGoBack)
            .opacity(pages.canGoBack ? 1 : 0.45)
            .accessibilityLabel("Back")
            .help("Back. Hold to see the last pages.")
            Button { pages.forward(nil) } label: {
                Image(systemName: "chevron.right").frame(width: 30, height: 28).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .modifier(BarButton())
            .disabled(!pages.canGoForward)
            // A plain button does not dim enough by itself.
            .opacity(pages.canGoForward ? 1 : 0.45)
            .accessibilityLabel("Forward")
            .help("Forward")
            strip.padding(.leading, 10)
        }
        .padding(.leading, 14)
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(ink)
    }

    // The text colors of the web app.
    private var ink: Color { scheme == .dark ? Self.rgb(0xEEF0F3) : Self.rgb(0x14161A) }
    private var mute: Color { scheme == .dark ? Self.rgb(0x9DA3AE) : Self.rgb(0x5A606B) }

    private static func rgb(_ hex: Int) -> Color {
        Color(red: Double(hex >> 16) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }

    private var backRows: some View {
        ForEach(pages.backRows, id: \.place) { row in
            Button(row.title) { pages.goBack(to: row.place) }
        }
    }

    private var strip: some View {
        GeometryReader { space in
            ScrollViewReader { scroll in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        // The width that each tab gets when the strip is full. The "+" takes 36 points.
                        let share = (space.size.width - 36) / CGFloat(max(pages.list.tabs.count, 1)) - 4
                        ForEach(pages.list.tabs) { tab in chip(tab, share: share).id(tab.id) }
                        Button { pages.newTab(nil) } label: {
                            Image(systemName: "plus").frame(width: 28, height: 28).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .modifier(BarButton())
                        .foregroundStyle(mute)
                        .accessibilityLabel("New tab")
                        .help("New tab")
                    }
                    .frame(height: space.size.height)
                }
                .onChange(of: pages.list.selected) { id in
                    if let id { scroll.scrollTo(id) }
                }
            }
        }
    }

    private func chip(_ tab: TabList.Tab, share: CGFloat) -> some View {
        let selected = tab.id == pages.list.selected
        let title = tab.title.isEmpty ? "OverSire" : tab.title
        func length(_ text: String) -> CGFloat {
            (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium)]).width.rounded(.up)
        }
        // 66 is all that is not text: the edges, the icon, the gaps and the close button.
        let width = min(max(min(length(title) + 66, share), 64), tab.pinned ? 180 : 230)
        // A narrow tab cuts the whole title. Else the view name stays.
        var tail = !tab.view.isEmpty && title.hasSuffix(": \(tab.view)") ? ": \(tab.view)" : ""
        if width - 66 < length(tail) + 24 { tail = "" }
        return ZStack(alignment: .trailing) {
            Button { pages.show(tab.id) } label: {
                HStack(spacing: 7) {
                    mark(pages.icons[tab.id]).frame(width: 18, height: 18)
                    HStack(spacing: 0) {
                        Text(title.dropLast(tail.count)).lineLimit(1)
                        Text(tail).fixedSize()
                    }
                }
                .padding(.leading, 9)
                .padding(.trailing, 31)
                .frame(width: width, height: 28, alignment: .leading)
                .contentShape(Rectangle())
                .clipped()
            }
            .focused($focus, equals: tab.id)
            .accessibilityLabel(tab.pinned ? "\(title), pinned" : title)
            .accessibilityAddTraits(selected ? .isSelected : [])
            Group {
                if tab.pinned {
                    Image(systemName: "pin").font(.system(size: 10)).frame(width: 20, height: 20).accessibilityHidden(true)
                } else {
                    Button { pages.close(tab.id) } label: {
                        Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)).frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                    }
                    .focused($focus, equals: -tab.id)
                    .opacity(selected || hover == tab.id || focus.map(abs) == tab.id ? 1 : 0)
                    .accessibilityLabel("Close \(title)")
                }
            }
            .padding(.trailing, 4)
        }
        .buttonStyle(.plain)
        .foregroundStyle(selected ? ink : mute)
        .background(RoundedRectangle(cornerRadius: 7).fill(ink.opacity(selected ? 0.14 : hover == tab.id ? 0.07 : 0)))
        .onHover { over in
            if over { hover = tab.id } else if hover == tab.id { hover = nil }
        }
        .help(title)
        .contextMenu { menu(tab) }
    }

    /// The icon of a page: a sign that takes the text color, or the mark of a project.
    @ViewBuilder
    private func mark(_ icon: NSImage?) -> some View {
        if let icon, icon.isTemplate {
            Image(nsImage: icon).renderingMode(.template).resizable().frame(width: 14, height: 14)
        } else if let icon {
            Image(nsImage: icon).resizable().clipShape(RoundedRectangle(cornerRadius: 5))
        } else {
            Image(systemName: "doc")
        }
    }

    @ViewBuilder
    private func menu(_ tab: TabList.Tab) -> some View {
        Button(tab.pinned ? "Unpin tab" : "Pin tab") { pages.pin(tab.id, !tab.pinned) }
        Button("Move left") { pages.move(tab.id, by: -1) }.disabled(!pages.list.canMove(tab.id, by: -1))
        Button("Move right") { pages.move(tab.id, by: 1) }.disabled(!pages.list.canMove(tab.id, by: 1))
        Divider()
        Button("Copy link") { pages.copyLink(tab.id) }
        Button("Open in the browser") { pages.openInBrowser(tab.id) }
        Divider()
        Button("Close tab") { pages.close(tab.id) }.keyboardShortcut("w").disabled(tab.pinned)
        Button("Close the other tabs") { pages.closeOthers(tab.id) }
    }
}

/// The shape of a button of the bar under the pointer.
private struct BarButton: ViewModifier {
    @State private var over = false
    @Environment(\.isEnabled) private var enabled

    func body(content: Content) -> some View {
        content
            .frame(width: 30, height: 28)
            .background(RoundedRectangle(cornerRadius: 7).fill(.primary.opacity(over && enabled ? 0.12 : 0)))
            .onHover { over = $0 }
    }
}
