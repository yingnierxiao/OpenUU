import XCTest
@testable import OpenUUDesktop

/// 使用虚构数据回归单次授权，测试不接触任何真实密码。
final class HiLinkaUnlockChallengeTests: XCTestCase {
    /// 成功授权只能使用一次，过期、换用户和主动撤销都必须拒绝。
    func testChallengeIsSingleUseAndScopedToUserAndLifetime() {
        var policy = HiLinkaUnlockChallenge()
        let once = policy.issue(user: "test-user", now: 100)
        XCTAssertTrue(policy.consume(value: once, user: "test-user", now: 101))
        XCTAssertFalse(policy.consume(value: once, user: "test-user", now: 102))
        let expired = policy.issue(user: "test-user", now: 200)
        XCTAssertFalse(policy.consume(value: expired, user: "test-user", now: 230))
        let other = policy.issue(user: "test-user", now: 300)
        XCTAssertFalse(policy.consume(value: other, user: "other-user", now: 301))
        XCTAssertFalse(policy.consume(value: other, user: "test-user", now: 302))
        let cancelled = policy.issue(user: "test-user", now: 400)
        policy.clear()
        XCTAssertFalse(policy.consume(value: cancelled, user: "test-user", now: 401))
    }
}
