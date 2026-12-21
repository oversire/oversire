import Foundation

/// The start keys of LaunchRequest.key. The daemon gives the live session of a key back, so two apps start one session (OVERSIRE-320).
public enum StartKey {
    public static let workPrefix = "work:"
    public static let enhancePrefix = "enhance:"
    public static let refinePrefix = "refine:"
    public static let groomPrefix = "groom:"
    public static let planPrefix = "plan:"
    /// Between the item keys of a plan key of many items.
    public static let manySeparator = "+"

    /// work:<ITEM-KEY>, for a queue start and the item Start.
    public static func work(_ item: String) -> String { workPrefix + item.uppercased() }
    /// enhance:<ITEM-KEY>. An intake item with no number uses its id.
    public static func enhance(_ item: String) -> String { enhancePrefix + item }
    /// refine:<ITEM-KEY>, for Refine on an intake item.
    public static func refine(_ item: String) -> String { refinePrefix + item.uppercased() }
    /// plan:<ITEM-KEY>, for the Plan session of an item. Plan comments go to it, code comments to the work session.
    public static func plan(_ item: String) -> String { planPrefix + item.uppercased() }
    /// plan:<ITEM-KEY>+<ITEM-KEY>, for one Plan session of many items. The plan comments of each item go to it. `items` is not empty.
    public static func plan(_ items: [String]) -> String { planPrefix + items.map { $0.uppercased() }.joined(separator: manySeparator) }
    /// groom:<PROJECT>, one Groom session for each project.
    public static func groom(_ project: String) -> String { groomPrefix + project.uppercased() }

    /// The item key of a work key, else nil.
    public static func workItem(_ key: String?) -> String? {
        guard let key, key.hasPrefix(workPrefix) else { return nil }
        return String(key.dropFirst(workPrefix.count))
    }

    /// The item key of a refine key, else nil.
    public static func refineItem(_ key: String?) -> String? {
        guard let key, key.hasPrefix(refinePrefix) else { return nil }
        return String(key.dropFirst(refinePrefix.count))
    }

    /// The first item key of a plan key, else nil. A key of many items gives its first key; `planItems` gives all.
    public static func planItem(_ key: String?) -> String? {
        planItems(key).first
    }

    /// The item keys of a plan key, in the order of the key, with no empty part. Any other key gives [].
    public static func planItems(_ key: String?) -> [String] {
        guard let key, key.hasPrefix(planPrefix) else { return [] }
        return key.dropFirst(planPrefix.count).split(separator: Character(manySeparator), omittingEmptySubsequences: true).map(String.init)
    }
}
