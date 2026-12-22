import AppKit

/// 独立应用专用入口；HiLinka 只加载动态库，不调用此函数。
@MainActor
public func runStandaloneOpenUUApplication() {
    do { try HiLinkaRemoteContext.prepare() } catch {
        FileHandle.standardError.write(Data("HiLinka remote startup failed\n".utf8))
        exit(1)
    }
    if HiLinkaRemoteContext.printIdentityIfRequested() { exit(0) }
    
    // Entry point: if launched as a lightweight `--dock-proxy` helper, run pure AppKit Dock icon mode;
    // otherwise run the main OpenUU application with deterministic AppKit window & menu-bar lifecycle.
    if !DockProxyRunner.runIfRequested() {
        OpenUUApplicationRunner.runMain()
    }
}
