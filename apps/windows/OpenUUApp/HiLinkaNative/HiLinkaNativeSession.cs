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
                var valid = _state.HostBridge.ConfigureMesh(json);
                _state.ProbeBridge.ConfigureMesh(json);
                foreach (var session in _state.HiLinkaSessions) session.Bridge.ConfigureMesh(json);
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
                var target = request.GetProperty("target").GetString() ?? "";
                var device = new ManagedRemoteDevice { Id = "ephemeral:hilinka:" + target, Target = target,
                    Alias = "HiLinka · " + (request.GetProperty("name").GetString() ?? target), Port = request.GetProperty("port").GetUInt16() };
                _state.ConnectDeviceWithPassword(device, request.GetProperty("access_code").GetString() ?? "", autoOpenDesktop: true, savePassword: false);
                break;
            case "disconnect": _state.DisconnectAllClientSessions(); break;
            case "input_text":
                var sessionTarget = request.GetProperty("target").GetString();
                var active = _state.HiLinkaSessions.FirstOrDefault(session => session.Target == sessionTarget && session.IsConnected)
                    ?? throw new InvalidOperationException("没有有效的远控输入目标。");
                var text = request.GetProperty("text").GetString() ?? "";
                if (System.Text.Encoding.UTF8.GetByteCount(text) > 4096) throw new InvalidOperationException("输入文本过长。");
                active.Bridge.SendTextCommit(request.GetProperty("window_id").GetUInt32(), text);
                break;
            case "status": break;
            default: throw new InvalidOperationException("不支持的原生远控操作。");
        }
        return new { pid = Environment.ProcessId, application_shell_created = System.Windows.Application.Current.MainWindow != null, updated_at = DateTimeOffset.UtcNow.ToUnixTimeSeconds(), host_running = _state.IsHostRunning,
            sessions = _state.HiLinkaSessions.Select(session => new { target = session.Target, connected = session.IsConnected,
                status = session.StatusMessage, frames_received = session.HiLinkaFramesReceived, open_windows = session.OpenWindowCount,
                apps = session.RemoteApps.Select(app => new { bundle_id = app.BundleId, name = app.Name,
                    windows = app.Windows.Select(window => new { window_id = window.WindowId, title = window.Title }) }) }).ToArray(), error = "" };
    }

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
