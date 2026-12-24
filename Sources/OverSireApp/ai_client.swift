import Foundation
import os
import OverSireCore
import OverSireAI

// ─── AI client ───────────────────────────────────────────────────────────────
// The engine of the home daemon runs each AI job (OVERSIRE-1186). The app sends the task and gives the reply to the main queue.

final class AIClient {
    static let keyStore = SecretStore(service: "com.oversire.app.ai")
    static let keyName = "API_KEY"

    typealias Forward = ClientSettings.Call

    let cfg: AIConfig
    private let forward: Forward
    private let now: () -> Date

    init(cfg: AIConfig, forward: @escaping Forward, now: @escaping () -> Date = Date.init) {
        self.cfg = cfg
        self.forward = forward
        self.now = now
    }

    /// Nil when the home did not say that AI is ready.
    static var current: AIClient? { AIHome.shared.current }

    /// How long one task asks again after a time-out.
    static let taskWait: TimeInterval = 240

    /// `done` runs on the main queue. The id gets a new UUID, because some ids are the same on each run.
    func run(_ kind: AITaskKind, _ input: AIInput, id: String = UUID().uuidString, subject: SubjectRef? = nil,
             done: @escaping (Result<String, AIError>) -> Void) {
        let task = AITask(id: "\(id):\(UUID().uuidString)", kind: kind, subject: subject, input: input)
        Task {
            let r: Result<String, AIError>
            do { r = .success(try await self.text(task)) } catch { r = .failure(Self.failure(error)) }
            DispatchQueue.main.async { done(r) }
        }
    }

    // A 504 says that the task still runs. The same id joins it, or gets its result.
    private func text(_ task: AITask) async throws -> String {
        let args = try MirrorCodec.body(task)
        let start = now()
        while true {
            do {
                guard let data = try await Self.call(forward, "ai.task", args).data else { throw AIError.badReply("no data") }
                return try MirrorCodec.value(AIResult.self, from: data).text
            } catch ProviderError.vendor("504", _) where now().timeIntervalSince(start) < Self.taskWait {}
        }
    }

    /// Runs an action of the home. A refusal of the action is an error.
    static func call(_ forward: Forward, _ action: String, _ args: JSONValue = .object([:])) async throws -> AppCallResult {
        let r = try await forward(MemberCallRequest(action: action, args: args))
        guard r.status == .ok else { throw AIError.unavailable(r.summary) }
        return r
    }

    static func failure(_ e: Error) -> AIError {
        switch e {
        case let e as AIError: return e
        case ProviderError.transport(let m): return .network(m)
        case let e as ProviderError: return .unavailable(e.message)
        case let e as StoreNotHome: return .unavailable(e.message)
        default: return .network(e.localizedDescription)
        }
    }

    /// The Test of the engine of `cfg`.
    func test(done: @escaping (Result<TimeInterval, AIError>) -> Void) {
        let engine = cfg.engine.id
        Task {
            let r: Result<TimeInterval, AIError>
            do {
                let data = try await Self.call(self.forward, "ai.test", .object(["engine": .string(engine.rawValue)])).data
                r = .success(Double(data?["ms"]?.int ?? 0) / 1000)
            } catch { r = .failure(Self.failure(error)) }
            DispatchQueue.main.async { done(r) }
        }
    }

    func draft(body: String, ctx: DraftContext, done: @escaping (Result<DraftSuggestion, AIError>) -> Void) {
        run(.draft, ctx.input(body: body, extra: cfg.extraContext)) { r in
            done(r.flatMap { text in
                DraftSuggestion.parse(text, ctx: ctx).map { .success($0) } ?? .failure(.badReply(String(text.prefix(80))))
            })
        }
    }

    func tidy(body: String, done: @escaping (Result<String, AIError>) -> Void) {
        run(.tidy, AIInput(text: body, context: ["extra": cfg.extraContext])) { r in
            done(r.flatMap { text in
                let t = unfenced(text)
                return t.isEmpty ? .failure(.badReply("empty")) : .success(t)
            })
        }
    }
}

/// The `data` of `ai.status`.
struct AIStatus: Codable, Equatable {
    struct Engine: Codable, Equatable {
        var id: EngineID
        var ready: Bool
    }

    var ready: Bool
    var engines: [Engine]
    var keyPrint: String?
}

/// One row of `ai.clis`.
struct AICLI: Codable, Equatable {
    var harness: String
    var version: String?
    var supported: Bool
    var ready: Bool
    var login: String?
    var detail: String?
    /// The CLI can do a short job.
    var jobs: Bool
}

/// The AI engine of the home daemon, as the app sees it.
final class AIHome: @unchecked Sendable {
    static let shared = AIHome()
    static let clisChanged = Notification.Name("AIHome.clisChanged")

    /// Sends a call to the home daemon. Set when the app connects.
    var forward: AIClient.Forward?
    /// The daemon of this Mac, when it is the home.
    var thisHome: @MainActor () -> DaemonClient? = { nil }
    var key: () -> String? = { AIClient.keyStore.get(AIClient.keyName) }
    var now: () -> Date = Date.init
    private(set) var status: AIStatus?
    private(set) var clis: [AICLI]?
    /// Why the last read of the CLIs failed.
    private(set) var clisError: String?
    private(set) var detecting = false
    private var readAt = Date.distantPast

    /// A status older than one minute is read again. The daemon can turn AI off, for example at a plan limit.
    var current: AIClient? {
        if forward != nil, now().timeIntervalSince(readAt) > 60 {
            readAt = now()
            Task { await refresh() }
        }
        return status?.ready == true ? client(AI_CFG) : nil
    }

    func client(_ cfg: AIConfig) -> AIClient? { forward.map { AIClient(cfg: cfg, forward: $0, now: now) } }

    /// UI shots set the values with no call.
    func seed(status s: AIStatus?, clis c: [AICLI]?, detecting d: Bool = false) {
        (status, clis, detecting, readAt) = (s, c, d, .distantFuture)
    }

    /// The link to the daemon came up, or the home changed.
    @MainActor func connected() async {
        await sendKey()
        await refresh()
    }

    /// Reads `ai.status`. A client also reads the engine settings of the home, because its own are not used.
    @MainActor @discardableResult
    func refresh() async -> AIStatus? {
        guard let forward else { return nil }
        readAt = now()
        guard let data = try? await AIClient.call(forward, "ai.status").data,
              let read = try? MirrorCodec.value(AIStatus.self, from: data) else { return nil }
        let before = (status, AI_CFG)
        if MODE == .client,
           let shown = try? await AIClient.call(forward, "settings.show", .object(["section": .string("engine")])).data,
           case .object(let values)? = shown["sections"]?["engine"]?["value"] {
            AI_CFG.adopt(engine: values)
        }
        status = read
        if before != (read, AI_CFG) { ChangeBus.shared.post(.config(.event)) }
        return read
    }

    /// Sends changed engine settings, then the key. Nil: the home has them. Else why not.
    @MainActor func send(_ values: [String: JSONValue]) async -> String? {
        guard let forward else { return "No home daemon." }
        do {
            _ = try await AIClient.call(forward, "settings.set", .object(["section": .string("engine"), "values": .object(values)]))
        } catch { return AIClient.failure(error).message }
        await sendKey()
        await refresh()
        return nil
    }

    /// Gives the key of this app to the daemon of this Mac, when that daemon is the home and has another key.
    @MainActor func sendKey() async {
        guard MODE == .full, let daemon = thisHome(), let key = key(), !key.isEmpty, let status = await refresh(),
              status.keyPrint != String(AIConfig.hash(key).prefix(8)) else { return }
        var body = AIKeySet(key: key)
        // A pair with a passed Test: the daemon then trusts the address.
        if AI_CFG.keyVerified(key), !AI_CFG.baseURL.isEmpty { (body.format, body.baseURL) = (AI_CFG.format, AI_CFG.baseURL) }
        await put(body, daemon)
    }

    /// The user removed the key in Settings.
    @MainActor func removeKey() async {
        if MODE == .full, let daemon = thisHome() { await put(AIKeySet(key: ""), daemon) }
    }

    // A failed call goes again at the next connect.
    @MainActor private func put(_ body: AIKeySet, _ daemon: DaemonClient) async {
        do {
            try await daemon.setAIKey(body)
            await refresh()
        } catch {
            log.warning("The AI key did not reach the daemon: \(AIClient.failure(error).message, privacy: .public)")
        }
    }

    /// `again`: the daemon reads the login of each CLI again.
    @MainActor func loadCLIs(again: Bool = false) async {
        guard let forward, !detecting else { return }
        detecting = true
        post()
        do {
            guard let data = try await AIClient.call(forward, "ai.clis", .object(["refresh": .bool(again)])).data else {
                throw AIError.badReply("no data")
            }
            clis = try MirrorCodec.value([AICLI].self, from: data)
            clisError = nil
        } catch {
            clisError = AIClient.failure(error).message
        }
        detecting = false
        post()
    }

    private func post() { NotificationCenter.default.post(name: Self.clisChanged, object: self) }
}
