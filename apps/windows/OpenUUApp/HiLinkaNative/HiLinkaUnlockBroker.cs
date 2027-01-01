using System.Diagnostics;
using System.IO;
using System.IO.Pipes;
using System.Security.AccessControl;
using System.Security.Principal;
using System.Text;
using System.Text.Json;
using System.Security.Cryptography;
using Microsoft.Win32;
using OpenUU.Shared;

namespace OpenUU.HiLinkaNative;

/// <summary>仅向同会话的 SYSTEM 凭据提供程序交付一次凭据；主机不持久化系统密码。</summary>
internal sealed class HiLinkaUnlockBroker : IDisposable
{
    internal const string ProviderId = "{AD00B7B7-62FC-42CD-B411-ED5B7D5539B2}";
    private readonly object _gate = new();
    private readonly CancellationTokenSource _stop = new();
    private readonly EventWaitHandle _changed;
    private readonly Task _server;
    private string _nonce = "", _sid = "", _name = "";
    private char[]? _password;
    private long _deadline;
    private bool _consumed, _probed;
    private string _failure = "";

    /// <summary>凭据通道仅允许 SYSTEM，且命名空间隔离到当前交互会话。</summary>
    internal HiLinkaUnlockBroker()
    {
        _changed = HiLinkaUnlockEvent.Create();
        _server = Task.Run(ServerLoop);
    }

    /// <summary>安装注册和 DLL 必须同时存在，未安装时向移动端明确报告不支持。</summary>
    internal static bool Installed()
    {
        using var provider = Registry.LocalMachine.OpenSubKey(@"SOFTWARE\Microsoft\Windows\CurrentVersion\Authentication\Credential Providers\" + ProviderId);
        using var registration = Registry.LocalMachine.OpenSubKey(@"SOFTWARE\Classes\CLSID\" + ProviderId + @"\InprocServer32");
        string root = Path.GetDirectoryName(typeof(HiLinkaUnlockBroker).Assembly.Location)!;
        try
        {
            using var record = JsonDocument.Parse(File.ReadAllText(Path.Combine(root, "credential-provider.json"), Encoding.UTF8));
            string name = record.RootElement.GetProperty("library").GetString() ?? "";
            if (Path.GetFileName(name) != name || !name.StartsWith("hilinka_credential_provider-", StringComparison.Ordinal) || !name.EndsWith(".dll", StringComparison.Ordinal)) return false;
            string expected = Path.Combine(root, name);
            return provider != null && registration?.GetValue(null) is string path && string.Equals(Path.GetFullPath(path), expected, StringComparison.OrdinalIgnoreCase) &&
                File.Exists(expected) && string.Equals(Convert.ToHexString(SHA256.HashData(File.ReadAllBytes(expected))), record.RootElement.GetProperty("sha256").GetString(), StringComparison.OrdinalIgnoreCase);
        }
        catch (Exception error) when (error is IOException or JsonException or KeyNotFoundException or UnauthorizedAccessException) { return false; }
    }

    /// <summary>一次验证只允许一次提交，过期、断连和账户变化均清除尚未消费的密码。</summary>
    internal void Submit(string sid, string name, string password)
    {
        lock (_gate)
        {
            ClearCore(); _sid = sid; _name = name; _password = password.ToCharArray();
            _nonce = Guid.NewGuid().ToString("N"); _deadline = Environment.TickCount64 + 15_000;
            _changed.Set();
            Trace("queued");
        }
    }

    /// <summary>调用端根据 WTS 状态确认成功；认证失败和超时都不自动重试。</summary>
    internal string Failure
    {
        get
        {
            lock (_gate)
            {
                if (_server.IsFaulted) return "系统凭据通道异常，请检查远控服务日志";
                if (_failure.Length > 0) return _failure;
                if (_nonce.Length == 0 || Environment.TickCount64 < _deadline) return "";
                return !_probed ? "Windows 凭据组件未响应，请检查系统登录组件" :
                    !_consumed ? "Windows 凭据组件未取用授权，请检查系统登录组件" :
                    "Windows 尚未确认登录结果，请检查系统登录日志";
            }
        }
    }

    /// <summary>生命周期结束时清零缓冲并撤销交付能力。</summary>
    internal void Clear() { lock (_gate) { if (_nonce.Length == 0 && _password == null && _failure.Length == 0) return; ClearCore(); _changed.Set(); } }

    /// <summary>敏感缓冲只在服务内存中存活到单次消费或撤销。</summary>
    private void ClearCore()
    {
        if (_password != null) Array.Clear(_password);
        _password = null; _nonce = ""; _sid = ""; _name = ""; _deadline = 0; _consumed = false; _probed = false; _failure = "";
    }

    /// <summary>管道只接受 SYSTEM 本机会话，禁止网络身份连接。</summary>
    private async Task ServerLoop()
    {
        var acl = new PipeSecurity();
        acl.SetOwner(new SecurityIdentifier(WellKnownSidType.LocalSystemSid, null));
        acl.AddAccessRule(new PipeAccessRule(new SecurityIdentifier(WellKnownSidType.NetworkSid, null), PipeAccessRights.FullControl, AccessControlType.Deny));
        acl.AddAccessRule(new PipeAccessRule(new SecurityIdentifier(WellKnownSidType.LocalSystemSid, null), PipeAccessRights.FullControl, AccessControlType.Allow));
        while (!_stop.IsCancellationRequested)
        {
            using var pipe = NamedPipeServerStreamAcl.Create("HiLinka.Unlock.v1." + Process.GetCurrentProcess().SessionId, PipeDirection.InOut, 1,
                PipeTransmissionMode.Byte, PipeOptions.Asynchronous | PipeOptions.FirstPipeInstance, 4096, 4096, acl);
            try
            {
                await pipe.WaitForConnectionAsync(_stop.Token);
                bool system = false;
                pipe.RunAsClient(() => { using var identity = WindowsIdentity.GetCurrent(); system = identity.IsSystem; });
                if (!system || !HiLinkaPipeProtocol.ClientInSession(pipe, Process.GetCurrentProcess().SessionId)) continue;
                using var expiry = CancellationTokenSource.CreateLinkedTokenSource(_stop.Token); expiry.CancelAfter(3000);
                var command = await HiLinkaPipeProtocol.ReadFrame(pipe, 1024, expiry.Token);
                byte[] response = BuildResponse(command);
                try { await HiLinkaPipeProtocol.WriteFrame(pipe, response, expiry.Token); }
                finally { Array.Clear(response); }
            }
            catch (OperationCanceledException) when (_stop.IsCancellationRequested) { break; }
            catch (Exception error) when (error is IOException or OperationCanceledException or ArgumentException or InvalidOperationException)
            { Trace("pipe_failed", error.HResult); }
        }
    }

    /// <summary>组装交付响应时即建立清零作用域，编码和复制异常也不能遗留密码缓冲。</summary>
    private byte[] BuildResponse(byte[] command)
    {
        using var input = new BinaryReader(new MemoryStream(command), Encoding.UTF8);
        using var output = new MemoryStream();
        try
        {
        using (var writer = new BinaryWriter(output, Encoding.UTF8, true))
        {
            lock (_gate)
            {
                int operation = input.ReadInt32();
                string nonce = operation == 1 ? "" : HiLinkaPipeProtocol.ReadString(input, 64);
                bool ready = _password != null && !_consumed && Environment.TickCount64 < _deadline && HiLinkaWindowsSession.Locked() == true && HiLinkaWindowsSession.User().Sid == _sid;
                if (operation == 1)
                {
                    writer.Write(ready ? 1 : 0);
                    if (ready) { if (!_probed) { _probed = true; Trace("provider_probed"); } HiLinkaPipeProtocol.WriteString(writer, _nonce); HiLinkaPipeProtocol.WriteString(writer, _sid); }
                }
                else if (operation == 2)
                {
                    ready &= nonce.Length > 0 && nonce == _nonce;
                    writer.Write(ready ? 1 : 0);
                    if (ready)
                    {
                        _consumed = true; Trace("provider_consumed");
                        int split = _name.IndexOf('\\');
                        HiLinkaPipeProtocol.WriteString(writer, split < 0 ? "" : _name[..split]);
                        HiLinkaPipeProtocol.WriteString(writer, split < 0 ? _name : _name[(split + 1)..]);
                        byte[] bytes = Encoding.UTF8.GetBytes(_password!);
                        try { writer.Write(bytes.Length); writer.Write(bytes); }
                        finally { Array.Clear(bytes); Array.Clear(_password!); _password = null; }
                    }
                }
                else if (operation == 3)
                {
                    int status = input.ReadInt32(); _ = input.ReadInt32();
                    if (nonce == _nonce) Trace("system_report", status);
                    if (nonce == _nonce && status < 0) _failure = "系统拒绝登录密码，请检查后重新验证";
                    writer.Write(1);
                }
                else writer.Write(0);
            }
        }
            return output.ToArray();
        }
        finally { if (output.TryGetBuffer(out var buffer)) Array.Clear(buffer.Array!); }
    }

    /// <summary>只记录固定阶段与数字错误码，禁止记录密码、挑战、账户或请求正文。</summary>
    private static void Trace(string stage, int code = 0) => OpenUULogger.Shared.Info("UNLOCK", $"stage={stage} code=0x{unchecked((uint)code):X8}");

    /// <summary>先取消所有在途读取，再释放通知对象，不能留下可复用的密码。</summary>
    public void Dispose()
    {
        _stop.Cancel();
        try { _server.GetAwaiter().GetResult(); } finally { Clear(); _changed.Dispose(); _stop.Dispose(); }
    }
}
