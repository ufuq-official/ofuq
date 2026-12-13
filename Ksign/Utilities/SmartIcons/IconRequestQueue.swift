import Foundation

/// One cancellable operation per key. A recycled cell only detaches its own waiter.
/// Cancelled operations still occupy a slot until the transport has actually stopped.
actor IconRequestQueue<Value: Sendable> {
    typealias Work = @Sendable () async -> Value?
    private struct Job {
        let id = UUID()
        let work: Work
        var nearby: Bool
        var listeners: [UUID: CheckedContinuation<Value?, Never>]
        var task: Task<Void, Never>?
    }
    private var jobs: [String: Job] = [:]
    private var pending = [String]()
    private var active = 0
    private var speculative = 0
    private let limit: Int
    init(limit: Int = 5) { self.limit = max(1, limit) }

    func load(_ key: String, nearby: Bool = false, work: @escaping Work) async -> Value? {
        let token = UUID()
        return await withTaskCancellationHandler(operation: {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(returning: nil); return }
                if var job = jobs[key] {
                    job.listeners[token] = continuation
                    if !nearby && job.task == nil { job.nearby = false }
                    jobs[key] = job
                } else {
                    jobs[key] = Job(work: work, nearby: nearby, listeners: [token: continuation])
                    pending.append(key)
                }
                pump()
            }
        }, onCancel: { Task { await self.detach(key, token) } })
    }

    private func detach(_ key: String, _ token: UUID) {
        guard var job = jobs[key], let listener = job.listeners.removeValue(forKey: token) else { return }
        listener.resume(returning: nil)
        if job.listeners.isEmpty {
            jobs.removeValue(forKey: key)
            pending.removeAll { $0 == key }
            job.task?.cancel()
        } else { jobs[key] = job }
    }

    private func pump() {
        while active < limit && !pending.isEmpty {
            let visible = pending.firstIndex { jobs[$0]?.nearby == false }
            guard visible != nil || speculative < 2 else { return }
            let key = pending.remove(at: visible ?? 0)
            guard let job = jobs[key] else { continue }
            active += 1
            if job.nearby { speculative += 1 }
            jobs[key]?.task = Task(priority: job.nearby ? .utility : .userInitiated) {
                let value = await job.work()
                if jobs[key]?.id == job.id, let done = jobs.removeValue(forKey: key) {
                    for listener in done.listeners.values { listener.resume(returning: value) }
                }
                active -= 1
                if job.nearby { speculative -= 1 }
                pump()
            }
        }
    }
}
