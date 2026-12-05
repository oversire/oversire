import Foundation
import OverSireCore

/// Sends each request to the transport of its URL host. A host with no route fails at once, as a timeout.
public final class HostRouter: HTTPTransport, @unchecked Sendable {
    private let routes: [String: any HTTPTransport]
    private let seen = NSLock()
    private var _hosts: [String] = []

    public init(_ routes: [String: any HTTPTransport]) {
        self.routes = routes
    }

    /// The host of each request, in the order of the calls.
    public var hosts: [String] { seen.withLock { _hosts } }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let host = request.url?.host ?? ""
        seen.withLock { _hosts.append(host) }
        guard let route = routes[host] else { throw ProviderError.transport("timed out") }
        return try await route.send(request)
    }
}
