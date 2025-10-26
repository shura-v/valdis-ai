import _Concurrency

/// A thread-safe container that synchronizes access to a mutable value using `ManagedCriticalState`.
///
/// The container is intentionally minimal and synchronous so tests can share mutable state across
/// asynchronous contexts without tripping Swift 6's sendability checks.
final class LockedValue<Value: Sendable>: @unchecked Sendable {
    private let storage: ManagedCriticalState<Value>

    init(_ value: Value) {
        storage = ManagedCriticalState(value)
    }

    @discardableResult
    func withValue<Result>(_ operation: (inout Value) -> Result) -> Result {
        storage.withCriticalRegion { value in
            operation(&value)
        }
    }

    func set(_ newValue: Value) {
        storage.withCriticalRegion { value in
            value = newValue
        }
    }

    func get() -> Value {
        storage.withCriticalRegion { value in
            value
        }
    }
}
