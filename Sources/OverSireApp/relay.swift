import Foundation
import Security

// ─── Cloud configuration ─────────────────────────────────────────────────────
// Optional push path: GitHub and Plane webhooks → OverSire cloud (oversire/cloud) → this Mac.

struct RelayConfig: Codable {
    var enabled = false
    var workerURL = ""
    var deviceID = ""            // from /v1/whoami; the cloud owns the device tokens
    var reconcileInterval: TimeInterval?
    var hookRoute: String?       // from /v1/whoami; nil on a single-tenant relay
}

var RELAY = RelayConfig()
let FREE_ROWS_PER_DAY = 100_000

// Free plan: 100k rows written per day. Projects today's count to a full UTC day.
struct WriteQuota {
    let rowsToday: Int
    let now: Date

    var projected: Int {
        let secs = now.timeIntervalSince1970.truncatingRemainder(dividingBy: 86400)
        let frac = max(secs / 86400, 1.0 / 24)   // no wild projections in the first hour
        return Int(Double(rowsToday) / frac)
    }
    var fraction: Double { Double(projected) / Double(FREE_ROWS_PER_DAY) }
    var warn: Bool { fraction >= 0.7 }
}

// ─── Keychain ────────────────────────────────────────────────────────────────

final class SecretStore {
    static let deviceToken = "DEVICE_TOKEN"
    let service: String

    init(service: String = "com.oversire.app.cloud") { self.service = service }

    private func query(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: key]
    }

    func get(_ key: String) -> String? {
        var q = query(key)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    func set(_ key: String, _ value: String) {
        let data = Data(value.utf8)
        let status = SecItemUpdate(query(key) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var q = query(key)
            q[kSecValueData as String] = data
            q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(q as CFDictionary, nil)
        }
    }

    func delete(_ key: String) {
        SecItemDelete(query(key) as CFDictionary)
    }

    func keys() -> [String] {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecReturnAttributes as String: true,
                                kSecMatchLimit as String: kSecMatchLimitAll]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let items = out as? [[String: Any]] else { return [] }
        return items.compactMap { $0[kSecAttrAccount as String] as? String }
    }
}

func relativeAgo(_ d: Date) -> String {
    let s = Int(max(0, -d.timeIntervalSinceNow))
    if s < 60 { return "\(s)s ago" }
    if s < 3600 { return "\(s / 60)m ago" }
    if s < 86400 { return "\(s / 3600)h ago" }
    return "\(s / 86400)d ago"
}
