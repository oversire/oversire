import Foundation

// The parts of the wire contract that the shim reads and writes. See contract/schema in oversire/cli.

struct DaemonInfo: Decodable, Sendable {
    struct Listen: Decodable, Sendable { var web: String? }
    var machine: String
    var group: String?
    var home: String?
    var listen: Listen?
}

struct GroupMember: Codable, Equatable, Sendable {
    var machine: String
    var host: String
    var addrs: [String]
    var port: Int

    /// The URLs to dial, in order: the IPv4 addresses, the name, then the IPv6 addresses. A tailnet address wins
    /// over the name, which can resolve to a LAN address. The name is never `.local`.
    var dialURLs: [URL] {
        let literal = host.contains(":") || (host.split(separator: ".").count == 4 && host.allSatisfy { $0.isNumber || $0 == "." })
        let name = literal || host.hasSuffix(".ts.net") ? host : String((host.isEmpty ? machine : host).prefix { $0 != "." })
        var seen = Set<String>()
        return (addrs.filter { !$0.contains(":") } + [name] + addrs.filter { $0.contains(":") })
            .filter { !$0.isEmpty && seen.insert($0).inserted }
            .compactMap { URL(string: "http://\($0.contains(":") ? "[\($0)]" : $0):\(port)") }
    }
}

struct DeviceGroup: Codable, Equatable, Sendable {
    var id: String
    var home: String
    var version: Int
    var members: [GroupMember]

    func member(_ machine: String) -> GroupMember? { members.first { $0.machine == machine } }
}

struct DeviceCredential: Decodable, Sendable { var token: String }

struct JoinRequest: Encodable, Sendable {
    var code, machine, host, kind, nonce: String
}

struct JoinResult: Decodable, Sendable {
    var group: DeviceGroup
    var credential: DeviceCredential
}

struct WebHTTPS: Decodable, Sendable {
    var on: Bool
    var url: String?
}

struct StatusLight: Codable, Equatable, Sendable {
    var state, badge: String
    var pulse, dot, problem, verifyWait: Bool
    var limit: String
    var shots: Int
    var label: String
}

/// The call of a button. `body` is a NoticePress.
struct NoticeCall: Codable, Equatable, Sendable {
    var method: String
    var path: String
    var body: [String: String]?
}

struct NoticeInput: Codable, Equatable, Sendable {
    var field: String
    var placeholder: String
}

struct NoticeButton: Codable, Equatable, Sendable, Identifiable {
    var id: String
    var label: String
    var route: String?
    var call: NoticeCall?
    var input: NoticeInput?
    var destructive: Bool?
}

struct ShimNotice: Codable, Equatable, Sendable {
    var id, title, subtitle, body, thread, level: String
    var sound: Bool
    var route: String
    var buttons: [NoticeButton]
}

struct NoticesPage: Decodable, Sendable { var notices: [ShimNotice] }

struct Popover: Decodable, Equatable, Sendable {
    var tabs: [Tab]

    struct Tab: Decodable, Equatable, Sendable, Identifiable {
        var id, title: String
        var sections: [Section]
    }

    struct Section: Decodable, Equatable, Sendable {
        var title: String
        var count: Int
        var empty: String
        var rows: [Row]
        var more: Link?
    }

    struct Link: Decodable, Equatable, Sendable { var label, route: String }

    struct Row: Decodable, Equatable, Sendable, Identifiable {
        var id, tone, title, route: String
        var detail, note, chip: String?
        var since: Date?
        var expected: Int?
        var bars: [Bar]?
        var buttons: [NoticeButton]?
    }

    struct Bar: Decodable, Equatable, Sendable {
        var label, level, text: String
        var percent: Double
        var mark: Double?
    }
}

struct OpenRoute: Decodable, Equatable, Sendable {
    var path: String
    var focus: String?
}

/// One frame of GET /v1/connect. The type tells which field is set.
struct Frame: Decodable, Sendable {
    var type: String
    var light: StatusLight?
    var notice: ShimNotice?
    var ids: [String]?
    var open: OpenRoute?
}

struct ClientState: Encodable, Sendable {
    let type = "client"
    var notices: Bool
    var links = true
    var idle: Int
}

/// The body of an answer that is not 2xx.
struct Problem: Decodable, Sendable {
    var error: String?
    var homeUrl: String?
}

extension JSONDecoder {
    /// Go writes a time with up to nine digits after the point. The ISO 8601 reader does not take them.
    static var wire: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            let plain = text.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)
            guard let date = ISO8601DateFormatter().date(from: plain) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "not a time: \(text)"))
            }
            return date
        }
        return d
    }
}
