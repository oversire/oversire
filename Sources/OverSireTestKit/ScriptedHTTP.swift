import Foundation
import OverSireCore

/// An HTTP transport with a queue of replies, for calls whose request bodies change each time.
/// Each request takes the next reply.
public final class ScriptedHTTP: HTTPTransport, @unchecked Sendable {
    public struct Reply: Sendable {
        public var status: Int
        public var body: Data

        public init(status: Int = 200, body: Data) {
            self.status = status
            self.body = body
        }
    }

    private let lock = NSLock()
    private var replies: [Reply]
    private var sent: [URLRequest] = []

    public init(_ replies: [Reply] = []) {
        self.replies = replies
    }

    public var requests: [URLRequest] { lock.withLock { sent } }

    public func add(_ r: Reply) { lock.withLock { replies.append(r) } }

    /// The JSON body of request `i`.
    public func body(_ i: Int) -> [String: Any] {
        (requests[i].httpBody).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let r: Reply? = lock.withLock {
            sent.append(request)
            return replies.isEmpty ? nil : replies.removeFirst()
        }
        guard let r, let url = request.url else { throw ProviderError.transport("no scripted reply") }
        return (r.body, HTTPURLResponse(url: url, statusCode: r.status, httpVersion: "HTTP/1.1", headerFields: nil)!)
    }
}
