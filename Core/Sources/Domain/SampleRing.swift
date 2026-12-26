import Synchronization

/// One audio tap writes, one serial disk worker reads. Neither resets indices.
/// Release publishes initialized samples; acquire prevents reusing unread storage.
public final class SampleRing: @unchecked Sendable {
    private let storage: UnsafeMutablePointer<Float>
    private let capacity: Int
    private let head = Atomic<Int>(0), tail = Atomic<Int>(0), lost = Atomic<Int>(0)
    public init(capacity: Int) {
        precondition(capacity > 0)
        self.capacity = capacity
        storage = .allocate(capacity: capacity)
        storage.initialize(repeating: 0, count: capacity)
    }
    deinit {
        storage.deinitialize(count: capacity)
        storage.deallocate()
    }
    /// Accepted frames at the time of a mark, including samples waiting for I/O.
    public var accepted: Int { head.load(ordering: .acquiring) }
    public var dropped: Int { lost.load(ordering: .relaxed) }
    public func write(_ src: UnsafePointer<Float>, count: Int) {
        let h = head.load(ordering: .relaxed)
        guard count <= capacity - (h - tail.load(ordering: .acquiring)) else {
            lost.wrappingAdd(count, ordering: .relaxed)
            return
        }
        let start = h % capacity
        let n = min(count, capacity - start)
        storage.advanced(by: start).update(from: src, count: n)
        if count > n { storage.update(from: src.advanced(by: n), count: count - n) }
        head.store(h + count, ordering: .releasing)
    }
    public func read(_ dst: UnsafeMutablePointer<Float>, maxCount: Int) -> Int {
        let t = tail.load(ordering: .relaxed)
        let count = min(maxCount, head.load(ordering: .acquiring) - t)
        let start = t % capacity
        let n = min(count, capacity - start)
        dst.update(from: storage.advanced(by: start), count: n)
        if count > n { dst.advanced(by: n).update(from: storage, count: count - n) }
        tail.store(t + count, ordering: .releasing)
        return count
    }
}
