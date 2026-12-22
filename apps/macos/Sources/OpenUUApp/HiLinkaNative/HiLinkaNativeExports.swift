import Foundation
import AppKit

@MainActor private var nativeInitializationError = ""

/// 所有入口由 HiLinka 主线程调用；返回的字符串使用配套 free 释放。
@MainActor
@_cdecl("hilinka_desktop_create")
public func hilinkaDesktopCreate(_ directory: UnsafePointer<CChar>?, _ name: UnsafePointer<CChar>?) -> UnsafeMutableRawPointer? {
    nativeInitializationError = ""
    guard Thread.isMainThread, let directory, let name else {
        nativeInitializationError = "原生远控必须从主线程传入有效目录和设备名称"
        return nil
    }
    do {
        let session = try HiLinkaNativeDesktopSession(directory: String(cString: directory), name: String(cString: name))
        return Unmanaged.passRetained(session).toOpaque()
    } catch {
        nativeInitializationError = error.localizedDescription
        return nil
    }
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

/// 初始化失败也保留具体原因，返回字符串沿用统一释放接口。
@MainActor
@_cdecl("hilinka_desktop_last_error")
public func hilinkaDesktopLastError() -> UnsafeMutablePointer<CChar>? {
    strdup(nativeInitializationError)
}

/// 宿主指针只能来自 Rust 获取的原生视图，不能通过网页传入。
@MainActor
@_cdecl("hilinka_desktop_surface")
public func hilinkaDesktopSurface(_ handle: UnsafeMutableRawPointer?, _ parent: UnsafeMutableRawPointer?, _ request: UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar>? {
    guard Thread.isMainThread, let handle, let request else { return nil }
    do {
        let data = Data(String(cString: request).utf8)
        guard data.count <= 16384, let command = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return strdup("{\"ok\":false,\"error\":\"Invalid surface request\"}") }
        let session = Unmanaged<HiLinkaNativeDesktopSession>.fromOpaque(handle).takeUnretainedValue()
        let view = parent.map { Unmanaged<NSView>.fromOpaque($0).takeUnretainedValue() }
        let geometry = try session.surface(parent: view, command: command)
        let responseData = try JSONSerialization.data(withJSONObject:["ok":true,"result":geometry])
        return String(data:responseData,encoding:.utf8).flatMap { strdup($0) }
    } catch {
        let result: [String: Any] = ["ok": false, "error": error.localizedDescription]
        guard let data = try? JSONSerialization.data(withJSONObject: result), let json = String(data: data, encoding: .utf8) else { return nil }
        return strdup(json)
    }
}
