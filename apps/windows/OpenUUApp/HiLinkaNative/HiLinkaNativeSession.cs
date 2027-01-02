using System.IO;
using System.Text.Json;
using System.Windows.Threading;
using OpenUU.App;
using OpenUU.Client;
using OpenUU.Shared;

namespace OpenUU.HiLinkaNative;

/// <summary>仅复用原生采集、解码和远控窗口；不创建独立主界面、托盘或应用进程。</summary>
internal sealed class HiLinkaNativeSession : IDisposable
{
    private readonly AppState _state;
    private readonly string _directory, _name;
    private HiLinkaHostProxy? _hostProxy;
    private bool _systemHostRunning;
    private string _binding = "";
    private long _leaseExpiresAt;
    private readonly DispatcherTimer _leaseTimer = new() { Interval = TimeSpan.FromSeconds(1) };

    internal HiLinkaNativeSession(string directory, string name)
    {
        _directory = directory; _name = name;
        HiLinkaRemoteContext.InitializeEmbedded(directory, name);
        _state = new AppState(directory);
        _leaseTimer.Tick += (_, _) => CheckAuthorization();
    }

    internal object Action(JsonElement request)
    {
        CheckAuthorization();
        if (_hostProxy is { IsConnected: false }) { _hostProxy.Dispose(); _hostProxy = null; _systemHostRunning = false; }
        switch (request.GetProperty("action").GetString())
        {
            case "identity":
                using (var identity = JsonDocument.Parse(_state.HostBridge.MeshIdentityJson() ?? throw new InvalidOperationException("Public pairing identity unavailable.")))
                    return identity.RootElement.Clone();
            case "configure":
                var profile = request.GetProperty("profile");
                var binding = profile.TryGetProperty("local_ip", out var address) ? address.GetString() ?? "" : "";
                if (_binding != binding)
                {
                    _hostProxy?.Dispose(); _hostProxy = null; _systemHostRunning = false;
                    if (_state.IsHostRunning) _state.StopHostService();
                    _state.DisconnectAllClientSessions();
                }
                _binding = binding;
                var json = profile.GetRawText();
                var valid = _state.ConfigureHiLinkaMesh(json);
                if (!valid || !profile.TryGetProperty("lease_expires_at", out var expiry) ||
                    !expiry.TryGetInt64(out var expiresAt) || expiresAt <= DateTimeOffset.UtcNow.ToUnixTimeSeconds())
                {
                    _hostProxy?.Dispose(); _hostProxy = null; _systemHostRunning = false;
                    _leaseExpiresAt = 0;
                    _leaseTimer.Stop();
                    if (_state.IsHostRunning) _state.StopHostService();
                    _state.DisconnectAllClientSessions();
                    throw new InvalidOperationException("远控私网授权已失效。");
                }
                _leaseExpiresAt = expiresAt;
                _leaseTimer.Start();
                if (profile.GetProperty("host_enabled").GetBoolean() && _hostProxy == null)
                {
                    try { _hostProxy = new HiLinkaHostProxy(_directory, _name); }
                    catch { throw new InvalidOperationException("Windows 系统被控服务不可用，请使用包含锁屏组件的正式安装包修复安装。"); }
                }
                if (_hostProxy != null) _systemHostRunning = SendHost(request).GetProperty("host_running").GetBoolean();
                break;
            case "host":
                if (request.GetProperty("enabled").GetBoolean())
                {
                    if (_leaseExpiresAt <= DateTimeOffset.UtcNow.ToUnixTimeSeconds())
                        throw new InvalidOperationException("远控私网授权已失效。");
                    if (_hostProxy == null) throw new InvalidOperationException("系统被控服务尚未获得私网授权。");
                    _systemHostRunning = SendHost(request).GetProperty("host_running").GetBoolean();
                }
                else if (_hostProxy != null) _systemHostRunning = SendHost(request).GetProperty("host_running").GetBoolean();
                break;
            case "connect":
                if (_leaseExpiresAt <= DateTimeOffset.UtcNow.ToUnixTimeSeconds())
                    throw new InvalidOperationException("远控私网授权已失效。");
                var target = request.GetProperty("target").GetString() ?? "";
                var device = new ManagedRemoteDevice { Id = "ephemeral:hilinka:" + target, Target = target,
                    Alias = "HiLinka · " + (request.GetProperty("name").GetString() ?? target), Port = request.GetProperty("port").GetUInt16() };
                _state.ConnectDeviceWithPassword(device, request.GetProperty("access_code").GetString() ?? "", autoOpenDesktop: true, savePassword: false);
                foreach(var session in _state.HiLinkaSessions)session.HiLinkaAuthorizationValid=()=>_leaseExpiresAt>DateTimeOffset.UtcNow.ToUnixTimeSeconds();
                break;
            case "disconnect": _state.DisconnectAllClientSessions(); break;
            case "viewer_settings": case "desktop_control": case "local_control": case "system_operation":
                Selected(request).HiLinkaControls.Action(request); break;
            case "input_text":
                var active = Selected(request);
                if(active.HiLinkaControls.ViewOnly)throw new InvalidOperationException("仅观看模式不能输入。");
                var text = request.GetProperty("text").GetString() ?? "";
                if (System.Text.Encoding.UTF8.GetByteCount(text) > 4096) throw new InvalidOperationException("输入文本过长。");
                active.Bridge.SendTextCommit(request.GetProperty("window_id").GetUInt32(), text);
                break;
            case "close_window":
                Selected(request).HiLinkaCloseWindow(request.GetProperty("window_id").GetUInt32());
                break;
            case "start_app":
                var client = Selected(request);
                var bundle = request.GetProperty("bundle_id").GetString();
                if(bundle=="__openuu_full_desktop__"){client.OpenFullDesktop();break;}
                var app = client.RemoteApps.FirstOrDefault(item => item.BundleId == bundle)
                    ?? throw new InvalidOperationException("无效的远端应用。");
                client.OpenApp(app);
                break;
            case "logs":
                string ownLogs = HiLinkaRemoteLogSnapshot.Read();
                if (_systemHostRunning)
                {
                    try { var hostLogs=SendHost(request); if(hostLogs.TryGetProperty("content",out var content)) ownLogs += Environment.NewLine + content.GetString(); }
                    catch (Exception error) when (error is IOException or InvalidOperationException) { ownLogs += Environment.NewLine + "WARN [remote.logs] host_read_failed"; }
                }
                return new { content=ownLogs, source="remote" };
            case "status":
                if (_hostProxy != null) _systemHostRunning = SendHost(request).GetProperty("host_running").GetBoolean();
                break;
            default: throw new InvalidOperationException("不支持的原生远控操作。");
        }
        return new { pid = Environment.ProcessId, application_shell_created = System.Windows.Application.Current.MainWindow != null, updated_at = DateTimeOffset.UtcNow.ToUnixTimeSeconds(), host_running = _systemHostRunning,
            sessions = _state.HiLinkaSessions.Select(session => new { target = session.Target, session_id = session.HiLinkaSessionId, name = session.Alias, connected = session.IsConnected, windows = session.HiLinkaWindows,
                settings=session.HiLinkaControls.Settings, desktop=session.HiLinkaControls.Desktop, viewer_capabilities=new{local_controls=true,local_operations=new[]{"files","display"}}, status = session.StatusMessage, error = string.IsNullOrEmpty(session.HiLinkaCaptureError) ? session.ErrorMessage : session.HiLinkaCaptureError, frames_received = session.HiLinkaFramesReceived, open_windows = session.OpenWindowCount,
                apps = session.RemoteApps.Select(app => new { bundle_id = app.BundleId, name = app.Name,
                    windows = app.Windows.Select(window => new { window_id = window.WindowId, title = window.Title }) }) }).ToArray(), error = "" };
    }

    /// <summary>服务错误立即撤销主进程缓存，下次有效配置可重连，但不退回普通权限被控。</summary>
    private JsonElement SendHost(JsonElement input)
    {
        try { return (_hostProxy ?? throw new InvalidOperationException("系统被控服务未连接。")).Send(input); }
        catch { _hostProxy?.Dispose(); _hostProxy = null; _systemHostRunning = false; throw; }
    }

    private RemotePeerSession Selected(JsonElement request) {
        string? target = request.GetProperty("target").GetString();
        string? id = request.GetProperty("session_id").GetString();
        return _state.HiLinkaSessions.FirstOrDefault(session => session.Target == target && session.HiLinkaSessionId == id && session.IsConnected)
            ?? throw new InvalidOperationException("远控窗口授权已失效。");
    }

    internal object Surface(nint parent, JsonElement request) => Selected(request).HiLinkaSurface(parent,request);

    private void CheckAuthorization()
    {
        if (_leaseExpiresAt > DateTimeOffset.UtcNow.ToUnixTimeSeconds()) return;
        _leaseTimer.Stop();
        _hostProxy?.Dispose(); _hostProxy = null; _systemHostRunning = false;
        if (_state.IsHostRunning) _state.StopHostService();
        _state.DisconnectAllClientSessions();
    }

    public void Dispose()
    {
        _leaseTimer.Stop();
        _hostProxy?.Dispose(); _hostProxy = null; _state.Dispose();
    }
}
