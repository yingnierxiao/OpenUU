import AppKit
import Foundation

/// 每个设备连接共享传输，各远端窗口只持有解码器和可挂载表面。
@MainActor
final class HiLinkaNativeViewer {
    let bridge: OpenUUBridge
    let target: String
    let sessionID = UUID().uuidString.lowercased()
    private let name: String
    private let router = FastVideoRouter()
    private let counters = HiLinkaVideoCounters()
    private let audio = AudioStreamPlayer()
    private let generation = HostCaptureGeneration()
    private var surfaces: [UInt32: HiLinkaNativeSurface] = [:]
    private var sizes: [UInt32: (UInt16, UInt16)] = [:]
    private var closed: Set<UInt32> = []
    private var topology: [UInt32: WindowTopologyItem] = [:]
    private var stopped = false
    private var leaseExpires: Double = 0
    private(set) var connected = false
    private(set) var status = ""
    private var captureError = ""
    private lazy var controls = HiLinkaViewerControls(bridge: bridge, audio: audio, name: name, valid: { [weak self] in self?.connected == true && self?.stopped == false && Date().timeIntervalSince1970 < (self?.leaseExpires ?? 0) })
    private(set) var apps: [RemoteAppSummary] = []

    init(target: String, name: String, deviceName: String, profile: String) {
        self.target = target
        self.name = name
        bridge = OpenUUBridge(deviceName: deviceName)
        _ = configureAuthorization(profile)
        let router = self.router
        let counters = self.counters
        let audio = self.audio
        let generation = self.generation
        let epoch = generation.current
        bridge.onVideoFrame = { [weak self] packet in
            generation.sendIfCurrent(epoch) {
                counters.receivedFrame()
                if router.routeAndEnqueue(packet) {
                    Task { @MainActor [weak self] in self?.syncWindow(packet) }
                }
            }
        }
        bridge.onAudioFrame = { packet in generation.sendIfCurrent(epoch) { audio.enqueue(packet) } }
        router.onRequestKeyframe = { [weak bridge] id in bridge?.requestKeyframe(windowID: id) }
        bridge.onStatus = { [weak self] message in
            Task { @MainActor [weak self] in
                guard let self, !stopped else { return }
                status = message
                if message.hasPrefix("connected to host:") {
                    connected = true
                    controls.sendQuality()
                    bridge.requestAppList()
                    bridge.startRemoteSession(bundleID: MultiWindowCaptureManager.fullDesktopBundleID)
                } else if message.contains("disconnected") || message.hasPrefix("connect failed:") {
                    disconnect()
                }
            }
        }
        bridge.onControlEvent = { [weak self] event in
            Task { @MainActor [weak self] in
                guard let self, !stopped else { return }
                controls.receive(event)
                if let apps = event.apps { self.apps = apps }
                if event.type == "window_topology", let items = event.windows {
                    let current = Set(items.map(\.window_id))
                    for id in Array(topology.keys) where !current.contains(id) { closeWindow(id, localClose:false) }
                    for item in items where topology[item.window_id] == nil && !closed.contains(item.window_id) { router.unsuppress(windowID:item.window_id) }
                    topology = Dictionary(items.map { ($0.window_id, $0) }, uniquingKeysWith: { _, latest in latest })
                }
                if event.type == "desktop_state", let json = event.desktop_json,
                   let data = json.data(using: .utf8),
                   let state = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let error = state["capture_error"] as? String {
                    captureError = error
                }
                if event.type == "cursor" || event.type == "cursor_update", let kind = event.kind {
                    for surface in surfaces.values { surface.input.applyRemoteCursor(kind: kind) }
                }
                if event.type == "link_quality" {
                    let link = SessionLink(tier: StreamNetworkTier(rawValue: event.link_mode ?? "wan_direct") ?? .wanDirect, transport: event.link_transport, rtt: event.rtt_ms ?? 0)
                    for surface in surfaces.values { surface.input.setSessionLink(link) }
                }
            }
        }
    }

    func configureAuthorization(_ profile: String) -> Bool {
        guard let data=profile.data(using:.utf8), let value=try? JSONSerialization.jsonObject(with:data) as? [String:Any], let expiry=value["lease_expires_at"] as? NSNumber else {leaseExpires=0;return false}
        leaseExpires=expiry.doubleValue
        return bridge.configureMesh(profile)
    }

    func connect(port: UInt16, code: String) -> Bool {
        bridge.setClientNoTrust(true)
        return bridge.connectClient(hostIP: target, port: port, pin: code)
    }

    func disconnect() {
        guard !stopped else { return }
        controls.stop()
        stopped = true
        generation.advance()
        connected = false
        for surface in surfaces.values { surface.retire() }
        surfaces.removeAll()
        sizes.removeAll()
        topology.removeAll()
        router.clear()
        audio.stop()
        bridge.disconnect()
    }

    func startApp(bundleID: String, windowID: UInt32) throws {
        guard connected, !stopped,
              bundleID == MultiWindowCaptureManager.fullDesktopBundleID || apps.contains(where: { $0.bundle_id == bundleID }) else { throw failure("无效的远端应用") }
        let ids = bundleID == MultiWindowCaptureManager.fullDesktopBundleID
            ? [MultiWindowCaptureManager.fullDesktopWindowID]
            : apps.first(where: { $0.bundle_id == bundleID })?.windows.map(\.window_id) ?? []
        for id in ids { closed.remove(id); router.unsuppress(windowID:id) }
        bridge.startRemoteSession(bundleID:bundleID,windowID:windowID)
    }

    func closeWindow(_ id: UInt32, localClose: Bool = true) {
        if localClose { closed.insert(id); if id == MultiWindowCaptureManager.fullDesktopWindowID { controls.endDesktop() } }
        let renderer = router.renderer(for: id)
        router.suppress(windowID: id)
        if let surface = surfaces.removeValue(forKey: id) { surface.retire() }
        else { renderer.retireEmbeddedSurface() }
        sizes.removeValue(forKey: id)
        if localClose { bridge.stopRemoteSession(windowID: id) }
    }

    func surface(windowID: UInt32, parent: NSView?, command: [String: Any]) throws -> [String: Any] {
        guard connected, !stopped, !closed.contains(windowID), let size = sizes[windowID] else { throw failure("远控窗口已关闭") }
        if command["action"] as? String == "pointer" {
            guard !controls.viewOnly, let surface = surfaces[windowID] else { throw failure("画面未就绪或处于仅观看模式") }
            try surface.pointerAction(command["operation"] as? String ?? "")
            return [:]
        }
        switch command["action"] as? String {
        case "attach":
            guard let parent else { throw failure("缺少宿主视图") }
            let surface: HiLinkaNativeSurface
            if let existing = surfaces[windowID] { surface = existing }
            else {
                surface = HiLinkaNativeSurface(bridge: bridge, renderer: router.renderer(for: windowID), windowID: windowID)
                surfaces[windowID] = surface
                surface.syncSize(width: size.0, height: size.1)
                surface.configure(controls.settings)
            }
            try surface.attach(to: parent, rect: command)
        case "resize": try surfaces[windowID]?.update(rect: command)
        case "focus": surfaces[windowID]?.focus(command["focused"] as? Bool == true)
        case "detach": surfaces[windowID]?.detach()
        default: throw failure("不支持的画面操作")
        }
        return surfaces[windowID]?.geometryDiagnostics ?? [:]
    }

    func viewerAction(_ input: [String: Any]) throws {
        guard connected, !stopped else { throw failure("远控会话已结束") }
        switch input["action"] as? String {
        case "viewer_settings":
            defer { for surface in surfaces.values { surface.configure(controls.settings) } }
            do { try controls.apply(input["settings"] as? [String: Any] ?? [:]) }
            catch { if controls.viewOnly { disconnect() }; throw error }
        case "desktop_control": try controls.desktopAction(input["operation"] as? String ?? "", enabled: input["enabled"] as? Bool == true)
        case "local_control": try controls.localAction(input["operation"] as? String ?? "")
        case "system_operation": try controls.systemAction(input["operation"] as? String ?? "")
        case "input_text":
            guard !controls.viewOnly, let id = input["window_id"] as? UInt32, sizes[id] != nil, let text = input["text"] as? String, text.utf8.count <= 4096 else { throw failure("没有有效的输入目标") }
            bridge.sendTextCommit(windowID: id, text: text)
        default: throw failure("不支持的主控操作")
        }
    }

    private func syncWindow(_ packet: EncodedVideoPacket) {
        guard connected, !stopped, !closed.contains(packet.windowID) else { return }
        sizes[packet.windowID] = (packet.width, packet.height)
        surfaces[packet.windowID]?.syncSize(width: packet.width, height: packet.height)
        router.markWindowSynced(windowID: packet.windowID, width: packet.width, height: packet.height)
    }

    var snapshot: [String: Any] {
        ["target": target, "session_id": sessionID, "name": name, "connected": connected, "status": status, "error": captureError,
         "settings": controls.settings, "desktop": controls.publicDesktop, "viewer_capabilities": ["local_controls": true, "local_operations": ["files", "display"]], "frames_received": counters.snapshot(), "open_windows": sizes.count,
         "windows": sizes.sorted(by: { $0.key < $1.key }).map { id, size in ["window_id": id, "title": topology[id]?.title ?? name, "parent_window_id": topology[id]?.parent_window_id ?? 0, "kind": topology[id]?.kind ?? 0, "width": Int(size.0), "height": Int(size.1), "attached": surfaces[id]?.superview != nil,"input":surfaces[id]?.inputDiagnostics ?? [:]] as [String: Any] },
         "apps": apps.map { app in ["bundle_id": app.bundle_id, "name": app.name, "windows": app.windows.map { ["window_id": $0.window_id, "title": $0.title] }] }]
    }
    private func failure(_ message: String) -> NSError { NSError(domain: "HiLinkaRemote", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
}
