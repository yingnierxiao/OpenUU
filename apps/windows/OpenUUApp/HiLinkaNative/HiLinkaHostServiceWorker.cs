using System.Diagnostics;
using System.IO;
using System.IO.Pipes;
using System.Security.AccessControl;
using System.Security.Principal;
using System.Text;
using System.Text.Json;
using OpenUU.Service;
using OpenUU.Shared;

namespace OpenUU.HiLinkaNative;

/// <summary>受 SCM 监督的交互会话工作进程；仅当前登录用户可配置自己的被控宿主。</summary>
internal static class HiLinkaHostServiceWorker
{
    /// <summary>只有 SYSTEM 可进入该角色，普通用户启动助手不能获得被控服务权限。</summary>
    internal static int Run()
    {
        if (!Win32Interop.IsCurrentProcessSystem() || Process.GetCurrentProcess().SessionId == 0) return 5;
        try { RunAsync().GetAwaiter().GetResult(); return 0; }
        catch { OpenUUServiceConstants.AppendSupervisorLog("HiLinka remote host worker stopped after an internal failure."); return 1; }
    }

    /// <summary>管道只授权当前交互用户与 SYSTEM，断连即销毁其被控宿主。</summary>
    private static async Task RunAsync()
    {
        using var stop = new CancellationTokenSource();
        using var signal = OpenUUWindowsService.CreateSystemAdminAutoResetEvent(OpenUUServiceConstants.HostStopEventName);
        if (signal == null) throw new InvalidOperationException("无法创建服务退出事件。");
        var registration = ThreadPool.RegisterWaitForSingleObject(signal, (_, _) => stop.Cancel(), null, Timeout.Infinite, true);
        using var registeredStop = stop.Token.Register(() => registration.Unregister(null));
        string owner = HiLinkaWindowsSession.User().Sid;
        var acl = new PipeSecurity();
        acl.SetOwner(new SecurityIdentifier(WellKnownSidType.LocalSystemSid, null));
        acl.AddAccessRule(new PipeAccessRule(new SecurityIdentifier(WellKnownSidType.NetworkSid, null), PipeAccessRights.FullControl, AccessControlType.Deny));
        acl.AddAccessRule(new PipeAccessRule(new SecurityIdentifier(WellKnownSidType.LocalSystemSid, null), PipeAccessRights.FullControl, AccessControlType.Allow));
        acl.AddAccessRule(new PipeAccessRule(new SecurityIdentifier(owner), PipeAccessRights.ReadWrite, AccessControlType.Allow));
        while (!stop.IsCancellationRequested)
        {
            using var pipe = NamedPipeServerStreamAcl.Create("HiLinka.RemoteHost.v1." + Process.GetCurrentProcess().SessionId, PipeDirection.InOut, 1,
                PipeTransmissionMode.Byte, PipeOptions.Asynchronous | PipeOptions.FirstPipeInstance, 16_384, 16_384, acl);
            HiLinkaServiceHost? host = null;
            try
            {
                await pipe.WaitForConnectionAsync(stop.Token);
                using var initial = CancellationTokenSource.CreateLinkedTokenSource(stop.Token);
                initial.CancelAfter(3000);
                byte[]? first = await HiLinkaPipeProtocol.ReadAuthenticatedFrame(pipe, 262_144,
                    Process.GetCurrentProcess().SessionId, identity => identity.User?.Value == owner, initial.Token);
                if (first == null) continue;
                while (pipe.IsConnected && !stop.IsCancellationRequested)
                {
                    byte[] frame = first ?? await HiLinkaPipeProtocol.ReadFrame(pipe, 262_144, stop.Token);
                    first = null;
                    object response;
                    try
                    {
                        using var document = JsonDocument.Parse(frame); var input = document.RootElement;
                        if (input.GetProperty("action").GetString() == "open")
                        {
                            if (host != null) throw new InvalidOperationException("服务宿主已经初始化。");
                            string folder = PrepareIdentity(input, owner);
                            host = HiLinkaNativeRuntime.ServiceDispatcher.Invoke(() => new HiLinkaServiceHost(folder, input.GetProperty("name").GetString() ?? "HiLinka"));
                            response = new { ok = true, result = new { ready = true } };
                        }
                        else
                        {
                            if (host == null) throw new InvalidOperationException("服务宿主尚未初始化。");
                            response = new { ok = true, result = HiLinkaNativeRuntime.ServiceDispatcher.Invoke(() => host.Action(input)) };
                        }
                    }
                    catch (Exception error) when (error is not OutOfMemoryException)
                    { response = new { ok = false, error = "系统被控服务拒绝请求，请检查安装和私网授权。" }; }
                    finally { Array.Clear(frame); }
                    await HiLinkaPipeProtocol.WriteFrame(pipe, JsonSerializer.SerializeToUtf8Bytes(response), stop.Token);
                }
            }
            catch (OperationCanceledException) when (stop.IsCancellationRequested) { break; }
            catch (OperationCanceledException) { /* 首帧超时只撤销当前管道，不终止服务。 */ }
            catch (IOException) { /* 管道关闭即撤销该用户的被控会话，不保留凭据或监听。 */ }
            finally { if (host != null) HiLinkaNativeRuntime.ServiceDispatcher.Invoke(host.Dispose); }
        }
    }

    /// <summary>服务只写固定私有目录中的固定文件，调用方不能指定 SYSTEM 文件路径或注入其他配置。</summary>
    private static string PrepareIdentity(JsonElement input, string owner)
    {
        string scope = input.GetProperty("scope").GetString() ?? "";
        if (scope.Length != 64 || !scope.All(Uri.IsHexDigit)) throw new InvalidOperationException("服务身份作用域无效。");
        var source = input.GetProperty("identity");
        var sanitized = new Dictionary<string, object?>();
        foreach (string key in new[] { "device_id", "device_name", "cert_pem", "key_pem", "iroh_secret_hex", "device_code" })
        {
            string value = source.GetProperty(key).GetString() ?? "";
            if (Encoding.UTF8.GetByteCount(value) > 8192) throw new InvalidOperationException("服务身份字段无效。");
            sanitized[key] = value;
        }
        if (!Guid.TryParse((string)sanitized["device_id"]!, out _)) throw new InvalidOperationException("服务设备身份无效。");
        sanitized["allow_remote_files"] = false; sanitized["allow_remote_terminal"] = false; sanitized["remote_tools_default_on_v2"] = true;
        string directory = HiLinkaServiceStorage.IdentityDirectory(OpenUUServiceConstants.ProgramDataConfigDir, owner, scope);
        string path = Path.Combine(directory, "identity.json");
        if (File.Exists(path) && (File.GetAttributes(path) & FileAttributes.ReparsePoint) != 0)
            throw new UnauthorizedAccessException("服务身份文件不能是链接。");
        if (!File.Exists(path)) File.WriteAllText(path, JsonSerializer.Serialize(sanitized), new UTF8Encoding(false));
        return directory;
    }
}
