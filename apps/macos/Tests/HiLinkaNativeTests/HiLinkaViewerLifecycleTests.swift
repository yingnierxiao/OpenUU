import AppKit
import XCTest
@testable import OpenUUDesktop

/// 用记录器与假执行器验证边界，不向本机注入输入，不执行电源操作。
@MainActor
final class HiLinkaViewerLifecycleTests: XCTestCase {
    func testViewOnlyReleasesPressedInputAndBlocksNewCommands() throws {
        _ = NSApplication.shared
        let sink = RecordingInputSink()
        let surface = HiLinkaNativeSurface(bridge: sink, renderer: VideoDisplayRenderer(), windowID: 42)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { surface.retire(); window.close() }
        try surface.attach(to: XCTUnwrap(window.contentView), rect: ["x":0.0,"y":0.0,"width":1.0,"height":1.0])
        surface.syncSize(width: 1600, height: 1000); surface.layoutSubtreeIfNeeded()
        let point = surface.input.convert(NSPoint(x: 400, y: 250), to: nil)
        let click = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        surface.input.mouseDown(with: click)
        XCTAssertEqual(sink.mouse.last?.3, 1)
        surface.configure(["view_only":true,"cursor":true])
        XCTAssertEqual(sink.mouse.last?.3, 2, "切换仅观看必须先抬起已按下的鼠标")
        let count = sink.mouse.count
        surface.input.mouseDown(with: click)
        XCTAssertThrowsError(try surface.pointerAction("left_click"))
        XCTAssertEqual(sink.mouse.count, count)
        surface.configure(["view_only":false,"cursor":true])
        surface.input.mouseDown(with: click)
        XCTAssertEqual(sink.mouse.count, count + 1)
    }

    func testFileRevokeIsAcknowledgedEvenWhenDesktopLockStateIsUnknown() {
        let control = HiLinkaHostDesktopControl()
        var states: [[String: Any]] = []
        var requests: [Bool] = []
        control.send = { states.append($0) }
        control.setFiles = { requests.append($0) }
        control.begin()
        control.receive("{\"action\":\"file_access\",\"enabled\":false,\"request_id\":\"revoke-test\"}")
        XCTAssertEqual(requests.last, false)
        XCTAssertEqual(states.last?["request_id"] as? String, "revoke-test")
        XCTAssertEqual(states.last?["ok"] as? Bool, true)
        XCTAssertEqual(states.last?["files_enabled"] as? Bool, false)
        control.finish()
    }

    func testPowerFailureUsesFakeExecutorAndReturnsFailure() async {
        let control = HiLinkaHostDesktopControl()
        var states: [[String: Any]] = []
        var operations: [String] = []
        control.send = { states.append($0) }
        control.executeSystemOperation = { operation in
            operations.append(operation)
            throw NSError(domain: "FakeSystemRejection", code: 1)
        }
        control.begin()
        control.receive("{\"action\":\"restart\",\"request_id\":\"fake-power\"}")
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(operations, ["restart"])
        XCTAssertEqual(states.last?["request_id"] as? String, "fake-power")
        XCTAssertEqual(states.last?["ok"] as? Bool, false)
        control.finish()
    }
}
