import AppKit
import Foundation

/// 固定系统命令计划与执行分离；自动测试只校验计划，绝不执行重启、关机。
@MainActor
enum HiLinkaSystemOperations {
    static func plan(_ action: String) throws -> (String, [String]) {
        switch action {
        case "restart": return ("/usr/bin/osascript", ["-e", "tell application \"System Events\" to restart"])
        case "shutdown": return ("/usr/bin/osascript", ["-e", "tell application \"System Events\" to shut down"])
        case "task_manager": return ("/usr/bin/open", ["-a", "Activity Monitor"])
        default: throw NSError(domain: "HiLinkaSystemOperations", code: 1)
        }
    }
    static func execute(_ action: String) async throws {
        let (file, args) = try plan(action)
        let process = Process(); process.executableURL = URL(fileURLWithPath: file); process.arguments = args
        process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            process.terminationHandler = { child in
                if child.terminationStatus == 0 { continuation.resume() }
                else { continuation.resume(throwing: NSError(domain: "HiLinkaSystemOperations", code: Int(child.terminationStatus))) }
            }
            do { try process.run() }
            catch { process.terminationHandler = nil; continuation.resume(throwing: error); return }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(5))
                if process.isRunning { process.terminate() }
            }
        }
    }
}
