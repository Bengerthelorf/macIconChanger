import Foundation

/// Share a request while it has consumers. Leaving one window must not cancel
/// another window's download, or keep a search alive after its last user left.
actor SharedTaskPool<Key: Hashable & Sendable, Value: Sendable> {
    private struct Flight {
        let id: UUID
        let task: Task<Void, Never>
        var waiters: [UUID: CheckedContinuation<Value, Error>]
    }
    private var flights: [Key: Flight] = [:]

    func value(
        for key: Key,
        onJoin: @Sendable () -> Void = {},
        operation: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        let waiter = UUID()
        let value: Value = try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                if flights[key] != nil {
                    flights[key]?.waiters[waiter] = continuation
                    onJoin()
                    return
                }
                let task = Task {
                    let result: Result<Value, Error>
                    do {
                        try Task.checkCancellation()
                        result = .success(try await operation())
                    } catch {
                        result = .failure(error)
                    }
                    // A cancelled operation can finish after a replacement has begun.
                    guard flights[key]?.id == waiter, let flight = flights.removeValue(forKey: key) else { return }
                    for subscriber in flight.waiters.values { subscriber.resume(with: result) }
                }
                flights[key] = Flight(id: waiter, task: task, waiters: [waiter: continuation])
            }
        } onCancel: {
            Task { await self.cancel(waiter, for: key) }
        }
        try Task.checkCancellation()
        return value
    }

    private func cancel(_ waiter: UUID, for key: Key) {
        guard let subscriber = flights[key]?.waiters.removeValue(forKey: waiter) else { return }
        if flights[key]?.waiters.isEmpty == true {
            flights.removeValue(forKey: key)?.task.cancel()
        }
        subscriber.resume(throwing: CancellationError())
    }
}
