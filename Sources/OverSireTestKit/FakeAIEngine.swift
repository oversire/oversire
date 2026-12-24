import Foundation
import OverSireCore
import OverSireAI

/// The AI engine of a daemon with set replies by task kind, as a forward of `ai.task`. Each task is kept.
public final class FakeAIEngine: @unchecked Sendable {
    private let lock = NSLock()
    private var replies: [AITaskKind: Result<String, AIError>] = [:]
    private var ran: [AITask] = []

    public init() {}

    public var tasks: [AITask] { lock.withLock { ran } }

    public func on(_ kind: AITaskKind, _ reply: Result<String, AIError>) { lock.withLock { replies[kind] = reply } }

    public var forward: @Sendable (MemberCallRequest) async throws -> AppCallResult {
        { [self] req in
            let task = try MirrorCodec.value(AITask.self, from: req.args)
            let reply = lock.withLock {
                ran.append(task)
                return replies[task.kind] ?? .success("ok")
            }
            switch reply {
            case .success(let text):
                let result = AIResult(task: task.id, engine: .apiKey, text: text, at: Date(timeIntervalSince1970: 0))
                return AppCallResult(id: "a-1", status: .ok, summary: text, data: try MirrorCodec.body(result))
            case .failure(let e):
                return AppCallResult(id: "a-1", status: .failed, summary: e.message)
            }
        }
    }
}
