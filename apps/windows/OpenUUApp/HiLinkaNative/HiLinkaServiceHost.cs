using System.Text.Json;
using System.Windows.Threading;
using OpenUU.Host;
using OpenUU.Shared;

namespace OpenUU.HiLinkaNative;

/// <summary>服务只承载私网被控媒体与输入，不创建客户端界面，不开放终端、文件或任意进程启动。</summary>
internal sealed class HiLinkaServiceHost : IDisposable
{
    private readonly OpenUUBridge _bridge;
    private readonly MultiWindowCaptureManager _capture = new();
    private readonly InputInjector _input = new() { IsCurrentProcessAdmin = true, IsRunningAsSystem = true };
    private readonly SleepPreventer _power = new();
    private readonly HiLinkaHostDesktopControl _desktop;
    private readonly Dispatcher _ui = Dispatcher.CurrentDispatcher;
    private readonly DispatcherTimer _timer = new() { Interval = TimeSpan.FromSeconds(1) };
    private readonly DispatcherTimer _cursorTimer = new() { Interval = TimeSpan.FromMilliseconds(150) };
    private Win32Interop.POINT _lastReportedCursor;
    private bool _hasReportedCursor;
    private long _lease;
    private string _binding = "";
    private ushort _port;
    private string _accessCode = "";
    private bool _hostAllowed;
    private readonly HiLinkaAudioPreferences _audio=new();
    private bool _running;
    private bool _stopped = true;

    /// <summary>与主客户端复用同一已配对身份，所有监听仍受 mesh 租约与来源校验约束。</summary>
    internal HiLinkaServiceHost(string directory, string name)
    {
        HiLinkaRemoteContext.InitializeEmbedded(directory, name);
        _bridge = new OpenUUBridge(name, directory);
        _desktop = new HiLinkaHostDesktopControl(_bridge.SendDesktopState);
        string fileRoot=HiLinkaFileRoot.Create(HiLinkaWindowsSession.User().Sid);
        if(!_bridge.SetHiLinkaFiles(false,fileRoot))throw new InvalidOperationException("无法重置文件策略。");
        _desktop.SetFiles=enabled=> {
            if(!_bridge.SetHiLinkaFiles(enabled,fileRoot))throw new InvalidOperationException("文件策略未生效。");
        };
        _desktop.SetMuteHost=mute=> { _audio.Mute(mute); ApplyAudioPreferences(); };
        _desktop.SelectDisplay = id => { _capture.SelectDisplay(id); _input.SelectedDisplay = _capture.SelectedDisplay; };
        _capture.UiDispatcher = _ui;
        _capture.OnEncodedFrame = (codec, flags, id, pts, width, height, data) => _bridge.SendVideoFrame(codec, flags, id, pts, width, height, data);
        _capture.OnEncodedAudio = (codec, flags, channels, rate, pts, data) => { if(_audio.Subscribed)_bridge.SendAudioFrame(codec, flags, channels, rate, pts, data); };
        _capture.OnTopologyChanged = windows => { _bridge.SendWindowTopology(windows); _power.SetEnabled(windows.Count > 0); };
        _input.OnCursorKindChanged = _bridge.SendCursorUpdate;
        // 会话期间节流上报光标归一化位置,客户端键盘打开时据此平移视口。
        _cursorTimer.Tick += (_, _) => ReportCursorPosition();
        _input.OnNormalWindowInteracted = _capture.NotifyWindowInteracted;
        _input.OnRequestSas = () => { using var signal = EventWaitHandle.OpenExisting(OpenUU.Service.OpenUUServiceConstants.TriggerSasEventName); signal.Set(); };
        _bridge.OnStatus = message => _ui.BeginInvoke(() =>
        {
            if (message.StartsWith("client connected:", StringComparison.OrdinalIgnoreCase)) { _capture.ResetDisplaySelection(); _input.SelectedDisplay=null; _desktop.Begin(); _capture.RequestAllKeyframes(); _cursorTimer.Start(); }
            else if (message.Contains("disconnected", StringComparison.OrdinalIgnoreCase)) { _capture.StopAll(); _desktop.Finish(); _audio.Reset(); _power.SetEnabled(false); _cursorTimer.Stop(); }
        });
        _bridge.OnControlEvent = message => _ui.BeginInvoke(() => Receive(message));
        _timer.Tick += (_, _) => { if (_lease <= DateTimeOffset.UtcNow.ToUnixTimeSeconds()) Stop(); else _desktop.Tick(); };
        _timer.Start();
    }

    /// <summary>服务 API 仅允许配置、启停和状态，不能从本机 IPC 直接提交系统密码。</summary>
    internal object Action(JsonElement input)
    {
        switch (input.GetProperty("action").GetString())
        {
            case "configure":
                var profile = input.GetProperty("profile");
                string binding = profile.GetProperty("local_ip").GetString() ?? "";
                if (binding != _binding) Stop();
                if (!_bridge.ConfigureMesh(profile.GetRawText()) || !profile.TryGetProperty("lease_expires_at", out var expiry) || !expiry.TryGetInt64(out var lease) || lease <= DateTimeOffset.UtcNow.ToUnixTimeSeconds())
                { _lease = 0; _hostAllowed = false; Stop(); throw new InvalidOperationException("被控私网授权已失效。"); }
                _binding = binding; _lease = lease;
                _hostAllowed = profile.GetProperty("host_enabled").GetBoolean();
                if (!_hostAllowed) Stop();
                break;
            case "host":
                if (!input.GetProperty("enabled").GetBoolean()) { Stop(); break; }
                if (!_hostAllowed || _lease <= DateTimeOffset.UtcNow.ToUnixTimeSeconds()) throw new InvalidOperationException("被控私网授权已失效。");
                ushort port = input.GetProperty("port").GetUInt16();
                string code = input.GetProperty("access_code").GetString() ?? "";
                if (_running && port == _port && code == _accessCode) break;
                Stop();
                var started = _bridge.StartHost(port, code);
                if (started == null) throw new InvalidOperationException("无法启动系统被控监听。");
                _port = port; _accessCode = code; _running = true; _stopped = false; break;
            case "logs": return new {content=HiLinkaRemoteLogSnapshot.Read(),source="remote"};
            case "status": break;
            default: throw new InvalidOperationException("系统被控服务不接受此操作。");
        }
        return new { host_running = _running, running_as_system = true };
    }

    /// <summary>只分发被控所需的固定协议；不执行 exe:、远程文件、终端或应用管理命令。</summary>
    private void Receive(ControlEventMessage message)
    {
        if (!_running || _lease <= DateTimeOffset.UtcNow.ToUnixTimeSeconds()) return;
        switch (message.Type)
        {
            case "desktop_command": if (message.DesktopJson != null) _desktop.Receive(message.DesktopJson); break;
            case "link_quality": _capture.NetworkTier = StreamNetworkTierExtensions.Parse(message.LinkMode); _capture.LinkRttMs = message.RttMs ?? 0; break;
            case "relay_budget": _capture.RelayBudget = RelayStreamBudget.FromEvent(message); break;
            case "list_apps_req": _bridge.SendAppList(WindowCatalog.BuildHostAppSummaries(false, null)); break;
            case "start_session":
                if (message.BundleId == MultiWindowCaptureManager.FullDesktopBundleId) _capture.AddSharedApp(MultiWindowCaptureManager.FullDesktopBundleId);
                else if (message.BundleId is { Length: > 0 } bundle && !bundle.StartsWith("exe:", StringComparison.OrdinalIgnoreCase)
                    && WindowCatalog.FetchNormalWindows().Any(window => window.AppId == bundle))
                {
                    if (message.WindowId is > 0) _capture.FocusAndShareSpecificWindow(bundle, message.WindowId.Value);
                    else _capture.AddSharedApp(bundle);
                }
                break;
            case "stop_session": if (message.WindowId is { } id) _capture.StopWindow(id); break;
            case "request_keyframe": _capture.RequestKeyframe(message.WindowId ?? 0); break;
            case "stream_quality": _capture.ClientQuality = new ClientStreamQualityConfig(message.QualityMode ?? 0, (int)(message.MaxLongEdge ?? 0), (int)(message.MaxFps ?? 0), (int)(message.MaxBitrateKbps ?? 0), message.PreferHevc ?? false, message.HevcUnsupported ?? false); break;
            case "congestion_hint": _capture.HandleCongestion(message.WindowId ?? 0); break;
            case "audio_control":
                // 播放订阅与主机静音是独立意图，旧客户端的默认 mute_host=false 不撤销桌面静音。
                _audio.Subscribe(message.AudioEnabled ?? true); ApplyAudioPreferences(); break;
            case "mouse": case "scroll": case "key": case "text_commit": case "resize_window": _input.HandleControlEvent(message); break;
        }
    }

    /// <summary>将独立意图合并后交给已有音频采集器。</summary>
    private void ApplyAudioPreferences() => _capture.SetAudioPreferences(_audio.CaptureEnabled, _audio.Muted);

    /// <summary>停止采集和凭据交付；断开后释放显示器电源断言。</summary>
    private void Stop() { if (_stopped) return; _stopped = true; _running = false; _port = 0; _accessCode = ""; _cursorTimer.Stop(); _bridge.StopHost(); _capture.StopAll(); _desktop.Finish(); _audio.Reset(); _power.SetEnabled(false); }

    /// <summary>采样物理光标并按虚拟屏幕归一化;位置变化超过千分之二才上报,避免占满控制通道。</summary>
    private void ReportCursorPosition()
    {
        if (!Win32Interop.GetCursorPos(out var point)) return;
        // 与 InputInjector 一致,用虚拟屏幕度量归一化,避免依赖 WinForms 类型。
        var selected = _capture.SelectedDisplay;
        var vx = selected?.X ?? Win32Interop.GetSystemMetrics(Win32Interop.SM_XVIRTUALSCREEN);
        var vy = selected?.Y ?? Win32Interop.GetSystemMetrics(Win32Interop.SM_YVIRTUALSCREEN);
        var vw = selected?.Width ?? Win32Interop.GetSystemMetrics(Win32Interop.SM_CXVIRTUALSCREEN);
        var vh = selected?.Height ?? Win32Interop.GetSystemMetrics(Win32Interop.SM_CYVIRTUALSCREEN);
        if (vw <= 0 || vh <= 0) return;
        var x = (point.X - vx) / (float)vw;
        var y = (point.Y - vy) / (float)vh;
        if (!float.IsFinite(x) || !float.IsFinite(y) || x is < 0f or > 1f || y is < 0f or > 1f) return;
        if (_hasReportedCursor &&
            Math.Abs(_lastReportedCursor.X - point.X) < 2 && Math.Abs(_lastReportedCursor.Y - point.Y) < 2) return;
        _lastReportedCursor = point;
        _hasReportedCursor = true;
        _bridge.SendCursorPosition(x, y);
    }

    /// <summary>服务连接关闭后，原生媒体和所有短期授权一起释放。</summary>
    public void Dispose() { _timer.Stop(); _cursorTimer.Stop(); Stop(); _desktop.Dispose(); _input.Dispose(); _capture.Dispose(); _bridge.Dispose(); _power.Dispose(); }
}
