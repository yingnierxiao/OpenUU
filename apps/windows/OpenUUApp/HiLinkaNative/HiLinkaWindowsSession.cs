using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Security.Principal;

namespace OpenUU.HiLinkaNative;

/// <summary>读取当前交互会话的锁屏和账户信息；无法确认时保持未知，绝不把 UAC 当作锁屏。</summary>
internal static class HiLinkaWindowsSession
{
    [DllImport("wtsapi32.dll", SetLastError = true)]
    private static extern bool WTSQuerySessionInformationW(nint server, int session, int info, out nint data, out int size);
    [DllImport("wtsapi32.dll")]
    private static extern void WTSFreeMemory(nint data);
    [DllImport("wtsapi32.dll", SetLastError = true)]
    private static extern bool WTSQueryUserToken(uint session, out nint token);
    [DllImport("kernel32.dll")]
    private static extern bool CloseHandle(nint handle);

    /// <summary>WTSINFOEX_LEVEL1 在 DWORD Level 后按八字节对齐，SessionFlags 为 0 锁定、1 解锁。</summary>
    internal static bool? Locked()
    {
        if (!WTSQuerySessionInformationW(0, Process.GetCurrentProcess().SessionId, 25, out var data, out int size)) return null;
        try
        {
            if (size < 20 || Marshal.ReadInt32(data) != 1) return null;
            if (Marshal.ReadInt32(data, 8) != Process.GetCurrentProcess().SessionId) return null;
            return Marshal.ReadInt32(data, 16) switch { 0 => true, 1 => false, _ => null };
        }
        finally { WTSFreeMemory(data); }
    }

    /// <summary>账户取自交互用户令牌，不使用服务进程的 SYSTEM 身份。</summary>
    internal static (string Sid, string Name) User()
    {
        if (!WTSQueryUserToken((uint)Process.GetCurrentProcess().SessionId, out var token))
            throw new InvalidOperationException("无法确认当前交互会话用户。");
        try
        {
            using var identity = new WindowsIdentity(token);
            return (identity.User?.Value ?? throw new InvalidOperationException("交互用户标识缺失。"), identity.Name);
        }
        finally { CloseHandle(token); }
    }
}
