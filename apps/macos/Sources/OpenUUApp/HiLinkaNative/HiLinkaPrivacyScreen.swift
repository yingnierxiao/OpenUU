import AppKit

/// 本机隐私遮罩保留可见提示和本机退出按钮，永不阻止用户结束远控。
@MainActor
final class HiLinkaPrivacyScreen: NSObject {
    private var windows: [NSWindow] = []
    var onExit: (() -> Void)?
    var windowIDs: [CGWindowID] { windows.map { CGWindowID($0.windowNumber) } }

    /// 先创建但不显示，供录屏过滤器确认排除后再覆盖本机显示器。
    func prepare() {
        close()
        for screen in NSScreen.screens {
            let window = NSWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.backgroundColor = .black; window.isOpaque = true
            window.level = .screenSaver; window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            window.isReleasedWhenClosed = false
            let text = NSTextField(labelWithString: "HiLinka 远程控制中 · 隐私屏已开启")
            text.textColor = .white; text.font = .systemFont(ofSize: 22)
            let exit = NSButton(title: "关闭隐私屏", target: self, action: #selector(exitPrivacy))
            let stack = NSStackView(views: [text, exit]); stack.orientation = .vertical; stack.spacing = 24
            stack.translatesAutoresizingMaskIntoConstraints = false
            window.contentView?.addSubview(stack)
            if let content = window.contentView { NSLayoutConstraint.activate([stack.centerXAnchor.constraint(equalTo: content.centerXAnchor), stack.centerYAnchor.constraint(equalTo: content.centerYAnchor)]) }
            window.alphaValue = 0.001; window.orderFrontRegardless(); windows.append(window)
        }
    }
    /// 排除成功后才显示；任一显示器变化由主会话关闭遮罩并要求重开。
    func show() { for window in windows { window.alphaValue = 1; window.orderFrontRegardless() } }
    /// 断连和授权到期同步移除所有遮罩。
    func close() { for window in windows { window.close() }; windows.removeAll() }
    /// 本机用户可随时直接退出隐私模式。
    @objc private func exitPrivacy() { onExit?() }
}
