using System.IO;
using System.Text;
using System.Text.Json;
using System.Windows;
using OpenUU.Shared;

namespace OpenUU.HiLinkaNative;

/// <summary>Windows 主机的锁屏控制绑定会话用户，由系统凭据提供程序执行认证。</summary>
internal sealed class HiLinkaHostDesktopControl : IDisposable
{
    private readonly HiLinkaUnlockChallenge _challenge = new();
    private readonly bool _providerInstalled = HiLinkaUnlockBroker.Installed();
    private readonly HiLinkaUnlockBroker _broker = new();
    private readonly (string Sid, string Name) _user = HiLinkaWindowsSession.User();
    private readonly Action<string> _send;
    internal Action<bool>? SetFiles { get; set; }
    private bool _filesEnabled;
    internal Action<string>? SelectDisplay { get; set; }
    private string _selectedDisplay = "";
    /// <summary>静音复用现有采集音频偏好与 WASAPI 会话恢复，不维护第二套端点状态。</summary>
    internal Action<bool>? SetMuteHost { get; set; }
    private bool _muted;
    private bool _clipboardEnabled;
    private readonly bool _clipboardSupported;
    private readonly ClipboardSyncManager _clipboard = new(){IsEnabled=false};
    private bool _active, _lockOnExit;
    private bool? _lastLocked;
    private string _unlockState = "idle", _message = "", _lastJson = "";

    /// <summary>发送器只指向当前原生桥的已认证桌面状态通道。</summary>
    internal HiLinkaHostDesktopControl(Action<string> send) {
        _send = send;
        using(var process=System.Diagnostics.Process.GetCurrentProcess())_clipboardSupported=process.SessionId>0;
        _clipboard.OnSendText=(_,text)=>{if(_active&&_clipboardEnabled&&HiLinkaWindowsSession.Locked()==false&&Encoding.UTF8.GetByteCount(text)<=65536)_send(JsonSerializer.Serialize(new{action="clipboard",text}));};
    }

    /// <summary>新连接不继承前一次解锁请求或退出策略。</summary>
    internal void Begin() { Finish(); _active = true; _clipboard.Start(); _lastLocked = HiLinkaWindowsSession.Locked(); Publish(); }

    /// <summary>仅 WTS 确认同一交互用户已解锁才显示成功，认证失败不自动重试。</summary>
    internal void Tick()
    {
        if (!_active) return;
        bool? locked = HiLinkaWindowsSession.Locked();
        _clipboard.IsEnabled=_clipboardEnabled&&locked==false;
        if(locked!=false&&_filesEnabled){SetFiles?.Invoke(false);_filesEnabled=false;}
        if (_lastLocked != locked)
        {
            _challenge.Clear(); _lastLocked = locked;
            if (locked == true) { _broker.Clear(); _unlockState = "idle"; _message = ""; }
        }
        if (_unlockState == "submitted")
        {
            if (locked == false && HiLinkaWindowsSession.User().Sid == _user.Sid) { _broker.Clear(); _unlockState = "succeeded"; _message = "远端已解锁"; }
            else if (_broker.Failure is { Length: > 0 } failure) { _broker.Clear(); _unlockState = "failed"; _message = failure; }
        }
        if (locked != true && _unlockState != "submitted") _broker.Clear();
        Publish();
    }

    /// <summary>固定操作白名单；密码只交给单次内存通道，不写入状态、剪贴板或日志。</summary>
    internal void Receive(string json)
    {
        if (!_active || Encoding.UTF8.GetByteCount(json) > 70_000) return;
        try
        {
            using var document = JsonDocument.Parse(json); var input = document.RootElement;
            if (input.ValueKind != JsonValueKind.Object) return;
            string action = Text(input, "action"), request = Text(input, "request_id");
            switch (action)
            {
                case "status":
                    if (Supported() && _unlockState != "submitted") _challenge.Issue(_user.Sid, Environment.TickCount64);
                    Publish(request, true); return;
                case "unlock":
                    bool valid = _challenge.Consume(Text(input, "challenge"), Text(input, "user"), Environment.TickCount64);
                    string password = Text(input, "secret");
                    if (!valid || !Supported() || _unlockState == "submitted" || Encoding.UTF8.GetByteCount(password) is < 1 or > 1024 || password.Contains('\0'))
                    { _message = "锁屏状态或解锁授权已变化，请重新验证"; Publish(request, false); return; }
                    _broker.Submit(_user.Sid, _user.Name, password); _unlockState = "submitted"; _message = "已提交解锁，正在等待系统确认";
                    Publish(request, true); return;
                case "clipboard":
                    if(!_clipboardSupported)throw new InvalidOperationException("当前服务不在交互桌面，剪贴板不可用。");
                    _clipboardEnabled=input.TryGetProperty("enabled",out var clip)&&clip.ValueKind==JsonValueKind.True;
                    _clipboard.IsEnabled=_clipboardEnabled&&HiLinkaWindowsSession.Locked()==false;break;
                case "clipboard_push":
                    if(!_clipboardEnabled||HiLinkaWindowsSession.Locked()!=false)throw new InvalidOperationException("请先开启剪贴板并解锁桌面。");
                    string text=Text(input,"text");if(Encoding.UTF8.GetByteCount(text)>65536)throw new InvalidOperationException("剪贴板文字过长。");
                    _clipboard.ApplyRemoteClipboard(Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(Encoding.UTF8.GetBytes("text:"+text))).ToLowerInvariant(),0,text,null,null);break;
                case "clipboard_pull":
                    if(!_clipboardEnabled||HiLinkaWindowsSession.Locked()!=false)throw new InvalidOperationException("请先开启剪贴板并解锁桌面。");
                    string current=System.Windows.Clipboard.ContainsText()?System.Windows.Clipboard.GetText():"";
                    if(Encoding.UTF8.GetByteCount(current)>65536)throw new InvalidOperationException("剪贴板文字过长。");
                    _send(JsonSerializer.Serialize(new{action="clipboard",text=current}));break;
                case "mute":
                    if(SetMuteHost==null)throw new InvalidOperationException("被控端音频组件不可用。");
                    bool mute=input.TryGetProperty("enabled",out var setting)&&setting.ValueKind==JsonValueKind.True;
                    SetMuteHost(mute);_muted=mute;_message=mute?"被控端已静音，会话结束自动恢复":"被控端已恢复声音";break;
                case "restore_sound":
                    _message="OpenUU 会在会话结束时自动恢复被控端声音设置";Publish(request,true);return;
                case "file_access":
                    bool files=input.TryGetProperty("enabled",out var enabled)&&enabled.ValueKind==JsonValueKind.True;
                    if(SetFiles==null)throw new InvalidOperationException("文件传输不可用。");
                    if(files&&HiLinkaWindowsSession.Locked()!=false)throw new InvalidOperationException("请先解锁远端电脑。");
                    SetFiles(files);_filesEnabled=files;break;
                case "select_display": SelectDisplay?.Invoke(Text(input,"display_id")); _selectedDisplay=Text(input,"display_id"); break;
                case "restart": case "shutdown":
                    if (HiLinkaWindowsSession.User().Sid != _user.Sid) throw new InvalidOperationException("交互用户已变化。");
                    HiLinkaSystemOperations.Execute(action); _message = "已提交系统操作"; break;
                case "lock": Win32Interop.LockWorkStation(); _challenge.Clear(); break;
                case "lock_on_exit": _lockOnExit = input.TryGetProperty("enabled", out var value) && value.ValueKind == JsonValueKind.True; break;
                case "end": Finish(); return;
                default: _message = "Windows 主机尚不支持此桌面操作"; Publish(request, false); return;
            }
            Publish(request, true);
        }
        catch (Exception error) when (error is InvalidOperationException or System.ComponentModel.Win32Exception or UnauthorizedAccessException or IOException or System.Runtime.InteropServices.COMException) { _message = "系统操作未完成，请检查交互会话或权限"; Publish("",false); }
        catch (JsonException) { /* 无效状态不改变现有授权，也不回显请求内容。 */ }
    }

    /// <summary>只读字符串字段，防止错误类型终止服务会话。</summary>
    private static string Text(JsonElement input, string key) => input.TryGetProperty(key, out var value) && value.ValueKind == JsonValueKind.String ? value.GetString() ?? "" : "";

    /// <summary>锁定、账户、SYSTEM 服务和系统凭据组件必须同时可用。</summary>
    private bool Supported() => Win32Interop.IsCurrentProcessSystem() && HiLinkaWindowsSession.Locked() == true && HiLinkaWindowsSession.User().Sid == _user.Sid && _providerInstalled;

    /// <summary>重复心跳不反复分配或发送相同状态，密码永远不进入响应。</summary>
    private void Publish(string request = "", bool ok = true)
    {
        bool? locked = HiLinkaWindowsSession.Locked();
        var state = new Dictionary<string, object?> { ["locked"] = locked, ["user"] = _user.Sid, ["unlock_supported"] = Supported(),
            ["challenge"] = _challenge.Value, ["unlock_state"] = _unlockState, ["message"] = _message, ["capture_error"] = "",
            ["files_supported"] = SetFiles != null, ["files_enabled"] = _filesEnabled, ["displays"] = HiLinkaDisplays.Snapshot(), ["display_supported"] = SelectDisplay != null, ["selected_display"] = _selectedDisplay, ["system_supported"] = true, ["lock_supported"] = true, ["lock_on_exit"] = _lockOnExit, ["clipboard_supported"] = _clipboardSupported, ["clipboard"] = _clipboardEnabled, ["privacy_supported"] = false, ["mute_supported"] = SetMuteHost != null, ["mute"] = _muted, ["restore_sound_supported"] = false, ["restore_sound"] = true };
        if (locked == null) state.Remove("locked");
        if (request.Length > 0) { state["request_id"] = request; state["ok"] = ok; }
        string json = JsonSerializer.Serialize(state);
        if (request.Length > 0 || json != _lastJson) { _lastJson = json; _send(json); }
    }

    /// <summary>断开、撤权及账户切换时立即清零；仅显式启用退出锁屏才执行锁屏。</summary>
    internal void Finish()
    {
        _muted=false;_clipboardEnabled=false;_clipboard.IsEnabled=false;_clipboard.Stop();
        bool shouldLock = _active && _lockOnExit; _active = false; _lockOnExit = false;
        if (_filesEnabled) { SetFiles?.Invoke(false); _filesEnabled=false; }
        _challenge.Clear(); _broker.Clear(); _unlockState = "idle"; _message = ""; _lastJson = ""; _selectedDisplay="";
        if (shouldLock) Win32Interop.LockWorkStation();
    }

    /// <summary>释放凭据交付管道，不留下跨连接授权。</summary>
    public void Dispose() { Finish(); _broker.Dispose(); }
}
