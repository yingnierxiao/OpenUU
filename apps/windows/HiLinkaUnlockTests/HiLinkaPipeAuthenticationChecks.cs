using System.Diagnostics;
using System.IO.Pipes;
using System.Security.Principal;
using OpenUU.HiLinkaNative;

/// <summary>以真实命名管道覆盖客户端延迟首包，以及身份和会话拒绝边界；不读取或提交系统密码。</summary>
internal static class HiLinkaPipeAuthenticationChecks
{
    internal static async Task Run()
    {
        using var identity = WindowsIdentity.GetCurrent();
        string owner = identity.User!.Value;
        int session = Process.GetCurrentProcess().SessionId;
        await Verify(session, peer => peer.User?.Value == owner, true);
        await Verify(session, _ => false, false);
        await Verify(session + 1000, _ => true, false);
        Console.WriteLine("PASS: delayed first-frame pipe authentication preserves caller and session checks");
    }

    /// <summary>让服务器先等待客户端首包，避免立即发送掩盖读取前模拟的竞态。</summary>
    private static async Task Verify(int session, Func<WindowsIdentity, bool> authorize, bool expected)
    {
        string name = "HiLinka.PipeAuthentication." + Guid.NewGuid().ToString("N");
        using var server = new NamedPipeServerStream(name, PipeDirection.InOut, 1, PipeTransmissionMode.Byte, PipeOptions.Asynchronous);
        using var client = new NamedPipeClientStream(".", name, PipeDirection.InOut, PipeOptions.Asynchronous, TokenImpersonationLevel.Impersonation);
        using var stop = new CancellationTokenSource(TimeSpan.FromSeconds(5));
        var serving = Task.Run(async () =>
        {
            await server.WaitForConnectionAsync(stop.Token);
            return await HiLinkaPipeProtocol.ReadAuthenticatedFrame(server, 32, session, authorize, stop.Token);
        });
        await client.ConnectAsync(stop.Token);
        await Task.Delay(150, stop.Token);
        if (serving.IsFaulted) await serving;
        await HiLinkaPipeProtocol.WriteFrame(client, new byte[] { 1, 2, 3 }, stop.Token);
        byte[]? frame = await serving;
        if ((frame != null) != expected || frame != null && !frame.SequenceEqual(new byte[] { 1, 2, 3 }))
            throw new InvalidOperationException("命名管道身份校验结果错误");
    }
}
