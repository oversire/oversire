import Foundation

/// One person, with the data of all sources: trackers, code hosts and machines.
public struct PersonDetail: Codable, Sendable, Hashable {
    public var id: String
    public var name: String
    public var login: String?
    public var email: String?
    /// The accounts that know the person, for example "plane:ocral" or "github:acme".
    public var sources: [String]
    /// The machines of the person, by name.
    public var machines: [String]

    public init(id: String, name: String, login: String? = nil, email: String? = nil, sources: [String] = [], machines: [String] = []) {
        self.id = id
        self.name = name
        self.login = login
        self.email = email
        self.sources = sources
        self.machines = machines
    }

    public init(_ ref: PersonRef, email: String? = nil, sources: [String] = [], machines: [String] = []) {
        self.init(id: ref.id, name: ref.name, login: ref.login, email: email, sources: sources, machines: machines)
    }

    public var ref: PersonRef { PersonRef(id: id, name: name, login: login) }

    private enum CodingKeys: String, CodingKey { case id, name, login, email, sources, machines }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(String.self, forKey: .id), name: try c.decode(String.self, forKey: .name),
                  login: try c.decodeIfPresent(String.self, forKey: .login), email: try c.decodeIfPresent(String.self, forKey: .email),
                  sources: try c.decodeIfPresent([String].self, forKey: .sources) ?? [],
                  machines: try c.decodeIfPresent([String].self, forKey: .machines) ?? [])
    }

    // Empty lists stay out of the JSON.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(login, forKey: .login)
        try c.encodeIfPresent(email, forKey: .email)
        if !sources.isEmpty { try c.encode(sources, forKey: .sources) }
        if !machines.isEmpty { try c.encode(machines, forKey: .machines) }
    }
}
