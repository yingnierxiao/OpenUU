import Foundation

/// 单次锁屏挑战只在当前连接内有效；取消、换用户和超时均不允许复用。
struct HiLinkaUnlockChallenge {
    private(set) var value = ""
    private var user = ""
    private var expiry: TimeInterval = 0

    /// 显式状态请求才创建挑战，普通心跳不会延长已有挑战。
    mutating func issue(user: String, now: TimeInterval) -> String {
        value = UUID().uuidString; self.user = user; expiry = now + 30
        return value
    }
    /// 无论校验是否成功都消费当前挑战，防止重复填入和密码猜测重试。
    mutating func consume(value: String, user: String, now: TimeInterval) -> Bool {
        let valid = !value.isEmpty && self.value == value && self.user == user && now < expiry
        clear(); return valid
    }
    /// 锁屏状态变化和会话结束立即撤销挑战。
    mutating func clear() { value = ""; user = ""; expiry = 0 }
}
