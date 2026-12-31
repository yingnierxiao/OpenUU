import XCTest
@testable import OpenUUDesktop

/// 回归真实桌面状态发送链路，成功提示与采集错误使用不同语义。
@MainActor
final class HiLinkaCaptureStateTests: XCTestCase {
    /// 首帧失败立即通知，恢复清空错误，结束会话后不能继续发布旧错误。
    func testCaptureErrorPublishesAndClearsAcrossSessions() async {
        let control = HiLinkaHostDesktopControl()
        var states: [[String: Any]] = []
        control.send = { states.append($0) }
        control.begin()
        control.setCaptureError("未找到可共享的主显示器")
        XCTAssertEqual(states.last?["capture_error"] as? String, "未找到可共享的主显示器")
        control.setCaptureError(nil)
        XCTAssertEqual(states.last?["capture_error"] as? String, "")
        control.setCaptureError("旧会话错误")
        control.finish()
        let count = states.count
        control.setCaptureError("迟到错误")
        XCTAssertEqual(states.count, count)
        control.begin()
        XCTAssertEqual(states.last?["capture_error"] as? String, "")
        control.finish()
    }
}
