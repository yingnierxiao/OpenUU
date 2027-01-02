import AppKit

/// 可挂载到宿主内容视图的原生画面；窗口、工具栏和状态由 HiLinka 管理。
@MainActor
final class HiLinkaNativeSurface: NSView {
    let input: ProxyInteractiveView
    private let renderer: VideoDisplayRenderer
    private var remoteSize = CGSize(width: 960, height: 680)
    private var windowObserver: NSObjectProtocol?
    private var retired = false

    init(bridge: any ProxyInputSink, renderer: VideoDisplayRenderer, windowID: UInt32) {
        self.renderer = renderer
        input = ProxyInteractiveView(bridge: bridge, renderer: renderer)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.masksToBounds = true
        input.remoteWindowID = windowID
        input.isHoverBarSuppressed = true
        input.layer?.cornerRadius = 0
        addSubview(input)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func attach(to parent: NSView, rect: [String: Any]) throws {
        guard !retired else { throw failure("画面已释放") }
        if superview !== parent {
            removeFromSuperview()
            parent.addSubview(self, positioned: .above, relativeTo: nil)
        }
        try update(rect: rect)
    }

    func update(rect: [String: Any]) throws {
        guard let parent = superview,
              let x = rect["x"] as? Double, let y = rect["y"] as? Double,
              let width = rect["width"] as? Double, let height = rect["height"] as? Double,
              [x, y, width, height].allSatisfy({ $0.isFinite && $0 >= 0 && $0 <= 1 }),
              width > 0, height > 0, x + width <= 1.000001, y + height <= 1.000001 else { throw failure("无效的画面区域") }
        // WKWebView 的网页视口会避开标题栏安全区，原生 bounds 则仍包含该区域。
        // 比例必须映射到同一安全区域，避免画面遮住工具栏并造成输入坐标偏移。
        let viewport = parent.safeAreaRect
        let nativeX = viewport.minX + x * viewport.width
        let nativeY = y * viewport.height
        let nativeWidth = width * viewport.width
        let nativeHeight = height * viewport.height
        let top = viewport.minY + (parent.isFlipped ? nativeY : viewport.height - nativeY - nativeHeight)
        frame = NSRect(x: nativeX, y: top, width: nativeWidth, height: nativeHeight).intersection(viewport)
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    /// 仅记录几何信息，定位真实宿主与网页视口差异，不包含画面或身份数据。
    var geometryDiagnostics: [String: Any] {
        func rect(_ value: NSRect) -> [Double] { [value.minX,value.minY,value.width,value.height] }
        return ["surface_frame":rect(frame),"surface_in_window":rect(convert(bounds,to:nil)),
                "parent_class":superview.map { String(describing:type(of:$0)) } ?? "",
                "parent_viewport":rect(superview?.safeAreaRect ?? .zero),"parent_bounds":rect(superview?.bounds ?? .zero),"parent_frame":rect(superview?.frame ?? .zero),
                "parent_flipped":superview?.isFlipped ?? false,
                "parent_safe_top":superview?.safeAreaInsets.top ?? 0,
                "window_content_bounds":rect(window?.contentView?.bounds ?? .zero),
                "window_layout_rect":rect(window?.contentLayoutRect ?? .zero)]
    }

    /// 输入诊断只包含计数与焦点状态，不记录按键或文本内容。
    var inputDiagnostics: [String: Any] {
        ["focused": window?.firstResponder === input,
         "first_responder": window?.firstResponder.map { String(describing:type(of:$0)) } ?? "",
         "key_window":window?.isKeyWindow ?? false,"app_active":NSApp.isActive,
         "key_events":input.receivedKeyboardEvents,"text_commits":input.committedTextEvents]
    }

    func configure(_ settings: [String: Any]) {
        input.remoteInputEnabled = settings["view_only"] as? Bool != true
        input.remoteCursorVisible = settings["cursor"] as? Bool != false
        input.applyRemoteCursor(kind: "arrow")
    }

    func pointerAction(_ operation: String) throws { try input.embeddedPointerAction(operation) }

    func syncSize(width: UInt16, height: UInt16) {
        remoteSize = CGSize(width: max(1, Int(width) / 2), height: max(1, Int(height) / 2))
        input.remoteLogicalSize = remoteSize
        needsLayout = true
    }

    override func layout() {
        super.layout()
        // 在原生层保留等比留黑，输入使用相同的内容矩形，避免缩放后的坐标偏移。
        let scale = min(bounds.width / remoteSize.width, bounds.height / remoteSize.height)
        let size = CGSize(width: remoteSize.width * scale, height: remoteSize.height * scale)
        input.frame = NSRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
        input.needsLayout = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let observer = windowObserver { NotificationCenter.default.removeObserver(observer) }
        windowObserver = nil
        if let window {
            window.acceptsMouseMovedEvents = true
            windowObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.input.releaseAllTrackedInput() }
            }
        } else { input.releaseAllTrackedInput() }
    }

    func focus(_ focused: Bool) {
        if focused {
            window?.makeFirstResponder(input)
            renderer.refreshAfterWindowWake()
        } else { input.releaseAllTrackedInput() }
    }

    func detach() {
        input.releaseAllTrackedInput()
        removeFromSuperview()
    }

    func retire() {
        guard !retired else { return }
        retired = true
        detach()
        input.removeFromSuperview()
        renderer.retireEmbeddedSurface()
    }

    private func failure(_ message: String) -> NSError { NSError(domain: "HiLinkaRemoteSurface", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
}
