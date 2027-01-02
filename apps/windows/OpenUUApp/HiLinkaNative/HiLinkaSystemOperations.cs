using System.Diagnostics;
using System.IO;
namespace OpenUU.HiLinkaNative;

/// <summary>仅补齐 OpenUU 尚无的电源操作；任务管理器复用既有 Ctrl+Shift+Esc 输入通道，不创建另一套进程启动器。</summary>
internal static class HiLinkaSystemOperations
{
    internal static (string File, string[] Arguments) Plan(string operation) => operation switch
    {
        "restart" => (Path.Combine(Environment.SystemDirectory, "shutdown.exe"), new[] { "/r", "/t", "0" }),
        "shutdown" => (Path.Combine(Environment.SystemDirectory, "shutdown.exe"), new[] { "/s", "/t", "0" }),
        _ => throw new InvalidOperationException("不支持的电源操作。")
    };
    /// <summary>生产执行入口不用于自动化测试；只能接受固定枚举，不接受命令行或程序路径。</summary>
    internal static void Execute(string operation)
    {
        var plan = Plan(operation);
        var start = new ProcessStartInfo(plan.File) { UseShellExecute = false, CreateNoWindow = true };
        foreach (string argument in plan.Arguments) start.ArgumentList.Add(argument);
        using var process = Process.Start(start) ?? throw new InvalidOperationException("无法提交电源操作。");
        if(!process.WaitForExit(3000)){process.Kill();throw new InvalidOperationException("系统操作确认超时。");}
        if(process.ExitCode!=0)throw new InvalidOperationException("系统拒绝电源操作。");
    }
}
