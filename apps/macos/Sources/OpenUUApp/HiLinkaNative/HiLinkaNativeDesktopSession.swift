import AppKit
import ApplicationServices
import Foundation

/// 宿主进程内的原生远控会话；不启动独立应用，不读写文件命令队列。
@MainActor
final class HiLinkaNativeDesktopSession {
    private let bridge: OpenUUBridge
    private let injector = InputInjector()
    private let desktopControl = HiLinkaHostDesktopControl()
    private var privacyScreen: HiLinkaPrivacyScreen?
    private let catalog = HostAppLibraryCatalog()
    private var capture: MultiWindowCaptureManager?
    private let sleepPreventer = SleepPreventer()
    private var displayObservers: [NSObjectProtocol] = []
    // 客户端在 start_session 之前发送设置；必须保留到采集器创建，避免首帧按原始分辨率发送。
    private var clientQuality: ClientStreamQualityConfig = .default
    private let generation = HostCaptureGeneration()
    private var viewers: [String: HiLinkaNativeViewer] = [:]
    private let deviceName: String
    private var profile = "{}"
    private var binding = ""
    private var hostRunning = false
    private var errorMessage = ""
    private let controlGeneration = HostCaptureGeneration()
    private var leaseExpiresAt: TimeInterval = 0
    private var authorizationBinding: Data?
    private var leaseTimer: Timer?

    init(directory: String, name: String) throws {
        try HiLinkaRemoteContext.prepareEmbedded(directory: directory)
        deviceName = name
        bridge = OpenUUBridge(deviceName: name)
        if let base=FileManager.default.urls(for:.downloadsDirectory,in:.userDomainMask).first { _=bridge.setRemoteToolPolicy(allowFiles:false,allowTerminal:false,filesRoot:base.appendingPathComponent("HiLinka Transfers").path) }
        desktopControl.displays = { NSScreen.screens.prefix(32).compactMap { screen in
            guard let id=screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            let rect=CGDisplayBounds(id.uint32Value)
            return ["id":id.stringValue,"name":screen.localizedName,"width":Int(rect.width),"height":Int(rect.height)]
        } }
        desktopControl.selectDisplay = { [weak self] id in
            guard let self,let capture=self.capture else {throw NSError(domain:"HiLinkaDisplay",code:3)}
            try await capture.selectDesktopDisplay(id)
            guard self.capture === capture else {throw NSError(domain:"HiLinkaDisplay",code:4)}
            self.injector.setVirtualDisplayID(id)
        }
        desktopControl.setFiles = { [weak self] enabled in
            guard let self else { return }
            let base=FileManager.default.urls(for:.downloadsDirectory,in:.userDomainMask).first!.appendingPathComponent("HiLinka Transfers",isDirectory:true)
            try FileManager.default.createDirectory(at:base,withIntermediateDirectories:true)
            guard base.resolvingSymlinksInPath().standardizedFileURL == base.standardizedFileURL else { throw self.failure("文件目录不能是链接") }
            guard self.bridge.setRemoteToolPolicy(allowFiles:enabled,allowTerminal:false,filesRoot:base.path) else { throw self.failure("文件策略未生效") }
        }
        desktopControl.send = { [weak self] in self?.bridge.sendDesktopState($0) }
        desktopControl.setPrivacy = { [weak self] enabled in
            guard let self else { return }
            if !enabled { self.privacyScreen?.close(); self.privacyScreen = nil; try? await self.capture?.setDesktopExclusions([]); return }
            guard let capture = self.capture else { throw self.failure("请先打开完整桌面") }
            self.privacyScreen?.close()
            let overlay = HiLinkaPrivacyScreen(); self.privacyScreen = overlay
            overlay.onExit = { [weak self] in self?.desktopControl.receive("{\"action\":\"privacy\",\"enabled\":false}") }
            overlay.prepare()
            do {
                try await capture.setDesktopExclusions(overlay.windowIDs)
                guard self.capture === capture, self.privacyScreen === overlay else { overlay.close(); throw self.failure("会话已变化") }
                overlay.show()
            } catch { overlay.close(); throw error }
        }
        desktopControl.clearPrivacy = { [weak self] in self?.privacyScreen?.close(); self?.privacyScreen = nil }
        // 嵌入宿主没有独立应用的电源回调，必须自行管理显示器休眠与恢复。
        let notifications = NSWorkspace.shared.notificationCenter
        displayObservers = [
            notifications.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in self?.capture?.handleDisplayDidSleep() }
            },
            notifications.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in await self?.capture?.handleDisplayDidWake() }
            }
        ]
        let events = controlGeneration
        bridge.onControlEvent = { [weak self] event in
            let generation = events.current
            Task { @MainActor [weak self] in
                guard events.current == generation else { return }
                self?.receive(event)
            }
        }
        bridge.onStatus = { [weak self] message in
            if message.hasPrefix("client connected:") || message.contains("disconnected") { events.advance() }
            Task { @MainActor [weak self] in
                if message.contains("disconnected") || message.hasPrefix("client connected:") { self?.stopCapture() }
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
            // 只有权限集合改变才丢弃已排队输入；正常续租不打断键鼠。
            var scope = value as? [String: Any] ?? [:]
            scope.removeValue(forKey: "lease_expires_at")
            let bindingData = try JSONSerialization.data(withJSONObject: scope, options: [.sortedKeys])
            if authorizationBinding != bindingData { controlGeneration.advance(); authorizationBinding = bindingData }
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
                sleepPreventer.updateState(hostListening: true, activeClientConnected: false, preventDisplaySleepDuringSession: true)
            } else { stopHost() }
        case "connect":
            guard let target = input["target"] as? String, let code = input["access_code"] as? String else { throw failure("缺少目标设备或访问码") }
            viewers.removeValue(forKey: target)?.disconnect()
            let viewer = HiLinkaNativeViewer(target: target, name: input["name"] as? String ?? target, deviceName: deviceName, profile: profile)
            viewers[target] = viewer
            guard viewer.connect(port: UInt16(exactly: input["port"] as? Int ?? 39481) ?? 39481, code: code) else { throw failure("原生远控连接启动失败") }
        case "close_window":
            guard let viewer = selectedViewer(input), let id = input["window_id"] as? UInt32 else { throw failure("远控窗口已失效") }
            viewer.closeWindow(id)
        case "start_app":
            guard let viewer = selectedViewer(input), viewer.connected,
                  let bundle = input["bundle_id"] as? String,
                  bundle == MultiWindowCaptureManager.fullDesktopBundleID || viewer.apps.contains(where: { $0.bundle_id == bundle }) else { throw failure("无效的远端应用") }
            try viewer.startApp(bundleID: bundle, windowID: input["window_id"] as? UInt32 ?? 0)
        case "disconnect": disconnect()
        case "input_text":
            guard let target = input["target"] as? String, let viewer = viewers[target], viewer.connected,
                  let id = input["window_id"] as? UInt32, let text = input["text"] as? String, text.utf8.count <= 4096 else { throw failure("没有有效的远控输入目标") }
            viewer.bridge.sendTextCommit(windowID: id, text: text)
        case "logs":
            let lines=OpenUULogger.shared.recentEntries(limit:600).filter { ["CAPTURE","REMOTE","UNLOCK"].contains($0.category) }.map(\.formatted)
            return ["content":lines.joined(separator:"\n"),"source":"remote"]
        case "status": break
        default: throw failure("不支持的原生远控操作")
        }
        return snapshot
    }

    private func selectedViewer(_ input: [String: Any]) -> HiLinkaNativeViewer? {
        guard let target = input["target"] as? String, let id = input["session_id"] as? String,
              let viewer = viewers[target], viewer.sessionID == id else { return nil }
        return viewer
    }

    func surface(parent: NSView?, command: [String: Any]) throws -> [String: Any] {
        guard leaseExpiresAt > Date().timeIntervalSince1970,
              let viewer = selectedViewer(command), let id = command["window_id"] as? UInt32 else { throw failure("画面授权已失效") }
        return try viewer.surface(windowID: id, parent: parent, command: command)
    }

    private func receive(_ event: ControlEventMessage) {
        guard hostRunning else { return }
        guard leaseExpiresAt > Date().timeIntervalSince1970 else { expireAuthorization(); return }
        switch event.type {
        case "desktop_command":
            if let json = event.desktop_json { desktopControl.receive(json) }
        case "stream_quality":
            guard let mode = event.quality_mode.flatMap(StreamQualityMode.init(rawValue:)) else { return }
            clientQuality = ClientStreamQualityConfig(mode: mode, maxLongEdge: min(3840, Int(event.max_long_edge ?? 1920)), maxFPS: min(60, Int(event.max_fps ?? 30)), maxBitrateKbps: min(20_000, Int(event.max_bitrate_kbps ?? 6000)), preferHEVC: false, hevcUnsupported: true)
            capture?.clientQuality = clientQuality
        case "audio_control": capture?.setAudioPreferences(enabled: event.audio_enabled ?? false, muteHost: event.mute_host ?? false)
        case "list_apps_req":
            let epoch = generation.current
            Task { @MainActor [weak self] in
                guard let self else { return }
                let apps = await catalog.buildAppList(includeInstalled: false, compactIcons: true, zoomCoordinator: nil, virtualDisplayID: 0)
                guard hostRunning, generation.current == epoch, leaseExpiresAt > Date().timeIntervalSince1970 else { return }
                bridge.sendAppList(apps)
            }
        case "start_session":
            guard let bundle = event.bundle_id, !bundle.isEmpty, bundle.utf8.count <= 1024 else { return }
            if capture == nil {
                desktopControl.begin()
                let manager = MultiWindowCaptureManager()
                manager.clientQuality = clientQuality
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
                manager.onTopologyChanged = { items in sender.sendWindowTopology(items, generation: generation, session: current) }
                manager.onWindowContentInset = { [weak self] id, inset in self?.injector.setContentInset(for: id, inset: inset) }
                // 会话期间节流上报光标位置,客户端键盘打开时据此平移视口。
                injector.onCursorPositionChanged = { x, y in
                    generation.sendIfCurrent(current) { sender.sendCursorPosition(x: x, y: y) }
                }
                injector.startCursorPositionReporting()
                // 只在本代采集会话中唤醒显示器；锁屏认证仍由系统处理。
                let power = sleepPreventer
                power.updateState(hostListening: hostRunning, activeClientConnected: true, preventDisplaySleepDuringSession: true)
                manager.ensureDisplayAwakeForCapture = { await power.ensureDisplayAwake() }
                manager.isDisplayEffectivelyAsleep = { power.isDisplayEffectivelyAsleep() }
                manager.onCaptureError = { [weak self] message in
                    guard generation.current == current, let self else { return }
                    self.errorMessage = message ?? ""
                    self.desktopControl.setCaptureError(message)
                }
                capture = manager
            }
            if let manager = capture {
                Task { @MainActor in
                    if let id = event.window_id, id != 0 { await manager.focusAndShareSpecificWindow(bundleID: bundle, windowID: id) }
                    else { await manager.addSharedApp(bundleID: bundle) }
                }
            }
        case "stop_session":
            if let manager = capture, let id = event.window_id { Task { await manager.stopWindow(windowID: id) } }
        case "request_keyframe":
            if let manager = capture { Task { await manager.requestClientKeyframe(windowID: event.window_id ?? 0) } }
        case "mouse", "scroll", "key", "text_commit": injector.handleControlEvent(event)
        default: break
        }
    }

    /// 结束客户端会话同时清除其画质配置，下一位客户端必须重新提供自己的设置。
    private func stopCapture() {
        injector.setVirtualDisplayID(0)
        injector.stopCursorPositionReporting()
        sleepPreventer.updateState(hostListening: hostRunning, activeClientConnected: false, preventDisplaySleepDuringSession: true)
        errorMessage = ""
        desktopControl.finish(); privacyScreen?.close(); privacyScreen = nil; generation.advance(); capture?.retire(); capture = nil; clientQuality = .default }
    private func stopHost() { hostRunning = false; bridge.stopHost(); stopCapture() }
    private func disconnect() { for viewer in viewers.values { viewer.disconnect() }; viewers.removeAll() }
    private func checkAuthorization() {
        desktopControl.tick()
        if leaseExpiresAt <= Date().timeIntervalSince1970 { expireAuthorization() }
    }
    private func expireAuthorization() {
        controlGeneration.advance()
        leaseTimer?.invalidate()
        leaseTimer = nil
        leaseExpiresAt = 0
        authorizationBinding = nil
        stopHost()
        disconnect()
    }
    /// 结束宿主时释放电源断言和观察者，不遗留常亮或阻止休眠状态。
    func shutdown() {
        expireAuthorization()
        sleepPreventer.releaseAll()
        for observer in displayObservers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        displayObservers.removeAll()
    }
    var snapshot: [String: Any] {
        ["pid": ProcessInfo.processInfo.processIdentifier, "updated_at": Date().timeIntervalSince1970,
         "host_running": hostRunning, "screen_permission": CGPreflightScreenCaptureAccess(), "input_permission": AXIsProcessTrusted(),
         "sessions": viewers.values.map(\.snapshot), "error": errorMessage]
    }
    private func failure(_ message: String) -> NSError { NSError(domain: "HiLinkaRemote", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
}
