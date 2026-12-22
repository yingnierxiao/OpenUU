import Foundation

/// 只传递配置和少量命令，视频、音频和输入仍走原生 QUIC 与渲染链路。
@MainActor
final class HiLinkaRemoteCoordinator {
    private let state: AppState
    private let profileURL: URL
    private var timer: Timer?
    private var busy = false
    private var lastCommandID = ""
    private var errorMessage = ""
    private var binding = ""

    init(state: AppState, profileURL: URL) {
        self.state = state
        self.profileURL = profileURL
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.tick() }
        }
        Task { await tick() }
    }

    private func tick() async {
        guard !busy else { return }
        busy = true
        defer { busy = false; writeStatus() }
        var authorizationValid = false
        do {
            let data = try Data(contentsOf: profileURL)
            guard data.count < 262_144, let json = String(data: data, encoding: .utf8) else { throw failure("Invalid remote profile") }
            let profile = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            let nextBinding = "\(profile?["network"] as? String ?? "")/\(profile?["local_ip"] as? String ?? "")"
            if !binding.isEmpty && binding != nextBinding {
                if state.isHostRunning { await state.stopHostService() }
                state.disconnectAllClientSessions()
            }
            binding = nextBinding
            let configured = state.hostBridge.configureMesh(json)
            _ = state.probeBridge.configureMesh(json)
            for session in state.sessions.values { _ = session.bridge.configureMesh(json) }
            guard configured else {
                if state.isHostRunning { await state.stopHostService() }
                state.disconnectAllClientSessions()
                throw failure("远控授权已失效，请保持 HiLinka 在线")
            }
            authorizationValid = true
            errorMessage = ""
            let directory = profileURL.deletingLastPathComponent().appendingPathComponent("commands")
            let commands = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
            for file in commands.filter({ $0.pathExtension == "json" }).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }).prefix(8) {
                let commandData = try Data(contentsOf: file)
                try FileManager.default.removeItem(at: file)
                guard commandData.count < 16_384,
                      let command = try JSONSerialization.jsonObject(with: commandData) as? [String: Any],
                      let id = command["id"] as? String,
                      let expires = command["expires_at"] as? Double, expires > Date().timeIntervalSince1970 else { continue }
                lastCommandID = id
                switch command["action"] as? String {
                case "start_host":
                    state.hostPIN = command["access_code"] as? String ?? ""
                    state.hostPort = UInt16(command["port"] as? Int ?? 39481)
                    state.refreshPermission()
                    if !state.hasAllHostPermissions { MainPanelCoordinator.shared.showMainPanel(isAutoTriggered: false) }
                    state.requestStartHost()
                case "stop_host": await state.stopHostService()
                case "connect":
                    guard let target = command["target"] as? String, let code = command["access_code"] as? String else { throw failure("Missing remote target") }
                    state.connectHiLinkaDevice(target: target, name: command["name"] as? String ?? target, port: UInt16(command["port"] as? Int ?? 39481), code: code)
                case "disconnect": state.disconnectAllClientSessions()
                case "input_text":
                    guard let target = command["target"] as? String,
                          let session = state.sessions.values.first(where: { $0.target == target && $0.phase.isConnected }),
                          let window = command["window_id"] as? UInt32,
                          let text = command["text"] as? String, text.utf8.count <= 4096 else { throw failure("No active remote input target") }
                    session.bridge.sendTextCommit(windowID: window, text: text)
                default: throw failure("Unsupported remote command")
                }
            }
        } catch {
            // 文件丢失、读失败与解析失败同样撤销授权，不能继续使用上一次配置。
            if !authorizationValid {
                _ = state.hostBridge.configureMesh("{}")
                _ = state.probeBridge.configureMesh("{}")
                for session in state.sessions.values { _ = session.bridge.configureMesh("{}") }
                if state.isHostRunning { await state.stopHostService() }
                state.disconnectAllClientSessions()
            }
            errorMessage = error.localizedDescription
        }
    }

    private func writeStatus() {
        let sessions: [[String: Any]] = state.sessions.values.map { session in
            ["id": session.id, "target": session.target, "connected": session.phase.isConnected,
             "status": session.statusMessage, "frames_received": session.hilinkaFramesReceived,
             "open_windows": session.openWindowCount,
             "apps": session.remoteApps.map { app in ["bundle_id": app.bundle_id, "name": app.name, "windows": app.windows.map { ["window_id": $0.window_id, "title": $0.title] }] }]
        }
        let status: [String: Any] = ["pid": ProcessInfo.processInfo.processIdentifier,
            "updated_at": Date().timeIntervalSince1970, "host_running": state.isHostRunning,
            "host_port": state.hostPort, "screen_permission": state.hasScreenRecordingPermission,
            "input_permission": state.hasAccessibilityPermission, "sessions": sessions,
            "last_command_id": lastCommandID, "error": errorMessage]
        guard let data = try? JSONSerialization.data(withJSONObject: status, options: [.sortedKeys]) else { return }
        let url = profileURL.deletingLastPathComponent().appendingPathComponent("status.json")
        do {
            try data.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch { }
    }

    private func failure(_ message: String) -> NSError { NSError(domain: "HiLinkaRemote", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
}
