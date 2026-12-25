import AppKit
@preconcurrency import UserNotifications

// The notices: the daemon gives each one with its buttons. The shim knows no action of them.

/// The calls of the notification center that `Notices` uses. Tests give a fake.
@MainActor
protocol NoticePosting: AnyObject {
    func deliver(_ request: UNNotificationRequest)
    func removeDelivered(_ ids: [String])
    func delivered() async -> [UNNotificationRequest]
    /// Returns when the categories are in. A notice that comes before shows no buttons.
    func setCategories(_ categories: Set<UNNotificationCategory>) async
}

/// The buttons of the notices that the shim posts itself.
enum ShimAction: String {
    case install = "shim.install", later = "shim.later", reveal = "shim.reveal", delete = "shim.delete"

    var label: String {
        switch self {
        case .install: "Install now"
        case .later: "Later"
        case .reveal: "Show in Finder"
        case .delete: "Delete"
        }
    }
}

@MainActor
final class Notices: NSObject, UNUserNotificationCenterDelegate {
    /// What a notice keeps for its click.
    private struct Kept: Sendable {
        var route = ""
        var buttons: [NoticeButton] = []
        /// The shim posted it, so its buttons are `ShimAction`.
        var own = false
        var file = ""

        var info: [String: Any] {
            ["route": route, "buttons": (try? JSONEncoder().encode(buttons)) ?? Data(), "own": own, "file": file]
        }

        init(route: String = "", buttons: [NoticeButton] = [], own: Bool = false, file: String = "") {
            (self.route, self.buttons, self.own, self.file) = (route, buttons, own, file)
        }

        init(_ info: [AnyHashable: Any]) {
            route = info["route"] as? String ?? ""
            buttons = (info["buttons"] as? Data).flatMap { try? JSONDecoder().decode([NoticeButton].self, from: $0) } ?? []
            own = info["own"] as? Bool ?? false
            file = info["file"] as? String ?? ""
        }
    }

    private let center: any NoticePosting
    /// The state of the link after a connect ends.
    private let settled: () async -> HomeState
    private let press: (NoticeCall, String?, String?) async throws -> Void
    private let open: (String) -> Void
    private let act: (ShimAction, String) -> Void
    /// The time of the last click. A click also sends a second start of the app.
    private(set) var clicked = Date.distantPast
    private var categories: [String: UNNotificationCategory] = [:]
    /// The last change of the center. Each change waits for the one before it, so the order stays.
    private var tail: Task<Void, Never>?

    init(center: any NoticePosting, settled: @escaping () async -> HomeState,
         press: @escaping (NoticeCall, String?, String?) async throws -> Void,
         open: @escaping (String) -> Void, act: @escaping (ShimAction, String) -> Void) {
        self.center = center
        self.settled = settled
        self.press = press
        self.open = open
        self.act = act
        super.init()
        // The categories of the notices that stay from the last run.
        then { [weak self] in
            for request in await center.delivered() {
                self?.category(Kept(request.content.userInfo).buttons)
            }
            await center.setCategories(Set(self?.categories.values.map { $0 } ?? []))
        }
    }

    private func then(_ change: @escaping @MainActor () async -> Void) {
        let before = tail
        tail = Task {
            await before?.value
            await change()
        }
    }

    /// Returns when each change before is in the center.
    func done() async { await tail?.value }

    func post(_ n: ShimNotice) {
        var buttons = n.buttons
        // macOS shows at most four actions. A click on the notice does what the button with its route does.
        if buttons.count > 4, let same = buttons.firstIndex(where: { $0.route == n.route }) { buttons.remove(at: same) }
        buttons = Array(buttons.prefix(4))
        let content = UNMutableNotificationContent()
        content.title = n.title
        content.subtitle = n.subtitle
        content.body = n.body
        content.threadIdentifier = n.thread
        content.sound = n.sound ? .default : nil
        switch n.level {
        case "passive": (content.interruptionLevel, content.relevanceScore) = (.passive, 0.1)
        // Without the time-sensitive entitlement, macOS shows it as active.
        case "timeSensitive": (content.interruptionLevel, content.relevanceScore) = (.timeSensitive, 1)
        default: (content.interruptionLevel, content.relevanceScore) = (.active, 0.5)
        }
        deliver(n.id, content, Kept(route: n.route, buttons: buttons))
    }

    /// A notice of the shim: update ready, capture not sent, a press with a problem, no connection.
    func own(_ id: String, _ title: String, _ body: String, _ actions: [ShimAction] = [], file: String = "") {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        deliver(id, content, Kept(buttons: actions.map { NoticeButton(id: $0.rawValue, label: $0.label) }, own: true, file: file))
    }

    private func deliver(_ id: String, _ content: UNMutableNotificationContent, _ kept: Kept) {
        content.userInfo = kept.info
        let added = category(kept.buttons)
        content.categoryIdentifier = added.id
        let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        then { [weak self] in
            guard let self else { return }
            if added.new { await center.setCategories(Set(categories.values)) }
            center.deliver(request)
        }
    }

    /// One category for each different set of buttons.
    @discardableResult
    private func category(_ buttons: [NoticeButton]) -> (id: String, new: Bool) {
        guard !buttons.isEmpty else { return ("", false) }
        let id = buttons.map { "\($0.id)|\($0.label)|\($0.input != nil)|\($0.destructive == true)" }.joined(separator: ";")
        guard categories[id] == nil else { return (id, false) }
        let actions: [UNNotificationAction] = buttons.map { button in
            var options: UNNotificationActionOptions = button.call == nil ? [.foreground] : []
            if button.destructive == true { options.insert(.destructive) }
            guard let input = button.input else { return UNNotificationAction(identifier: button.id, title: button.label, options: options) }
            return UNTextInputNotificationAction(identifier: button.id, title: button.label, options: options,
                                                 textInputButtonTitle: "Send", textInputPlaceholder: input.placeholder)
        }
        categories[id] = UNNotificationCategory(identifier: id, actions: actions, intentIdentifiers: [], options: [])
        return (id, true)
    }

    func remove(_ ids: [String]) {
        then { [center] in center.removeDelivered(ids) }
    }

    /// Removes each delivered notice of the daemon that is not open any more.
    func keepOnly(_ open: [ShimNotice]) {
        then { [center] in
            let ids = Set(open.map(\.id))
            let gone = await center.delivered().filter { !Kept($0.content.userInfo).own && !ids.contains($0.identifier) }
            if !gone.isEmpty { center.removeDelivered(gone.map(\.identifier)) }
        }
    }

    nonisolated func handle(action: String, info: [AnyHashable: Any], text: String?) async {
        await handle(action, Kept(info), text)
    }

    private func handle(_ action: String, _ kept: Kept, _ text: String?) async {
        if action == UNNotificationDismissActionIdentifier { return }
        clicked = Date()
        let button = kept.buttons.first { $0.id == action }
        if kept.own {
            if let action = ShimAction(rawValue: action) { act(action, kept.file) }
            return
        }
        let state = await settled()
        guard state.home != nil else {
            return own("shim.offline", LightLook.of(state, nil, reduceMotion: true).label.sentence, "")
        }
        guard let button, let call = button.call else {
            let route = button?.route ?? kept.route
            if action == UNNotificationDefaultActionIdentifier || button != nil { open(route) }
            return
        }
        do {
            try await press(call, button.input?.field, text)
        } catch {
            let closed = (error as? HomeError)?.status == 409
            own("shim.press", button.input == nil ? "Answer not sent" : "Reply not sent",
                closed ? "This notice is closed." : error.localizedDescription)
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification)
        async -> UNNotificationPresentationOptions {
        notification.request.content.interruptionLevel == .passive ? [.list] : [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        await handle(action: response.actionIdentifier, info: response.notification.request.content.userInfo,
                     text: (response as? UNTextInputNotificationResponse)?.userText)
    }
}

/// The notification center of macOS.
@MainActor
final class SystemNotices: NoticePosting {
    let center = UNUserNotificationCenter.current()

    func deliver(_ request: UNNotificationRequest) { center.add(request, withCompletionHandler: nil) }
    func removeDelivered(_ ids: [String]) { center.removeDeliveredNotifications(withIdentifiers: ids) }

    func delivered() async -> [UNNotificationRequest] {
        await withCheckedContinuation { done in
            center.getDeliveredNotifications { shown in
                // The requests come once and go to the caller, so no other task has them.
                nonisolated(unsafe) let requests = shown.map(\.request)
                done.resume(returning: requests)
            }
        }
    }

    func setCategories(_ categories: Set<UNNotificationCategory>) async {
        center.setNotificationCategories(categories)
        await withCheckedContinuation { done in
            center.getNotificationCategories { _ in done.resume() }
        }
    }

    /// True when the user permits notices.
    func allowed() async -> Bool {
        await withCheckedContinuation { done in
            center.getNotificationSettings { done.resume(returning: $0.authorizationStatus == .authorized) }
        }
    }
}

extension String {
    /// With a capital first letter.
    var sentence: String { prefix(1).uppercased() + dropFirst() }
}
