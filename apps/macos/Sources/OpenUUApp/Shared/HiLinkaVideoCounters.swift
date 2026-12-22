import Foundation

/// 只累加计数，不把视频回调逐帧调度到主线程。
final class HiLinkaVideoCounters: @unchecked Sendable {
    private let lock = NSLock()
    private var frames: UInt64 = 0
    func receivedFrame() { lock.lock(); frames &+= 1; lock.unlock() }
    func snapshot() -> UInt64 { lock.lock(); defer { lock.unlock() }; return frames }
}
