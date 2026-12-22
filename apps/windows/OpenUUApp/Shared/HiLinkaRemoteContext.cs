using System.IO;

namespace OpenUU.Shared;

/// <summary>HiLinka 原生组件启动参数只包含文件路径，访问码通过当前用户私有命令文件传入。</summary>
internal static class HiLinkaRemoteContext
{
    public static string? ProfilePath { get; private set; }
    public static string? ConfigDirectory { get; private set; }
    public static string? DeviceName { get; private set; }
    public static bool IdentityOnly { get; private set; }
    private static bool _embedded;
    internal static bool Embedded => _embedded;
    public static bool Enabled => _embedded || ProfilePath != null || IdentityOnly;

    public static void InitializeEmbedded(string directory, string name)
    {
        _embedded = true;
        Prepare(["--hilinka-config-dir", directory, "--hilinka-device-name", name]);
    }

    public static void Prepare(string[] args)
    {
        ProfilePath = Argument(args, "--hilinka-profile");
        ConfigDirectory = Argument(args, "--hilinka-config-dir");
        DeviceName = Argument(args, "--hilinka-device-name");
        IdentityOnly = args.Contains("--hilinka-identity", StringComparer.OrdinalIgnoreCase);
        if (!Enabled) return;
        if (string.IsNullOrWhiteSpace(ConfigDirectory) || !Path.IsPathRooted(ConfigDirectory))
            throw new InvalidOperationException("Missing private HiLinka remote configuration directory.");
        Directory.CreateDirectory(ConfigDirectory);
        var cache = Path.Combine(ConfigDirectory, "cache");
        Directory.CreateDirectory(cache);
        OpenUUBridge.SetGlobalAppDirs(ConfigDirectory, cache);
        Environment.SetEnvironmentVariable("OPENUU_LOG_DIR", Path.Combine(ConfigDirectory, "logs"));
    }

    public static bool PrintIdentityIfRequested()
    {
        if (!IdentityOnly) return false;
        using var bridge = new OpenUUBridge(DeviceName, ConfigDirectory);
        Console.WriteLine(bridge.MeshIdentityJson() ?? throw new InvalidOperationException("Remote identity unavailable."));
        return true;
    }

    private static string? Argument(string[] args, string flag)
    {
        var index = Array.FindIndex(args, arg => string.Equals(arg, flag, StringComparison.OrdinalIgnoreCase));
        return index >= 0 && index + 1 < args.Length ? args[index + 1] : null;
    }
}
