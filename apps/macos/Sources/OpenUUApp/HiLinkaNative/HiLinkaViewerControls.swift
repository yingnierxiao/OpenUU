import AppKit
import Foundation

/// 嵌入式主控复用 OpenUU 的桌面协议、音频与文件管理器；秘密不进入宿主快照。
@MainActor
final class HiLinkaViewerControls {
    private let bridge: OpenUUBridge
    private let valid: () -> Bool
    private let audio: AudioStreamPlayer
    private let tools: RemoteToolsStore
    private var desktop: [String: Any] = [:]
    private var fileRequest = ""
    private var revokingFiles = false
    private var fileTimeout: Task<Void, Never>?
    private var unlockRequest = ""
    private var clipboardChange = NSPasteboard.general.changeCount
    private var timer: Timer?
    private(set) var settings: [String: Any] = ["quality": 2, "fps": 30, "resolution": 1920,
        "bitrate": 6000, "custom_bitrate": false, "audio": false, "view_only": false, "cursor": true]

    init(bridge: OpenUUBridge, audio: AudioStreamPlayer, name: String, valid: @escaping () -> Bool) {
        self.bridge = bridge; self.audio = audio; self.valid = valid
        tools = RemoteToolsStore(deviceName: name, bridge: bridge, getLinkLabel: { "HiLinka" })
        tools.onFileManagerClosed = { [weak self] in self?.revokeOrDisconnect() }
        audio.setMuted(true)
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.clipboardTick() }
        }
    }

    var viewOnly: Bool { settings["view_only"] as? Bool == true }
    var publicDesktop: [String: Any] {
        var result: [String: Any] = [:]
        for key in ["locked", "unlock_supported", "unlock_state", "clipboard_supported", "privacy_supported", "mute_supported", "lock_supported", "privacy", "mute", "lock_on_exit", "clipboard", "message", "files_supported", "files_enabled", "displays", "display_supported", "selected_display", "system_supported", "restore_sound", "restore_sound_supported"] {
            result[key] = desktop[key]
        }
        result["credential_saved"] = false
        return result
    }

    func apply(_ input: [String: Any]) throws {
        var next = settings
        for (key, value) in input {
            guard settings[key] != nil else { throw failure("此平台不支持设置：\(key)") }
            if ["audio", "view_only", "cursor", "custom_bitrate"].contains(key) {
                guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { throw failure("设置类型错误") }
            } else {
                guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), number.doubleValue == Double(number.intValue) else { throw failure("画质必须为整数") }
                let n = number.intValue
                guard (key == "quality" && (1...5).contains(n)) || (key == "fps" && [30, 60].contains(n)) || (key == "resolution" && [960, 1280, 1920, 2560].contains(n)) || (key == "bitrate" && (256...100000).contains(n)) else { throw failure("无效画质设置") }
            }
            next[key] = value
        }
        settings = next
        if viewOnly { try revokeFiles(); unlockRequest = "" }
        audio.setMuted(settings["audio"] as? Bool != true)
        bridge.sendAudioControl(enabled: settings["audio"] as? Bool == true, muteHost: false)
        sendQuality()
    }

    func sendQuality() {
        let custom = settings["custom_bitrate"] as? Bool == true
        let quality = settings["quality"] as? Int ?? 2
        bridge.sendStreamQuality(qualityMode: UInt32(quality), maxLongEdge: UInt32(settings["resolution"] as? Int ?? 1920), maxFPS: UInt32(settings["fps"] as? Int ?? 30), maxBitrateKbps: UInt32(custom ? settings["bitrate"] as? Int ?? 6000 : quality == 1 ? 10000 : 6000), preferHEVC: false, hevcUnsupported: true)
    }

    func receive(_ event: ControlEventMessage) {
        tools.handleControlEvent(event)
        guard event.type == "desktop_state", let json = event.desktop_json, let data = json.data(using: .utf8),
              let next = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        if next["action"] as? String == "clipboard" {
            if !viewOnly, desktop["clipboard"] as? Bool == true, desktop["locked"] as? Bool == false,
               let text = next["text"] as? String, text.utf8.count <= 65536 {
                NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
                clipboardChange = NSPasteboard.general.changeCount
            }
            return
        }
        desktop = next
        if !fileRequest.isEmpty, next["request_id"] as? String == fileRequest {
            fileTimeout?.cancel(); fileRequest = ""
            if !viewOnly, next["ok"] as? Bool == true, next["files_enabled"] as? Bool == true {
                tools.updateConnectionState(connected: valid(), statusMessage: "已授权")
                tools.presentFileManager()
            } else { revokeOrDisconnect() }
        }
        if viewOnly, next["files_enabled"] as? Bool == true { revokeOrDisconnect() }
        if !unlockRequest.isEmpty, next["request_id"] as? String == unlockRequest {
            unlockRequest = ""
            if next["ok"] as? Bool == true { promptUnlock() }
        }
    }

    func desktopAction(_ operation: String, enabled: Bool) throws {
        guard !viewOnly || operation == "status" else { throw failure("仅观看模式不能控制桌面") }
        switch operation {
        case "unlock":
            guard desktop["unlock_state"] as? String != "submitted", unlockRequest.isEmpty else { throw failure("正在等待远端系统确认") }
            unlockRequest = UUID().uuidString
            do { try send(["action": "status", "request_id": unlockRequest]) } catch { unlockRequest = ""; throw error }
        case "clipboard_push": try pushClipboard()
        case "status", "lock", "lock_on_exit", "clipboard", "clipboard_pull", "mute", "privacy", "restore_sound":
            try send(["action": operation, "enabled": enabled, "request_id": UUID().uuidString])
        default: throw failure("此主控不支持该操作")
        }
    }

    func localAction(_ operation: String) throws {
        guard !viewOnly else { throw failure("仅观看模式不能控制远端") }
        switch operation {
        case "files":
            guard desktop["files_supported"] as? Bool == true, fileRequest.isEmpty else { throw failure("文件功能不可用或正在授权") }
            fileRequest = UUID().uuidString
            do { try send(["action": "file_access", "enabled": true, "request_id": fileRequest]) } catch { fileRequest = ""; throw error }
            fileTimeout?.cancel()
            fileTimeout = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .seconds(10)) } catch { return }
                guard let self, !self.fileRequest.isEmpty else { return }; self.revokeOrDisconnect()
            }
        case "display":
            guard desktop["display_supported"] as? Bool == true, let displays = desktop["displays"] as? [[String: Any]], !displays.isEmpty else { throw failure("远端没有可选显示器") }
            let alert = NSAlert(); alert.messageText = "选择远端显示器"
            let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 320, height: 28))
            picker.addItems(withTitles: displays.map { $0["name"] as? String ?? "显示器" })
            alert.accessoryView = picker; alert.addButton(withTitle: "切换"); alert.addButton(withTitle: "取消")
            if alert.runModal() == .alertFirstButtonReturn, valid(), !viewOnly, displays.indices.contains(picker.indexOfSelectedItem), let id = displays[picker.indexOfSelectedItem]["id"] as? String {
                try send(["action": "select_display", "display_id": id, "request_id": UUID().uuidString])
            }
        default: throw failure("不支持的本机操作")
        }
    }

    func systemAction(_ operation: String) throws {
        guard !viewOnly, ["restart", "shutdown", "task_manager"].contains(operation), desktop["system_supported"] as? Bool == true else { throw failure("系统操作不可用") }
        if operation != "task_manager" {
            let alert = NSAlert(); alert.messageText = operation == "restart" ? "重启远端电脑？" : "关闭远端电脑？"
            alert.informativeText = "远程连接将断开，未保存的工作可能丢失。"; alert.addButton(withTitle: "确认"); alert.addButton(withTitle: "取消")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        guard !viewOnly, valid() else { throw failure("会话已结束") }
        try send(["action": operation, "request_id": UUID().uuidString])
    }

    private func promptUnlock() {
        guard !viewOnly, valid(), desktop["locked"] as? Bool == true, desktop["unlock_supported"] as? Bool == true,
              let challenge = desktop["challenge"] as? String, !challenge.isEmpty, let user = desktop["user"] as? String else { return }
        let alert = NSAlert(); alert.messageText = "验证并解锁远端电脑"; alert.informativeText = "输入远端系统登录密码，本次验证不保存密码。"
        let password = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 28)); alert.accessoryView = password
        alert.addButton(withTitle: "验证"); alert.addButton(withTitle: "取消"); alert.window.initialFirstResponder = password
        defer { password.stringValue = "" }
        guard alert.runModal() == .alertFirstButtonReturn, !viewOnly, valid(), desktop["locked"] as? Bool == true,
              desktop["user"] as? String == user, desktop["challenge"] as? String == challenge,
              (1...1024).contains(password.stringValue.utf8.count), !password.stringValue.contains("\0") else { return }
        do { try send(["action": "unlock", "user": user, "challenge": challenge, "secret": password.stringValue, "request_id": UUID().uuidString]); desktop.removeValue(forKey: "challenge") }
        catch { desktop["message"] = "解锁请求发送失败" }
    }

    private func clipboardTick() {
        guard valid(), !viewOnly, desktop["clipboard"] as? Bool == true, desktop["locked"] as? Bool == false else { return }
        if clipboardChange != NSPasteboard.general.changeCount { try? pushClipboard() }
    }
    private func pushClipboard() throws {
        guard desktop["clipboard"] as? Bool == true, desktop["locked"] as? Bool == false else { throw failure("请开启剪贴板并解锁远端") }
        clipboardChange = NSPasteboard.general.changeCount
        guard let text = NSPasteboard.general.string(forType: .string), text.utf8.count <= 65536 else { throw failure("剪贴板为空或文字过长") }
        try send(["action": "clipboard_push", "text": text])
    }
    private func revokeFiles() throws {
        guard !revokingFiles else { return }; revokingFiles = true
        defer { revokingFiles = false }
        let shouldRevoke = !fileRequest.isEmpty || desktop["files_enabled"] as? Bool == true
        fileRequest = ""; fileTimeout?.cancel(); fileTimeout = nil
        for transfer in tools.transfers where transfer.state == 1 || transfer.state == 2 { tools.cancelTransfer(transfer.id) }
        tools.updateConnectionState(connected: false, statusMessage: "文件访问已关闭"); tools.closeWindows()
        if shouldRevoke, valid() { try send(["action": "file_access", "enabled": false, "request_id": UUID().uuidString]) }
    }
    private func revokeOrDisconnect() {
        do { try revokeFiles() } catch { bridge.disconnect() }
    }
    func endDesktop() {
        revokeOrDisconnect(); unlockRequest = ""
        if valid() { _ = bridge.sendDesktopCommand(["action": "end"]) }
        desktop = [:]
    }
    func stop() {
        revokeOrDisconnect(); unlockRequest = ""; timer?.invalidate(); timer = nil
        tools.closeWindows(); audio.stop()
    }
    private func send(_ value: [String: Any]) throws {
        guard valid(), bridge.sendDesktopCommand(value) else { throw failure("桌面指令发送失败或会话已结束") }
    }
    private func failure(_ message: String) -> NSError { NSError(domain: "HiLinkaViewerControls", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
}
