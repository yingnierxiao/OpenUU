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
    private string _binding = "";
    private long _leaseExpiresAt;
    private readonly DispatcherTimer _leaseTimer = new() { Interval = TimeSpan.FromSeconds(1) };

    internal HiLinkaNativeSession(string directory, string name)
    {
        HiLinkaRemoteContext.InitializeEmbedded(directory, name);
        _state = new AppState(directory);
        _leaseTimer.Tick += (_, _) => CheckAuthorization();
    }

    internal object Action(JsonElement request)
    {
        CheckAuthorization();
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
                    if (_state.IsHostRunning) _state.StopHostService();
                    _state.DisconnectAllClientSessions();
                }
                _binding = binding;
                var json = profile.GetRawText();
                var valid = _state.ConfigureHiLinkaMesh(json);
                if (!valid || !profile.TryGetProperty("lease_expires_at", out var expiry) ||
                    !expiry.TryGetInt64(out var expiresAt) || expiresAt <= DateTimeOffset.UtcNow.ToUnixTimeSeconds())
                {
                    _leaseExpiresAt = 0;
                    _leaseTimer.Stop();
                    if (_state.IsHostRunning) _state.StopHostService();
                    _state.DisconnectAllClientSessions();
                    throw new InvalidOperationException("远控私网授权已失效。");
                }
                _leaseExpiresAt = expiresAt;
                _leaseTimer.Start();
                if (!profile.GetProperty("host_enabled").GetBoolean() && _state.IsHostRunning) _state.StopHostService();
                break;
            case "host":
                if (request.GetProperty("enabled").GetBoolean())
                {
                    if (_leaseExpiresAt <= DateTimeOffset.UtcNow.ToUnixTimeSeconds())
                        throw new InvalidOperationException("远控私网授权已失效。");
                    _state.HostPin = request.GetProperty("access_code").GetString() ?? "";
                    _state.HostPort = request.GetProperty("port").GetUInt16();
                    if (!_state.StartHost()) throw new InvalidOperationException("无法启动私网被控监听。");
                }
                else _state.StopHostService();
                break;
            case "connect":
                if (_leaseExpiresAt <= DateTimeOffset.UtcNow.ToUnixTimeSeconds())
                    throw new InvalidOperationException("远控私网授权已失效。");
                var target = request.GetProperty("target").GetString() ?? "";
                var device = new ManagedRemoteDevice { Id = "ephemeral:hilinka:" + target, Target = target,
                    Alias = "HiLinka · " + (request.GetProperty("name").GetString() ?? target), Port = request.GetProperty("port").GetUInt16() };
                _state.ConnectDeviceWithPassword(device, request.GetProperty("access_code").GetString() ?? "", autoOpenDesktop: true, savePassword: false);
                break;
            case "disconnect": _state.DisconnectAllClientSessions(); break;
            case "input_text":
                var active = Selected(request);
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
                var app = client.RemoteApps.FirstOrDefault(item => item.BundleId == bundle)
                    ?? throw new InvalidOperationException("无效的远端应用。");
                client.OpenApp(app);
                break;
            case "status": break;
            default: throw new InvalidOperationException("不支持的原生远控操作。");
        }
        return new { pid = Environment.ProcessId, application_shell_created = System.Windows.Application.Current.MainWindow != null, updated_at = DateTimeOffset.UtcNow.ToUnixTimeSeconds(), host_running = _state.IsHostRunning,
            sessions = _state.HiLinkaSessions.Select(session => new { target = session.Target, session_id = session.HiLinkaSessionId, name = session.Alias, connected = session.IsConnected, windows = session.HiLinkaWindows,
                status = session.StatusMessage, error = string.IsNullOrEmpty(session.HiLinkaCaptureError) ? session.ErrorMessage : session.HiLinkaCaptureError, frames_received = session.HiLinkaFramesReceived, open_windows = session.OpenWindowCount,
                apps = session.RemoteApps.Select(app => new { bundle_id = app.BundleId, name = app.Name,
                    windows = app.Windows.Select(window => new { window_id = window.WindowId, title = window.Title }) }) }).ToArray(), error = "" };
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
        if (_state.IsHostRunning) _state.StopHostService();
        _state.DisconnectAllClientSessions();
    }

    public void Dispose()
    {
        _leaseTimer.Stop();
        _state.Dispose();
    }
}
