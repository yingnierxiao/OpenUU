import Foundation
@testable import OpenUUDesktop

/// 只记录测试视图发出的输入，不注入本机桌面。
final class RecordingInputSink: ProxyInputSink {
    var mouse: [(UInt32, Float, Float, UInt8)] = []
    var keys: [(UInt32, Bool)] = []
    func sendMouse(windowID: UInt32, x: Float, y: Float, type: UInt8, button: UInt32, clickCount: UInt32, modifiers: UInt32) { mouse.append((windowID, x, y, type)) }
    func sendScroll(windowID: UInt32, x: Float, y: Float, deltaX: Float, deltaY: Float, isContinuous: Bool, modifiers: UInt32) {}
    func sendKey(windowID: UInt32, keyCode: UInt32, isDown: Bool, isRepeat: Bool, modifiers: UInt32) { keys.append((keyCode, isDown)) }
    func sendTextCommit(windowID: UInt32, text: String) {}
    func sendResizeWindow(windowID: UInt32, width: Float, height: Float) {}
    func sendFileBlob(windowID: UInt32, x: Float, y: Float, fileURL: URL) {}
    func requestKeyframe(windowID: UInt32) {}
}
