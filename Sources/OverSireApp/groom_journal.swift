import Foundation

// The journal of the last Groom lives in the daemon (OVERSIRE-1286). The daemon takes the file that an older app wrote.
enum GroomJournal {
    /// The result of `groom.undo`.
    struct UndoOutcome: Equatable, Sendable, Codable {
        var undone: [String] = []
        var left: [String] = []           // changed after Groom
        var failed: [String: String] = [:]
    }
}
