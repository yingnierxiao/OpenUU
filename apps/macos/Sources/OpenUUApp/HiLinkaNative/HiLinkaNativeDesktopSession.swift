import AppKit
import ApplicationServices
import Foundation

/// 宿主进程内的原生远控会话；不启动独立应用，不读写文件命令队列。
@MainActor
final class HiLinkaNativeDesktopSession {
    private let bridge: OpenUUBridge
    private let injector = InputInjector()
    private var capture: MultiWindowCaptureManager?
    private let generation = HostCaptureGeneration()
    private var viewers: [String: HiLinkaNativeViewer] = [:]
    private let deviceName: String
    private var profile = "{}"
    private var binding = ""
    private var hostRunning = false
    private var errorMessage = ""
    private let controlGeneration = HostCaptureGeneration()
    private var leaseExpiresAt: TimeInterval = 0
    private var leaseTimer: Timer?

    init(directory: String, name: String) throws {
        try HiLinkaRemoteContext.prepareEmbedded(directory: directory)
        deviceName = name
        bridge = OpenUUBridge(deviceName: name)
        let events = controlGeneration
        bridge.onControlEvent = { [weak self] event in
            let generation = events.current
            Task { @MainActor [weak self] in
                guard events.current == generation else { return }
                self?.receive(event)
            }
        }
        bridge.onStatus = { [weak self] message in
            Task { @MainActor [weak self] in
                if message.contains("disconnected") { self?.stopCapture() }
            }
        }
    }

    func action(_ input: [String: Any]) throws -> Any {
        switch input["action"] as? String {
        case "identity":
            guard let value = bridge.meshIdentityJSON(), let data = value.data(using: .utf8) else { throw failure("无法读取公开配对身份") }
            return try JSONSerialization.jsonObject(with: data)
        case "configure":
            guard let value = input["profile"], JSONSerialization.isValidJSONObject(value) else { throw failure("无效的私网授权") }
            let data = try JSONSerialization.data(withJSONObject: value)
            guard let json = String(data: data, encoding: .utf8) else { throw failure("无效的私网授权编码") }
            let next = (value as? [String: Any])?["local_ip"] as? String ?? ""
            if binding != next { stopHost(); disconnect() }
            binding = next
            profile = json
            // 刷新授权前撤销已排队的旧输入，避免撤销后继续注入。
            controlGeneration.advance()
            let valid = bridge.configureMesh(json)
            for viewer in viewers.values { _ = viewer.bridge.configureMesh(json) }
            guard valid, let expires = (value as? [String: Any])?["lease_expires_at"] as? NSNumber,
                  expires.doubleValue > Date().timeIntervalSince1970 else {
                expireAuthorization()
                throw failure("远控私网授权已失效")
            }
            leaseExpiresAt = expires.doubleValue
            if leaseTimer == nil {
                leaseTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                    Task { @MainActor [weak self] in self?.checkAuthorization() }
                }
            }
            if (value as? [String: Any])?["host_enabled"] as? Bool != true { stopHost() }
        case "host":
            if input["enabled"] as? Bool == true {
                guard leaseExpiresAt > Date().timeIntervalSince1970 else { throw failure("远控私网授权已失效") }
                guard CGPreflightScreenCaptureAccess(), AXIsProcessTrusted() else { throw failure("请在系统设置中为 HiLinka 开启屏幕录制和辅助功能权限") }
                let code = input["access_code"] as? String ?? ""
                guard (6...128).contains(code.utf8.count) else { throw failure("远控访问码无效") }
                let port = UInt16(exactly: input["port"] as? Int ?? 39481) ?? 39481
                guard bridge.startHost(port: port, preferredPIN: code) != nil else { throw failure("无法启动私网被控监听") }
                hostRunning = true
            } else { stopHost() }
        case "connect":
            guard let target = input["target"] as? String, let code = input["access_code"] as? String else { throw failure("缺少目标设备或访问码") }
            viewers.removeValue(forKey: target)?.disconnect()
            let viewer = HiLinkaNativeViewer(target: target, name: input["name"] as? String ?? target, deviceName: deviceName, profile: profile)
            viewers[target] = viewer
            guard viewer.connect(port: UInt16(exactly: input["port"] as? Int ?? 39481) ?? 39481, code: code) else { throw failure("原生远控连接启动失败") }
        case "disconnect": disconnect()
        case "input_text":
            guard let target = input["target"] as? String, let viewer = viewers[target], viewer.connected,
                  let id = input["window_id"] as? UInt32, let text = input["text"] as? String, text.utf8.count <= 4096 else { throw failure("没有有效的远控输入目标") }
            viewer.bridge.sendTextCommit(windowID: id, text: text)
        case "status": break
        default: throw failure("不支持的原生远控操作")
        }
        return snapshot
    }

    private func receive(_ event: ControlEventMessage) {
        guard hostRunning else { return }
        guard leaseExpiresAt > Date().timeIntervalSince1970 else { expireAuthorization(); return }
        switch event.type {
        case "start_session":
            guard event.bundle_id == MultiWindowCaptureManager.fullDesktopBundleID else { return }
            if capture == nil {
                let manager = MultiWindowCaptureManager()
                let sender = bridge
                let generation = self.generation
                let current = generation.current
                manager.targetFPS = 30
                manager.onEncodedFrame = { codec, flags, id, timestamp, width, height, data in
                    generation.sendIfCurrent(current) { sender.sendVideoFrame(codec: codec, flags: flags, windowID: id, timestampUS: timestamp, width: width, height: height, data: data) }
                }
                manager.onEncodedAudio = { codec, flags, channels, sampleRate, timestamp, data in
                    generation.sendIfCurrent(current) { sender.sendAudioFrame(codec: codec, flags: flags, channels: channels, sampleRate: sampleRate, timestampUS: timestamp, data: data) }
                }
                manager.onStatus = { [weak self] status in self?.errorMessage = status }
                capture = manager
            }
            if let manager = capture { Task { await manager.addSharedApp(bundleID: MultiWindowCaptureManager.fullDesktopBundleID) } }
        case "stop_session": stopCapture()
        case "request_keyframe":
            if let manager = capture { Task { await manager.requestClientKeyframe(windowID: event.window_id ?? 0) } }
        case "mouse", "scroll", "key", "text_commit": injector.handleControlEvent(event)
        default: break
        }
    }

    private func stopCapture() { generation.advance(); capture?.retire(); capture = nil }
    private func stopHost() { hostRunning = false; bridge.stopHost(); stopCapture() }
    private func disconnect() { for viewer in viewers.values { viewer.disconnect() }; viewers.removeAll() }
    private func checkAuthorization() {
        if leaseExpiresAt <= Date().timeIntervalSince1970 { expireAuthorization() }
    }
    private func expireAuthorization() {
        controlGeneration.advance()
        leaseTimer?.invalidate()
        leaseTimer = nil
        leaseExpiresAt = 0
        stopHost()
        disconnect()
    }
    func shutdown() { expireAuthorization() }
    var snapshot: [String: Any] {
        ["pid": ProcessInfo.processInfo.processIdentifier, "updated_at": Date().timeIntervalSince1970,
         "host_running": hostRunning, "screen_permission": CGPreflightScreenCaptureAccess(), "input_permission": AXIsProcessTrusted(),
         "sessions": viewers.values.map(\.snapshot), "error": errorMessage]
    }
    private func failure(_ message: String) -> NSError { NSError(domain: "HiLinkaRemote", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
}
