#if canImport(Darwin)
import os

/// 値をロックで守る入れ物。Darwin では `OSAllocatedUnfairLock` をそのまま使う
typealias Locked<State> = OSAllocatedUnfairLock<State>
#elseif canImport(Glibc)
import Glibc

/// 値をロックで守る入れ物。`OSAllocatedUnfairLock` と同じ形（`init(initialState:)` と `withLock`）で、`pthread_mutex_t` を使う
///
/// `OSAllocatedUnfairLock` は Linux に無い。`Synchronization.Mutex` は iOS 18 と macOS 15 からなので、両方では使えない。
final class Locked<State>: @unchecked Sendable {
    // pthread_mutex_t は動かしてはいけないので、ヒープに置いて番地を固定する
    private let mutex: UnsafeMutablePointer<pthread_mutex_t>
    private var state: State

    init(initialState: State) {
        state = initialState
        mutex = .allocate(capacity: 1)
        mutex.initialize(to: pthread_mutex_t())
        pthread_mutex_init(mutex, nil)
    }

    deinit {
        pthread_mutex_destroy(mutex)
        mutex.deinitialize(count: 1)
        mutex.deallocate()
    }

    func withLock<R>(_ body: (inout State) throws -> R) rethrows -> R {
        pthread_mutex_lock(mutex)
        defer { pthread_mutex_unlock(mutex) }
        return try body(&state)
    }
}
#endif
