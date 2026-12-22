import Foundation

/// 内嵌模式由主线程初始化，原生桥可在其他线程读取，使用锁同步目录配置。
final class HiLinkaEmbeddedDirectory: @unchecked Sendable {
    private let lock = NSLock()
    private var directory: URL?
    func get() -> URL? { lock.lock(); defer { lock.unlock() }; return directory }
    func set(_ value: URL) { lock.lock(); directory = value; lock.unlock() }
}
