using System.IO;
using System.Security.AccessControl;
using System.Security.Principal;
using OpenUU.Service;
using OpenUU.Shared;

namespace OpenUU.HiLinkaNative;

/// <summary>正式助手的服务入口复用既有 SCM 监督逻辑，名称与原 OpenUU 服务完全隔离。</summary>
internal static class HiLinkaHostServiceEntry
{
    /// <summary>安装由管理员安装器执行，运行角色必须具有 SYSTEM 身份。</summary>
    internal static int Run(string mode)
    {
        HiLinkaServiceMode.Enabled = true;
        switch (mode)
        {
            case "install":
                string exe = Environment.ProcessPath ?? throw new InvalidOperationException("助手路径缺失。");
                // 不接受任意来源的服务 DLL；二进制必须位于同一受保护安装树。
                string sdk = Path.GetDirectoryName(typeof(HiLinkaHostServiceEntry).Assembly.Location)!;
                string expected = Path.GetFullPath(Path.Combine(sdk, "..", "hilinka-helper", "hilinka-helper.exe"));
                if (!string.Equals(exe, expected, StringComparison.OrdinalIgnoreCase)) return 5;
                string installRoot = Path.GetFullPath(Path.Combine(sdk, "..", ".."));
                if (!WindowsServiceManager.EnsureProtectedServiceInstallDirectory(Path.Combine(installRoot, "HiLinka.exe"), out _)) return 5;
                VerifyInstallLocation(installRoot);
                return WindowsServiceManager.InstallOrUpdateAndStart(exe, null, out _) ? 0 : 1;
            case "stop": return WindowsServiceManager.StopService(10_000, out _) ? 0 : 1;
            case "uninstall": return WindowsServiceManager.UninstallService(out _) ? 0 : 1;
            case "service":
                if (!Win32Interop.IsCurrentProcessSystem()) return 5;
                return OpenUUWindowsService.RunServiceDispatcher();
            case "worker": return HiLinkaHostServiceWorker.Run();
            default: return 87;
        }
    }

    /// <summary>服务路径的祖先也必须可信，不能只保护末级目录却允许普通用户移动其父目录。</summary>
    private static void VerifyInstallLocation(string root)
    {
        var trusted = new HashSet<string>(StringComparer.OrdinalIgnoreCase) {
            "S-1-5-18", "S-1-5-32-544",
            "S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464" // Windows TrustedInstaller。
        };
        for (DirectoryInfo? directory = new(root); directory != null; directory = directory.Parent)
        {
            if ((directory.Attributes & FileAttributes.ReparsePoint) != 0) throw new UnauthorizedAccessException("服务安装路径不能包含链接。");
            var security = directory.GetAccessControl();
            if (security.GetOwner(typeof(SecurityIdentifier)) is not SecurityIdentifier owner || !trusted.Contains(owner.Value))
                throw new UnauthorizedAccessException("服务安装路径祖先必须由系统或管理员组拥有，请使用 Program Files。");
            foreach (FileSystemAccessRule rule in security.GetAccessRules(true, true, typeof(SecurityIdentifier)))
            {
                const FileSystemRights replace = FileSystemRights.Delete | FileSystemRights.DeleteSubdirectoriesAndFiles | FileSystemRights.ChangePermissions | FileSystemRights.TakeOwnership;
                if (rule.AccessControlType == AccessControlType.Allow && (rule.PropagationFlags & PropagationFlags.InheritOnly) == 0 &&
                    (rule.FileSystemRights & replace) != 0 && !trusted.Contains(((SecurityIdentifier)rule.IdentityReference).Value))
                    throw new UnauthorizedAccessException("服务安装路径可被普通用户替换，请使用 Program Files。");
            }
        }
        // 安装树中的库、依赖和子目录不能通过链接引用树外可写文件。
        var pending = new Stack<string>(); pending.Push(root);
        while (pending.TryPop(out string? directory))
            foreach (string entry in Directory.EnumerateFileSystemEntries(directory))
            {
                var attributes = File.GetAttributes(entry);
                if ((attributes & FileAttributes.ReparsePoint) != 0) throw new UnauthorizedAccessException("服务安装文件不能是链接。");
                if ((attributes & FileAttributes.Directory) != 0) pending.Push(entry);
            }
    }

}
