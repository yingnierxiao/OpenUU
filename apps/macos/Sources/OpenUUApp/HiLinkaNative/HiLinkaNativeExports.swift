import Foundation

/// 所有入口由 HiLinka 主线程调用；返回的字符串使用配套 free 释放。
@MainActor
@_cdecl("hilinka_desktop_create")
public func hilinkaDesktopCreate(_ directory: UnsafePointer<CChar>?, _ name: UnsafePointer<CChar>?) -> UnsafeMutableRawPointer? {
    guard Thread.isMainThread, let directory, let name else { return nil }
    guard let session = try? HiLinkaNativeDesktopSession(directory: String(cString: directory), name: String(cString: name)) else { return nil }
    return Unmanaged.passRetained(session).toOpaque()
}

@MainActor
@_cdecl("hilinka_desktop_action")
public func hilinkaDesktopAction(_ handle: UnsafeMutableRawPointer?, _ request: UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar>? {
    guard Thread.isMainThread, let handle, let request else { return nil }
    let session = Unmanaged<HiLinkaNativeDesktopSession>.fromOpaque(handle).takeUnretainedValue()
    let result: [String: Any]
    do {
        let data = Data(String(cString: request).utf8)
        guard data.count <= 262_144, let command = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return strdup("{\"ok\":false,\"error\":\"Invalid native request\"}") }
        result = ["ok": true, "result": try session.action(command)]
    } catch { result = ["ok": false, "error": error.localizedDescription] }
    guard let data = try? JSONSerialization.data(withJSONObject: result), let json = String(data: data, encoding: .utf8) else { return nil }
    return strdup(json)
}

@_cdecl("hilinka_desktop_free_string")
public func hilinkaDesktopFreeString(_ pointer: UnsafeMutablePointer<CChar>?) { free(pointer) }

@MainActor
@_cdecl("hilinka_desktop_destroy")
public func hilinkaDesktopDestroy(_ handle: UnsafeMutableRawPointer?) {
    guard Thread.isMainThread, let handle else { return }
    let session = Unmanaged<HiLinkaNativeDesktopSession>.fromOpaque(handle).takeRetainedValue()
    session.shutdown()
}
