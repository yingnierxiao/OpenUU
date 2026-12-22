using System.IO;
using System.Text.Json;
using System.Windows.Threading;

namespace OpenUU.App;

using OpenUU.Client;
using OpenUU.Shared;

/// <summary>通过用户私有文件接收控制命令，媒体数据直接进入原生解码和渲染，不经过 JSON。</summary>
internal sealed class HiLinkaRemoteCoordinator : IDisposable
{
    private readonly AppState _state;
    private readonly string _profile;
    private readonly DispatcherTimer _timer;
    private string _lastCommandId = "";
    private string _error = "";
    private string _binding = "";

    public HiLinkaRemoteCoordinator(AppState state, string profile)
    {
        _state = state;
        _profile = profile;
        _timer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(1) };
        _timer.Tick += OnTick;
        _timer.Start();
        Tick();
    }

    private void OnTick(object? sender, EventArgs args) => Tick();

    private void Tick()
    {
        var authorizationValid = false;
        try
        {
            if (new FileInfo(_profile).Length > 262144) throw new InvalidOperationException("Remote profile too large.");
            var profile = File.ReadAllText(_profile);
            using var parsedProfile = JsonDocument.Parse(profile);
            var nextBinding = parsedProfile.RootElement.GetProperty("network").GetString() + "/" + parsedProfile.RootElement.GetProperty("local_ip").GetString();
            if (_binding.Length != 0 && _binding != nextBinding)
            {
                if (_state.IsHostRunning) _state.StopHostService();
                _state.DisconnectAllClientSessions();
            }
            _binding = nextBinding;
            var valid = _state.HostBridge.ConfigureMesh(profile);
            _state.ProbeBridge.ConfigureMesh(profile);
            foreach (var session in _state.HiLinkaSessions) session.Bridge.ConfigureMesh(profile);
            if (!valid)
            {
                if (_state.IsHostRunning) _state.StopHostService();
                _state.DisconnectAllClientSessions();
                throw new InvalidOperationException("远控授权已失效，请保持 HiLinka 在线。");
            }
            authorizationValid = true;
            _error = "";
            var folder = Path.Combine(Path.GetDirectoryName(_profile)!, "commands");
            if (Directory.Exists(folder))
            {
                foreach (var file in Directory.EnumerateFiles(folder, "*.json").Order().Take(8))
                {
                    var bytes = File.ReadAllBytes(file);
                    File.Delete(file);
                    if (bytes.Length > 16384) continue;
                    using var document = JsonDocument.Parse(bytes);
                    var command = document.RootElement;
                    if (command.GetProperty("expires_at").GetInt64() <= DateTimeOffset.UtcNow.ToUnixTimeSeconds()) continue;
                    _lastCommandId = command.GetProperty("id").GetString() ?? "";
                    switch (command.GetProperty("action").GetString())
                    {
                        case "start_host":
                            _state.HostPin = command.GetProperty("access_code").GetString() ?? "";
                            _state.HostPort = command.GetProperty("port").GetUInt16();
                            if (!_state.StartHost()) throw new InvalidOperationException("Remote host did not start.");
                            break;
                        case "stop_host": _state.StopHostService(); break;
                        case "connect":
                            var target = command.GetProperty("target").GetString() ?? "";
                            var device = new ManagedRemoteDevice { Id = "ephemeral:hilinka:" + target, Target = target,
                                Alias = command.GetProperty("name").GetString() ?? target, Port = command.GetProperty("port").GetUInt16() };
                            _state.ConnectDeviceWithPassword(device, command.GetProperty("access_code").GetString() ?? "", autoOpenDesktop: true, savePassword: false);
                            break;
                        case "disconnect": _state.DisconnectAllClientSessions(); break;
                        case "input_text":
                            var inputTarget = command.GetProperty("target").GetString();
                            var session = _state.HiLinkaSessions.FirstOrDefault(item => item.Target == inputTarget && item.IsConnected)
                                ?? throw new InvalidOperationException("No active remote input target.");
                            var text = command.GetProperty("text").GetString() ?? "";
                            if (text.Length > 4096) throw new InvalidOperationException("Input text too large.");
                            session.Bridge.SendTextCommit(command.GetProperty("window_id").GetUInt32(), text);
                            break;
                        default: throw new InvalidOperationException("Unsupported remote command.");
                    }
                }
            }
        }
        catch (Exception error)
        {
            // 读取和解析失败必须立即撤销旧授权，不能等待旧会话自然断开。
            if (!authorizationValid)
            {
                _state.HostBridge.ConfigureMesh("{}");
                _state.ProbeBridge.ConfigureMesh("{}");
                foreach (var session in _state.HiLinkaSessions) session.Bridge.ConfigureMesh("{}");
                if (_state.IsHostRunning) _state.StopHostService();
                _state.DisconnectAllClientSessions();
            }
            _error = error.Message;
        }
        WriteStatus();
    }

    private void WriteStatus()
    {
        try
        {
            var status = new { pid = Environment.ProcessId, updated_at = DateTimeOffset.UtcNow.ToUnixTimeSeconds(),
                host_running = _state.IsHostRunning, host_port = _state.HostPort, screen_permission = true, input_permission = true,
                sessions = _state.HiLinkaSessions.Select(session => new { id = session.Id, target = session.Target,
                    connected = session.IsConnected, status = session.StatusMessage, frames_received = session.HiLinkaFramesReceived,
                    open_windows = session.OpenWindowCount, apps = session.RemoteApps.Select(app => new { bundle_id = app.BundleId,
                        name = app.Name, windows = app.Windows.Select(window => new { window_id = window.WindowId, title = window.Title }) }) }),
                last_command_id = _lastCommandId, error = _error };
            var file = Path.Combine(Path.GetDirectoryName(_profile)!, "status.json");
            var temporary = file + ".tmp";
            File.WriteAllText(temporary, JsonSerializer.Serialize(status));
            File.Move(temporary, file, overwrite: true);
        }
        catch (IOException) { }
    }

    public void Dispose() { _timer.Stop(); _timer.Tick -= OnTick; }
}
