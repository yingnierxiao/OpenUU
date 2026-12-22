import AppKit
import Foundation

/// 画面窗口直接属于宿主进程，复用原生解码器，不创建 OpenUU 应用或 Dock 代理子进程。
@MainActor
final class HiLinkaNativeViewer {
    let bridge: OpenUUBridge
    let target: String
    private let name: String
    private let router = FastVideoRouter()
    private let counters = HiLinkaVideoCounters()
    private let audio = AudioStreamPlayer()
    private var windows: [UInt32: ProxyWindowController] = [:]
    private(set) var connected = false
    private(set) var status = ""
    private(set) var apps: [RemoteAppSummary] = []

    init(target: String, name: String, deviceName: String, profile: String) {
        self.target = target
        self.name = name
        bridge = OpenUUBridge(deviceName: deviceName)
        _ = bridge.configureMesh(profile)
        let router = self.router
        let counters = self.counters
        let audio = self.audio
        bridge.onVideoFrame = { [weak self] packet in
            counters.receivedFrame()
            // 已创建的窗口直接进入解码队列；只在尺寸改变时调度主线程。
            if router.routeAndEnqueue(packet) {
                Task { @MainActor [weak self] in self?.syncWindow(packet) }
            }
        }
        bridge.onAudioFrame = { packet in audio.enqueue(packet) }
        router.onRequestKeyframe = { [weak bridge] id in bridge?.requestKeyframe(windowID: id) }
        bridge.onStatus = { [weak self] message in
            Task { @MainActor [weak self] in
                guard let self else { return }
                status = message
                if message.hasPrefix("connected to host:") {
                    connected = true
                    bridge.startRemoteSession(bundleID: MultiWindowCaptureManager.fullDesktopBundleID)
                } else if message.contains("disconnected") || message.hasPrefix("connect failed:") {
                    connected = false
                    closeWindows()
                }
            }
        }
        bridge.onControlEvent = { [weak self] event in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let apps = event.apps { self.apps = apps }
                if event.type == "cursor_update", let kind = event.kind {
                    for window in windows.values { window.applyCursor(kind: kind) }
                }
                if event.type == "link_quality" {
                    let link = SessionLink(tier: StreamNetworkTier(rawValue: event.link_mode ?? "wan_direct") ?? .wanDirect, transport: event.link_transport, rtt: event.rtt_ms ?? 0)
                    for window in windows.values { window.setSessionLink(link) }
                }
            }
        }
    }

    func connect(port: UInt16, code: String) -> Bool {
        bridge.setClientNoTrust(true)
        return bridge.connectClient(hostIP: target, port: port, pin: code)
    }

    func disconnect() {
        bridge.disconnect()
        connected = false
        closeWindows()
    }

    private func closeWindows() {
        for window in windows.values { window.closeProgrammatically() }
        windows.removeAll()
        audio.stop()
    }

    private func syncWindow(_ packet: EncodedVideoPacket) {
        guard connected else { return }
        let controller: ProxyWindowController
        if let existing = windows[packet.windowID] { controller = existing }
        else {
            controller = ProxyWindowController(bridge: bridge, renderer: router.renderer(for: packet.windowID), title: "HiLinka · \(name)")
            controller.onWindowClosedByUser = { [weak self] id in
                self?.bridge.stopRemoteSession(windowID: id)
                self?.router.suppress(windowID: id)
                self?.windows.removeValue(forKey: id)
            }
            windows[packet.windowID] = controller
        }
        controller.syncRemoteFrameSize(windowID: packet.windowID, width: packet.width, height: packet.height)
        controller.showWindow(nil)
        router.markWindowSynced(windowID: packet.windowID, width: packet.width, height: packet.height)
    }

    var snapshot: [String: Any] {
        ["target": target, "connected": connected, "status": status, "frames_received": counters.snapshot(),
         "open_windows": windows.count, "apps": apps.map { app in ["bundle_id": app.bundle_id, "name": app.name, "windows": app.windows.map { ["window_id": $0.window_id, "title": $0.title] }] }]
    }
}
