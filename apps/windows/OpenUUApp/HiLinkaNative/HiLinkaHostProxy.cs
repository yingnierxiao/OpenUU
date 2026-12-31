using System.Diagnostics;
using System.IO;
using System.IO.Pipes;
using System.Security.Cryptography;
using System.Security.Principal;
using System.Text;
using System.Text.Json;

namespace OpenUU.HiLinkaNative;

/// <summary>主进程保留控制端和视频窗口，仅把被控职责交给同会话的 SYSTEM 助手。</summary>
internal sealed class HiLinkaHostProxy : IDisposable
{
    private readonly NamedPipeClientStream _pipe;
    private bool _disposed;

    /// <summary>既有设备身份经受保护本机管道导入服务私有目录，不改变设备配对身份。</summary>
    internal HiLinkaHostProxy(string directory, string name)
    {
        _pipe = new NamedPipeClientStream(".", "HiLinka.RemoteHost.v1." + Process.GetCurrentProcess().SessionId,
            PipeDirection.InOut, PipeOptions.Asynchronous, TokenImpersonationLevel.Impersonation);
        try
        {
            _pipe.Connect(2000);
            var owner = _pipe.GetAccessControl().GetOwner(typeof(SecurityIdentifier));
            if (owner == null || !owner.Equals(new SecurityIdentifier(WellKnownSidType.LocalSystemSid, null))) throw new UnauthorizedAccessException("被控服务身份不可信。");
            string identity = File.ReadAllText(Path.Combine(directory, "identity.json"), Encoding.UTF8);
            if (Encoding.UTF8.GetByteCount(identity) > 16_384) throw new InvalidOperationException("被控身份文件长度无效。");
            using var document = JsonDocument.Parse(identity);
            string key = document.RootElement.GetProperty("cert_pem").GetString() ?? "";
            using var user = WindowsIdentity.GetCurrent();
            string scope = Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(user.User!.Value + "|" + Path.GetFullPath(directory).ToUpperInvariant() + "|" + key)));
            Send(JsonSerializer.SerializeToElement(new { action = "open", scope, name, identity = document.RootElement }));
        }
        catch { _pipe.Dispose(); throw; }
    }

    /// <summary>一个请求对应一个有界响应，服务失败必须返回错误，不悄悄退回普通权限宿主。</summary>
    internal JsonElement Send(JsonElement input)
    {
        if (_disposed) throw new ObjectDisposedException(nameof(HiLinkaHostProxy));
        using var cancellation = new CancellationTokenSource(TimeSpan.FromSeconds(8));
        byte[] body = JsonSerializer.SerializeToUtf8Bytes(input);
        try
        {
            HiLinkaPipeProtocol.WriteFrame(_pipe, body, cancellation.Token).GetAwaiter().GetResult();
            byte[] response = HiLinkaPipeProtocol.ReadFrame(_pipe, 16_384, cancellation.Token).GetAwaiter().GetResult();
            using var document = JsonDocument.Parse(response);
            if (!document.RootElement.GetProperty("ok").GetBoolean()) throw new InvalidOperationException(document.RootElement.GetProperty("error").GetString() ?? "系统被控服务操作失败。");
            return document.RootElement.GetProperty("result").Clone();
        }
        catch { Dispose(); throw; }
        finally { Array.Clear(body); }
    }

    /// <summary>管道失败后由下一次有效配置重建，不复用已损坏的请求响应流。</summary>
    internal bool IsConnected => !_disposed && _pipe.IsConnected;

    /// <summary>关闭管道即撤销宿主会话，服务负责停止媒体与清零凭据。</summary>
    public void Dispose() { if (_disposed) return; _disposed = true; _pipe.Dispose(); }
}
