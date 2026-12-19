import Foundation

/// A copy of the app in a slot of Verify does not start (OVERSIRE-1020). A run of Verify can build the app in a slot.
/// `open` starts the app through LaunchServices, with no env of the run, so the guard reads the path of the bundle.
enum SlotGuard {
    /// The folders of a Verify target above a slot: `<data>/verify/target/slots/<owner>/<name>/<n>`.
    static let slotPath = "verify/target/slots/"

    /// True when the bundle is in a slot of a Verify target.
    static func inVerifySlot(_ bundle: URL) -> Bool {
        let path = bundle.standardizedFileURL.path
        return path.hasPrefix(slotPath) || path.contains("/" + slotPath)
    }
}
