import Foundation

/// One accepted content epoch per live network destination.
/// Scripture owns a single stream; verse updates reuse the fence. Invalidation
/// (stop/fail) retires the lease so a later Start opens a new epoch.
nonisolated final class NetworkContentRoute: @unchecked Sendable {
    private let lock = NSLock()
    private var epoch: UInt64 = 0
    private var invalid = false

    struct Lease: Equatable, Sendable {
        let epoch: UInt64
        let changed: Bool
    }

    func select() -> Lease {
        lock.lock(); defer { lock.unlock() }
        guard !invalid else { return Lease(epoch: epoch, changed: false) }
        if epoch == 0 {
            epoch = 1
            return Lease(epoch: 1, changed: true)
        }
        return Lease(epoch: epoch, changed: false)
    }

    func isCurrent(_ candidate: UInt64) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return !invalid && candidate == epoch
    }

    func invalidate() {
        lock.lock(); defer { lock.unlock() }
        invalid = true
        epoch &+= 1
    }
}
