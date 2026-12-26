import Foundation

// Work that several callers wait for together.

extension Task where Failure == Error {
    /// Like `value`, but a caller that is cancelled stops waiting at once. The work goes on, because others may need it too.
    func wait() async throws -> Success {
        let state = Locked<(caller: CheckedContinuation<Success, Error>?, isOver: Bool)>((nil, false))
        @Sendable func end(_ result: Result<Success, Error>) {
            let caller = state.with { s -> CheckedContinuation<Success, Error>? in
                defer { s = (nil, true) }
                return s.caller
            }
            caller?.resume(with: result)
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { caller in
                let isOver = state.with { s -> Bool in
                    if !s.isOver { s.caller = caller }
                    return s.isOver
                }
                if isOver { return caller.resume(throwing: _Concurrency.CancellationError()) }
                Task<Void, Never> { end(await result) }
            }
        } onCancel: { end(.failure(_Concurrency.CancellationError())) }
    }
}

/// Loads each thing once, however many ask for it. All callers belong to the same download, so what cancels one cancels the work.
actor Shared<Key: Hashable & Sendable, Value: Sendable> {
    private var tasks: [Key: Task<Value, Error>] = [:]

    func value(for key: Key, load: @escaping @Sendable () async throws -> Value) async throws -> Value {
        let task = tasks[key] ?? Task { try await load() }
        tasks[key] = task
        do { return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() } } catch {
            tasks[key] = nil // let the next caller try again
            throw error
        }
    }
}
