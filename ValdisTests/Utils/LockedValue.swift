import _Concurrency
import os.lock

/// A tiny, Swift 6–friendly, thread-safe container for tests.
/// Uses `os_unfair_lock` under the hood; avoids extra package deps.
///
/// Notes:
/// - Critical sections must be short and never `await`.
/// - `Value` should be `Sendable` if shared across tasks.
final class LockedValue<Value: Sendable>: @unchecked Sendable {
    private var value: Value
    private var lock = os_unfair_lock()

    init(_ value: Value) {
        self.value = value
    }

    /// Execute `operation` while holding the lock, allowing in-place mutation.
    @discardableResult
    func withValue<Result>(_ operation: (inout Value) -> Result) -> Result {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        return operation(&value)
    }

    /// Overwrite the stored value.
    func set(_ newValue: Value) {
        os_unfair_lock_lock(&lock)
        value = newValue
        os_unfair_lock_unlock(&lock)
    }

    /// Snapshot the current value.
    func get() -> Value {
        os_unfair_lock_lock(&lock)
        let snapshot = value
        os_unfair_lock_unlock(&lock)
        return snapshot
    }
}
