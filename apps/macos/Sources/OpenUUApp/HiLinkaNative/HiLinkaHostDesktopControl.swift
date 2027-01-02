import AppKit
import ApplicationServices
import Foundation

/// 原生主机桌面控制：状态、单次解锁、文字剪贴板及会话退出策略。
@MainActor
final class HiLinkaHostDesktopControl {
    var send: (([String: Any]) -> Void)?
    var setPrivacy: ((Bool) async throws -> Void)?
    var displays: (() -> [[String:Any]])?
    var selectDisplay: ((CGDirectDisplayID) async throws -> Void)?
    private var selectedDisplay = ""
    private var displayPending = false
    var setFiles: ((Bool) throws -> Void)?
    private var filesEnabled = false
    var clearPrivacy: (() -> Void)?
    private let mute = HiLinkaHostMute()
    private var challenge = HiLinkaUnlockChallenge()
    private var lastLocked: Bool?
    private var lockOnExit = false
    private var clipboard = false
    private var restoreSound = true
    private var muted = false
    private var privacy = false
    private var pasteboardChange = NSPasteboard.general.changeCount
    private var captureError = ""
    private var unlockState = "idle"
    private var unlockMessage = ""
    private var unlockSubmittedAt: TimeInterval = 0
    private var active = false
    private var epoch: UInt64 = 0
    private var lastState = Data()
    private var privacyPending = false
    private var systemPending = false
    var executeSystemOperation: (String) async throws -> Void = HiLinkaSystemOperations.execute

    /// 锁屏状态缺失时保留 unknown，禁止把无法确定当成未锁屏。
    private func locked() -> Bool? {
        guard let state = CGSessionCopyCurrentDictionary() as? [String: Any],
              let uid = state[kCGSessionUserIDKey as String] as? NSNumber, uid.uint32Value == getuid() else { return nil }
        if let value = state["CGSSessionScreenIsLocked"] as? Bool { return value }
        // 本机实测：锁定时存在值为 true 的键，解锁时系统移除该键。
        // 仅已完成登录且仍在前台控制台的同一用户可判为解锁；快速用户切换等情况保持 unknown。
        guard state[kCGSessionOnConsoleKey as String] as? Bool == true,
              state["kCGSessionLoginDoneKey"] as? Bool == true,
              NSWorkspace.shared.frontmostApplication?.bundleIdentifier != "com.apple.loginwindow" else { return nil }
        return false
    }

    /// 只有 loginwindow 当前聚焦且可写的安全字段才可接收一次性凭据。
    private func secureField() -> AXUIElement? {
        guard locked() == true, AXIsProcessTrusted() else { return nil }
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute as CFString, &raw) == .success,
              let raw, CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        let field = unsafeBitCast(raw, to: AXUIElement.self)
        var pid: pid_t = 0; var subrole: CFTypeRef?; var writable = DarwinBoolean(false)
        guard AXUIElementGetPid(field, &pid) == .success,
              NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.apple.loginwindow",
              AXUIElementCopyAttributeValue(field, kAXSubroleAttribute as CFString, &subrole) == .success,
              subrole as? String == kAXSecureTextFieldSubrole as String,
              AXUIElementIsAttributeSettable(field, kAXValueAttribute as CFString, &writable) == .success, writable.boolValue else { return nil }
        return field
    }

    /// 新会话开始即清除前任策略，避免后继连接继承隐私屏或结束锁屏设置。
    func begin() { finish(); active = true; lastLocked = locked(); publish() }

    /// 每秒只发送发生变化的状态，剪贴板内容只在明确启用且桌面解锁时传输。
    func tick() {
        guard active else { return }
        if !mute.tick() { muted = false; mute.restore() }
        let current = locked()
        if current != lastLocked {
            challenge.clear(); lastLocked = current
            // 新一轮锁屏不能沿用上次成功或失败提示，也不能继承旧提交。
            if current == true { unlockState = "idle"; unlockMessage = ""; unlockSubmittedAt = 0 }
        }
        // 提交密码仅表示交给系统；必须观察到同用户会话解锁才报告成功，失败绝不自动重试。
        if unlockState == "submitted" {
            if current == false { unlockState = "succeeded"; unlockMessage = "远端已解锁" }
            else if ProcessInfo.processInfo.systemUptime - unlockSubmittedAt >= 15 {
                unlockState = "failed"; unlockMessage = "系统未确认解锁，请检查密码后重新验证"
            }
        }
        if clipboard, current == false, NSPasteboard.general.changeCount != pasteboardChange {
            pasteboardChange = NSPasteboard.general.changeCount
            sendClipboard()
        }
        publish()
    }

    /// 仅处理固定桌面命令；异步操作由连接代际保护，响应永不回显秘密。
    func receive(_ json: String) {
        guard active, let data = json.data(using: .utf8), data.count <= 70_000,
              let input = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let action = input["action"] as? String else { return }
        let request = input["request_id"] as? String ?? ""
        switch action {
        case "status":
            if unlockState != "submitted", secureField() != nil { _ = challenge.issue(user: NSUserName(), now: ProcessInfo.processInfo.systemUptime) }
            reply(request, "", ok: true); return
        case "unlock":
            let valid = challenge.consume(value: input["challenge"] as? String ?? "", user: input["user"] as? String ?? "", now: ProcessInfo.processInfo.systemUptime)
            guard valid, unlockState != "submitted", let field = secureField(), let secret = input["secret"] as? String, !secret.isEmpty, secret.utf8.count <= 1024 else { reply(request, "锁屏状态或解锁授权已变化，请重新验证", ok: false); return }
            guard AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, secret as CFString) == .success,
                  locked() == true, let current = secureField(), CFEqual(field, current) else { reply(request, "系统拒绝安全密码输入", ok: false); return }
            CGEvent(keyboardEventSource: nil, virtualKey: 36, keyDown: true)?.post(tap: .cghidEventTap)
            CGEvent(keyboardEventSource: nil, virtualKey: 36, keyDown: false)?.post(tap: .cghidEventTap)
            unlockState = "submitted"; unlockSubmittedAt = ProcessInfo.processInfo.systemUptime
            unlockMessage = "已提交解锁，正在等待系统确认"
            reply(request, unlockMessage, ok: true)
        case "lock": lockScreen()
        case "lock_on_exit": lockOnExit = input["enabled"] as? Bool == true
        case "clipboard": clipboard = input["enabled"] as? Bool == true; pasteboardChange = NSPasteboard.general.changeCount
        case "clipboard_push":
            guard clipboard, locked() == false, let text = input["text"] as? String, text.utf8.count <= 65_536 else { reply(request, "请先开启剪贴板且解锁远端", ok: false); return }
            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string); pasteboardChange = NSPasteboard.general.changeCount
        case "clipboard_pull": if clipboard, locked() == false { sendClipboard() }
        case "mute":
            let enabled = input["enabled"] as? Bool == true
            guard mute.set(enabled) else { reply(request, "当前音频输出设备不支持静音", ok: false); return }; muted = enabled
        case "privacy":
            guard !privacyPending else { reply(request, "隐私屏设置正在处理", ok: false); return }
            privacyPending = true
            let enabled = input["enabled"] as? Bool == true; let token = epoch
            Task { @MainActor [weak self] in
                guard let self, self.active, self.epoch == token else { return }
                defer { if self.epoch == token { self.privacyPending = false } }
                do {
                    guard let operation = self.setPrivacy else { return }
                    try await operation(enabled)
                    guard self.active, self.epoch == token else { try? await operation(false); return }
                    self.privacy = enabled; self.reply(request, enabled ? "隐私屏已开启" : "隐私屏已关闭", ok: true)
                } catch { self.reply(request, "隐私屏未能开启，已恢复本机显示", ok: false) }
            }
            return
        case "select_display":
            guard !displayPending, let selectDisplay, let value=input["display_id"] as? String, let id=UInt32(value), displays?().contains(where:{$0["id"] as? String == value}) == true else { reply(request,"显示器已移除或正在切换",ok:false);return }
            displayPending=true;let token=epoch
            Task { @MainActor [weak self] in
                guard let self else { return }
                defer { if self.epoch==token { self.displayPending=false } }
                do { try await selectDisplay(id);guard self.active,self.epoch==token else{return};self.selectedDisplay=value;self.reply(request,"显示器已切换",ok:true) }
                catch { if self.active,self.epoch==token {self.reply(request,"显示器未能切换，请刷新列表",ok:false)} }
            }
            return
        case "file_access":
            guard input["enabled"] as? Bool != true || locked() == false else { reply(request,"请先解锁远端电脑",ok:false);return }
            guard let setFiles else { reply(request,"此主机未启用文件组件",ok:false);return }
            do { let enabled=input["enabled"] as? Bool == true; try setFiles(enabled);filesEnabled=enabled }
            catch { reply(request,"文件传输目录不可用",ok:false);return }
        case "restore_sound": restoreSound = input["enabled"] as? Bool == true
        case "restart", "shutdown", "task_manager":
            guard !systemPending else { reply(request,"系统操作正在确认",ok:false);return }
            systemPending=true;let token=epoch
            Task { @MainActor [weak self] in
                guard let self, self.active, self.epoch==token else {return}
                defer { if self.epoch==token {self.systemPending=false} }
                do { try await self.executeSystemOperation(action);if self.active,self.epoch==token {self.reply(request,"系统已接受操作",ok:true)} }
                catch { if self.active,self.epoch==token {self.reply(request,"系统未接受此操作，请检查本机自动化权限",ok:false)} }
            }
            return
        case "end": finish(); return
        default: reply(request, "此主机不支持该操作", ok: false); return
        }
        reply(request, "", ok: true)
    }

    /// 采集结果随现有桌面状态发送，避免控制端只得到连接成功而静默黑屏。
    func setCaptureError(_ message: String?) {
        captureError = message ?? ""
        if active { publish() }
    }

    /// 设备状态只包含非秘密元数据，剪贴板正文走独立原生响应。
    private func state() -> [String: Any] {
        var result: [String: Any] = ["display_supported": selectDisplay != nil, "displays": displays?() ?? [], "selected_display":selectedDisplay, "files_supported": setFiles != nil, "files_enabled": filesEnabled, "system_supported": true, "restore_sound_supported": true, "restore_sound": restoreSound, "capture_error": captureError, "unlock_state": unlockState, "message": unlockMessage, "user": NSUserName(), "unlock_supported": secureField() != nil, "clipboard_supported": true,
            "privacy_supported": true, "mute_supported": mute.supported, "lock_supported": AXIsProcessTrusted(), "challenge": challenge.value,
            "privacy": privacy, "mute": muted, "lock_on_exit": lockOnExit, "clipboard": clipboard]
        if let value = locked() { result["locked"] = value }
        return result
    }
    /// 相同状态不反复编码和发送到移动端。
    private func publish(force: Bool = false) {
        let value = state(); let data = (try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])) ?? Data()
        if force || data != lastState { lastState = data; send?(value) }
    }
    /// 非秘密结果允许显示在工具面板中。
    private func reply(_ request: String, _ message: String, ok: Bool) {
        var value = state(); value["request_id"] = request; value["message"] = message; value["ok"] = ok; send?(value)
    }
    /// 文字限长，不读取图片、文件及安全密码字段。
    private func sendClipboard() {
        guard let text = NSPasteboard.general.string(forType: .string), text.utf8.count <= 65_536 else { return }
        send?(["action": "clipboard", "text": text])
    }
    /// 系统锁屏快捷键只在辅助功能授权后发送。
    private func lockScreen() {
        guard AXIsProcessTrusted() else { return }
        let down = CGEvent(keyboardEventSource: nil, virtualKey: 12, keyDown: true)
        down?.flags = [.maskControl, .maskCommand]; down?.post(tap: .cghidEventTap)
        let up = CGEvent(keyboardEventSource: nil, virtualKey: 12, keyDown: false)
        up?.flags = [.maskControl, .maskCommand]; up?.post(tap: .cghidEventTap)
        challenge.clear()
    }
    /// 断开、撤权及退出都恢复音频和遮罩；用户设置了结束锁屏才锁屏。
    func finish() {
        systemPending = false
        if filesEnabled { try? setFiles?(false); filesEnabled=false }
        epoch &+= 1; challenge.clear(); let shouldLock = active && lockOnExit
        captureError = ""; unlockState = "idle"; unlockMessage = ""; unlockSubmittedAt = 0
        selectedDisplay="";displayPending=false
        active = false; privacyPending = false; clipboard = false; lockOnExit = false; muted = false; privacy = false; lastState = Data()
        if restoreSound { mute.restore() } else { mute.keepCurrent() }
        restoreSound = true; clearPrivacy?()
        if shouldLock { lockScreen() }
    }
}
