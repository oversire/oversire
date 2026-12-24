import Foundation
import OverSireCore

/// Joins the sources into one stream and drops repeats by id.
public actor EventMerger: EventSource {
    private let cloud: CloudSource?
    private let sources: [any EventSource]
    private var seen: RecentIDs
    private var tasks: [Task<Void, Never>] = []
    private var continuation: AsyncStream<ProviderEvent>.Continuation?
    private var generation = 0
    private let onCloudHealth: @Sendable (SourceHealth) -> Void

    /// onCloudHealth gets each health change of the cloud source.
    public init(cloud: CloudSource? = nil, others: [any EventSource] = [], capacity: Int = 2000,
                onCloudHealth: @escaping @Sendable (SourceHealth) -> Void = { _ in }) {
        self.cloud = cloud
        self.onCloudHealth = onCloudHealth
        sources = [cloud as (any EventSource)?].compactMap { $0 } + others
        seen = RecentIDs(capacity: capacity)
    }

    public nonisolated func events() -> AsyncStream<ProviderEvent> {
        let (stream, cont) = AsyncStream.makeStream(of: ProviderEvent.self)
        Task { await self.start(cont) }
        return stream
    }

    public func health() async -> SourceHealth { await cloud?.health() ?? .off }

    public func stop() {
        tasks.forEach { $0.cancel() }
        tasks = []
        continuation?.finish()
        continuation = nil
    }

    private func start(_ cont: AsyncStream<ProviderEvent>.Continuation) async {
        stop()
        generation += 1
        let gen = generation
        continuation = cont
        cont.onTermination = { _ in Task { await self.stop(generation: gen) } }
        tasks = sources.map { s in
            // A cancel ends the stream, and the source stops.
            Task { for await e in s.events() { self.forward(e) } }
        }
        if let cloud {
            let health = await cloud.healthUpdates()
            tasks.append(Task { [onCloudHealth] in
                for await h in health { onCloudHealth(h) }
            })
        }
    }

    private func stop(generation gen: Int) {
        if gen == generation { stop() }
    }

    private func forward(_ e: ProviderEvent) {
        guard seen.insert(e.id) else { return }
        continuation?.yield(e)
    }
}
