import Foundation

// The result of `groom.apply`. The daemon writes the lines of a review (OVERSIRE-1286).
struct GroomOutcome: Codable, Equatable, Sendable {
    var written: [String] = []            // proposal ids
    var failed: [String: String] = [:]    // proposal id → error
    var vague: [String] = []              // keys for Enhance
}
