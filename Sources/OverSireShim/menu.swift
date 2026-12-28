import AppKit

enum MenuCommand: Equatable {
    case hot(HotAction), pair, hotkeys, loginItem, update, install, about, quit
}

struct MenuInfo {
    var look: LightLook
    /// The name of the home. Nil asks for a pair.
    var home: String?
    var shortcuts: [HotAction: KeyShortcut] = [:]
    var loginItem = LoginItemState.off
    var update = Updater.State.idle
}

/// The light in the menu bar, its menu and the click.
@MainActor
final class StatusMenu: NSObject {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let info: () -> MenuInfo
    private let run: (MenuCommand) -> Void
    private let click: (NSView) -> Void
    private var shown: LightLook?

    var button: NSStatusBarButton? { item.button }

    init(info: @escaping () -> MenuInfo, run: @escaping (MenuCommand) -> Void, click: @escaping (NSView) -> Void) {
        self.info = info
        self.run = run
        self.click = click
        super.init()
        // The name of the app, so the light keeps its place.
        item.autosaveName = "OverSireStatusItem"
        button?.target = self
        button?.action = #selector(clicked)
        button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
    }

    func show(_ look: LightLook) {
        // Each set redraws the item on each display.
        guard look != shown, let button else { return }
        shown = look
        button.image = look.image()
        button.imagePosition = .imageLeading
        button.title = look.shots > 0 ? "\(look.shots)" : ""
        button.toolTip = look.name
        button.setAccessibilityLabel(look.name)
        button.setAccessibilityValue(look.shots > 0 ? "\(look.shots) shot\(look.shots == 1 ? "" : "s") in the snap basket" : nil)
        button.wantsLayer = true
        if !look.pulse {
            button.layer?.removeAnimation(forKey: "pulse")
        } else if button.layer?.animation(forKey: "pulse") == nil {
            let pulse = CABasicAnimation(keyPath: "opacity")
            pulse.fromValue = 1.0
            pulse.toValue = 0.4
            pulse.duration = 1
            pulse.autoreverses = true
            pulse.repeatCount = .infinity
            pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            button.layer?.add(pulse, forKey: "pulse")
        }
    }

    func popUp() {
        guard let button else { return }
        Self.menu(info(), target: self, action: #selector(pick)).popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 4), in: button)
    }

    @objc private func clicked() {
        guard let button else { return }
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true { return popUp() }
        click(button)
    }

    @objc private func pick(_ sender: NSMenuItem) {
        if let command = sender.representedObject as? MenuCommand { run(command) }
    }

    static func menu(_ info: MenuInfo, target: AnyObject?, action: Selector?) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, _ command: MenuCommand?, key: String = "", mask: NSEvent.ModifierFlags = []) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = mask
            item.target = target
            item.representedObject = command
            item.isEnabled = command != nil
            menu.addItem(item)
        }
        add(info.look.label.sentence, nil)
        menu.addItem(.separator())
        for hot in HotAction.allCases {
            let shortcut = info.shortcuts[hot]
            let title = hot == .basket && info.look.shots > 0 ? "\(hot.title) (\(info.look.shots))" : hot.title
            add(title, .hot(hot), key: shortcut?.menuKey ?? "", mask: shortcut?.flags ?? [])
        }
        menu.addItem(.separator())
        if let home = info.home { add("Home: \(home)", nil) } else { add("Pair with home…", .pair) }
        add("Hotkeys…", .hotkeys)
        if case .unavailable(let why) = info.loginItem {
            add("Open at login", nil)
            menu.items.last?.toolTip = why
        } else {
            add("Open at login", .loginItem)
            menu.items.last?.state = info.loginItem == .on ? .on : info.loginItem == .needsApproval ? .mixed : .off
        }
        switch info.update {
        case .idle: add("Check for updates", .update)
        case .checking: add("Checking for updates…", nil)
        case .downloading(let version, let percent): add("Downloading \(version)… \(percent)%", nil)
        case .ready(let version): add("Restart to install \(version)", .install)
        }
        add("About OverSire", .about)
        add("Quit OverSire", .quit, key: "q", mask: .command)
        return menu
    }
}
