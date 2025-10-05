//
//  Debouncer.swift
//  Valdis
//
//  Created by Alexander Vlasov on 13. 8. 2025..
//



actor Debouncer {
    private var task: Task<Void, Never>? = nil
    func schedule(
        after seconds: Double,
        operation: @escaping @Sendable () async -> Void
    ) {
        task?.cancel()
        task = Task { [seconds] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await operation()
        }
    }
    func cancel() { task?.cancel() }
}
