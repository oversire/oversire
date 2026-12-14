import Cocoa

// Settings › Agents › Prices. OVERSIRE-902 fills it. The route shows the Agents tab until then.
extension SettingsPage {
    func pricesTab(_ b: NSStackView) {
        b.addFull(NSTextField.text("Prices come with a later change.", size: 12, color: Palette.dim))
    }
}
