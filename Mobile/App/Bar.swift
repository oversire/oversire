import SwiftUI

/// The top bar. Regular width: Back, Forward, the strip, "+" and the menu. Compact width: Back, the title and the menu.
struct Bar: View {
    @ObservedObject var pages: Pages
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.colorScheme) private var system

    var body: some View {
        Group {
            // iPadOS 26 puts window buttons at the top left of a window that is not full screen.
            if #available(iOS 26, *) { row.containerCornerOffset(.leading, sizeToFit: true) } else { row }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .foregroundStyle(ink)
        .tint(ink)
        .background((theme.map(Color.init(uiColor:)) ?? Color(uiColor: .systemBackground)).ignoresSafeArea(edges: .top))
        // Only the bar: the page inherits a scheme of the window, and it must follow the system.
        .environment(\.colorScheme, scheme)
    }

    private var theme: UIColor? { pages.current?.web.themeColor }

    private var scheme: ColorScheme {
        var (red, green, blue): (CGFloat, CGFloat, CGFloat) = (0, 0, 0)
        guard theme?.getRed(&red, green: &green, blue: &blue, alpha: nil) == true else { return system }
        return 0.299 * red + 0.587 * green + 0.114 * blue < 0.5 ? .dark : .light
    }

    // The text colors of the web app.
    private var ink: Color { scheme == .dark ? Self.rgb(0xEEF0F3) : Self.rgb(0x14161A) }
    private var mute: Color { scheme == .dark ? Self.rgb(0x9DA3AE) : Self.rgb(0x5A606B) }

    private static func rgb(_ hex: Int) -> Color {
        Color(red: Double(hex >> 16) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }

    private var selected: TabList.Tab? { pages.list.selected.flatMap { pages.list[$0] } }

    private func name(_ tab: TabList.Tab) -> String { tab.title.isEmpty ? "OverSire" : tab.title }

    private var row: some View {
        HStack(spacing: 0) {
            // A long press shows the last pages.
            Menu {
                ForEach(pages.backRows, id: \.place) { row in
                    Button(row.title) { pages.goBack(to: row.place) }
                }
            } label: {
                symbol("chevron.left")
            } primaryAction: {
                pages.back()
            }
            .disabled(!pages.canGoBack)
            .opacity(pages.canGoBack ? 1 : 0.45)
            .accessibilityLabel("Back")
            if width == .regular {
                Button(action: pages.forward) { symbol("chevron.right") }
                    .disabled(!pages.canGoForward)
                    .opacity(pages.canGoForward ? 1 : 0.45)
                    .accessibilityLabel("Forward")
                strip
                Button(action: pages.newTab) { symbol("plus") }.accessibilityLabel("New tab")
            } else {
                Text(selected.map(name) ?? "OverSire")
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity)
                    .accessibilityAddTraits(.isHeader)
            }
            Menu { menu } label: { symbol("ellipsis.circle") }.accessibilityLabel("Menu")
        }
        .padding(.horizontal, 4)
        .frame(height: 48)
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name).font(.body.weight(.medium)).frame(width: 44, height: 44).contentShape(Rectangle())
    }

    @ViewBuilder
    private var menu: some View {
        Picker("Tabs", selection: Binding(get: { pages.list.selected ?? 0 }, set: { pages.show($0) })) {
            ForEach(pages.list.tabs) { tab in
                if tab.pinned { Label(name(tab), systemImage: "pin").tag(tab.id) } else { Text(name(tab)).tag(tab.id) }
            }
        }
        Button("New tab", systemImage: "plus", action: pages.newTab)
        if let tab = selected {
            Button("Close tab", systemImage: "xmark") { pages.close(tab.id) }.disabled(tab.pinned)
            pinButton(tab)
            Button("Reload", systemImage: "arrow.clockwise", action: pages.reload)
            Button("Open in Safari", systemImage: "safari") { pages.openInSafari(tab.id) }
        }
        Button("Change home", systemImage: "house") { pages.changing = true }
    }

    private func pinButton(_ tab: TabList.Tab) -> some View {
        Button(tab.pinned ? "Unpin tab" : "Pin tab", systemImage: tab.pinned ? "pin.slash" : "pin") { pages.pin(tab.id, !tab.pinned) }
    }

    private var strip: some View {
        GeometryReader { space in
            ScrollViewReader { scroll in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        let share = space.size.width / CGFloat(max(pages.list.tabs.count, 1)) - 4
                        ForEach(pages.list.tabs) { tab in chip(tab).frame(width: min(max(share, 130), 230)).id(tab.id) }
                    }
                    .frame(height: space.size.height)
                }
                .onChange(of: pages.list.selected, initial: true) { _, id in
                    if let id { scroll.scrollTo(id) }
                }
            }
        }
        .padding(.horizontal, 6)
    }

    private func chip(_ tab: TabList.Tab) -> some View {
        let on = tab.id == pages.list.selected
        let title = name(tab)
        let shape = RoundedRectangle(cornerRadius: 9)
        return HStack(spacing: 0) {
            Button { pages.show(tab.id) } label: {
                HStack(spacing: 7) {
                    mark(pages.icons[tab.id])
                    // A cut in the middle keeps the view name, for example "Map".
                    Text(title).lineLimit(1).truncationMode(.middle)
                }
                .padding(.leading, 10)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .accessibilityLabel(tab.pinned ? "\(title), pinned" : title)
            .accessibilityAddTraits(on ? .isSelected : [])
            if tab.pinned {
                Image(systemName: "pin").font(.caption).frame(width: 44).accessibilityHidden(true)
            } else {
                Button { pages.close(tab.id) } label: {
                    Image(systemName: "xmark").font(.caption2.weight(.semibold)).frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("Close \(title)")
            }
        }
        .buttonStyle(.plain)
        .frame(height: 44)
        .font(.subheadline.weight(on ? .semibold : .regular))
        .foregroundStyle(on ? ink : mute)
        .background(shape.fill(ink.opacity(on ? 0.14 : 0)).padding(.vertical, 4))
        .contentShape(.contextMenuPreview, shape)
        .contextMenu {
            pinButton(tab)
            Button("Move left", systemImage: "arrow.left") { pages.move(tab.id, by: -1) }.disabled(!pages.list.canMove(tab.id, by: -1))
            Button("Move right", systemImage: "arrow.right") { pages.move(tab.id, by: 1) }.disabled(!pages.list.canMove(tab.id, by: 1))
            Button("Copy link", systemImage: "link") { pages.copyLink(tab.id) }
            Button("Open in Safari", systemImage: "safari") { pages.openInSafari(tab.id) }
            Button("Close tab", systemImage: "xmark") { pages.close(tab.id) }.disabled(tab.pinned)
        }
    }

    /// The icon of a page: a sign that takes the text color, or the mark of a project.
    @ViewBuilder
    private func mark(_ icon: UIImage?) -> some View {
        if let icon {
            let sign = icon.renderingMode == .alwaysTemplate
            Image(uiImage: icon).resizable().frame(width: sign ? 14 : 18, height: sign ? 14 : 18)
                .clipShape(RoundedRectangle(cornerRadius: sign ? 0 : 5))
        } else {
            Image(systemName: "doc")
        }
    }
}
