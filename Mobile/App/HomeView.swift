import SwiftUI

/// The address of the home: the first screen, and "Change home".
struct HomeView: View {
    @ObservedObject var pages: Pages
    @State private var address: String
    @State private var wrong = false
    @FocusState private var typing: Bool
    @Environment(\.dynamicTypeSize) private var textSize

    init(pages: Pages) {
        self.pages = pages
        _address = State(initialValue: pages.address)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("OverSire").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                Text("Type the address of your home, for example mbp.example.ts.net. Then run `oversire web pair` on the home and type its 6 digits. An address outside of Tailscale must start with https.")
                TextField("Address of the home", text: $address)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .onSubmit(connect)
                    .focused($typing)
                    .accessibilityLabel("Address of the home")
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44)
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(.secondary))
                    // The field is lower than the box, and the whole box must take a tap.
                    .contentShape(Rectangle())
                    .onTapGesture { typing = true }
                if wrong {
                    Label("This is not an address.", systemImage: "exclamationmark.triangle")
                        .onAppear { AccessibilityNotification.Announcement("This is not an address.").post() }
                }
                // At the largest text sizes, two buttons in one row break their words.
                let buttons = textSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 16)) : AnyLayout(HStackLayout(spacing: 16))
                buttons {
                    Button("Connect", action: connect).buttonStyle(.borderedProminent)
                    if pages.home != nil {
                        Button("Cancel") { pages.changing = false }.buttonStyle(.bordered).tint(.primary)
                            .keyboardShortcut(.cancelAction)
                    }
                }
                .controlSize(.large)
            }
            .padding(24)
            .frame(maxWidth: 520)
            .frame(maxWidth: .infinity)
        }
        .onChange(of: address) { wrong = false }
    }

    private func connect() { wrong = !pages.connect(address) }
}

/// Shows in place of a page that did not load.
struct ProblemView: View {
    let text: String
    let retry: () -> Void
    let change: () -> Void

    var body: some View {
        // A phone on its side cannot show the largest text in one screen.
        ViewThatFits(in: .vertical) {
            content
            ScrollView { content }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { AccessibilityNotification.Announcement(text).post() }
    }

    private var content: some View {
        VStack(spacing: 16) {
            Label(text, systemImage: "exclamationmark.triangle").multilineTextAlignment(.center)
            Button("Try again", action: retry).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            Button("Change home", action: change).buttonStyle(.bordered).tint(.primary)
        }
        .controlSize(.large)
        .padding(24)
        .frame(maxWidth: .infinity)
    }
}
