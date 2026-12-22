import COpenUUCore
import Foundation

/// HiLinka 原生组件的启动约定；进程参数只带路径，不携带访问码。
enum HiLinkaRemoteContext {
    static func argument(_ flag: String) -> String? {
        let args = CommandLine.arguments
        guard let index = args.firstIndex(of: flag), index + 1 < args.count else { return nil }
        return args[index + 1]
    }
    static var profileURL: URL? { argument("--hilinka-profile").map { URL(fileURLWithPath: $0) } }
    private static let embeddedDirectory = HiLinkaEmbeddedDirectory()
    static var enabled: Bool { embeddedDirectory.get() != nil || profileURL != nil || CommandLine.arguments.contains("--hilinka-identity") }
    static var configDirectory: URL? { embeddedDirectory.get() ?? argument("--hilinka-config-dir").map { URL(fileURLWithPath: $0) } }

    static func prepareEmbedded(directory: String) throws {
        embeddedDirectory.set(URL(fileURLWithPath: directory))
        try prepare()
    }

    static func prepare() throws {
        guard enabled else { return }
        guard let directory = configDirectory, directory.path.hasPrefix("/") else {
            throw NSError(domain: "HiLinkaRemote", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing private remote configuration directory"])
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let cache = directory.appendingPathComponent("cache")
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let configured = directory.path.withCString { config in cache.path.withCString { openuu_set_app_dirs(config, $0) } }
        guard configured == 0 else { throw NSError(domain: "HiLinkaRemote", code: 2) }
        setenv("OPENUU_LOG_DIR", directory.appendingPathComponent("logs").path, 1)
    }

    static func printIdentityIfRequested() -> Bool {
        guard CommandLine.arguments.contains("--hilinka-identity") else { return false }
        let bridge = OpenUUBridge(deviceName: argument("--hilinka-device-name") ?? Host.current().localizedName ?? "Mac")
        guard let json = bridge.meshIdentityJSON(), let data = (json + "\n").data(using: .utf8) else { return false }
        FileHandle.standardOutput.write(data)
        return true
    }
}
