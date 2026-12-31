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
    private bool _active, _lockOnExit;
    private bool? _lastLocked;
    private string _unlockState = "idle", _message = "", _lastJson = "";

    /// <summary>发送器只指向当前原生桥的已认证桌面状态通道。</summary>
    internal HiLinkaHostDesktopControl(Action<string> send) { _send = send; }

    /// <summary>新连接不继承前一次解锁请求或退出策略。</summary>
    internal void Begin() { Finish(); _active = true; _lastLocked = HiLinkaWindowsSession.Locked(); Publish(); }

    /// <summary>仅 WTS 确认同一交互用户已解锁才显示成功，认证失败不自动重试。</summary>
    internal void Tick()
    {
        if (!_active) return;
        bool? locked = HiLinkaWindowsSession.Locked();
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
                case "lock": Win32Interop.LockWorkStation(); _challenge.Clear(); break;
                case "lock_on_exit": _lockOnExit = input.TryGetProperty("enabled", out var value) && value.ValueKind == JsonValueKind.True; break;
                case "end": Finish(); return;
                default: _message = "Windows 主机尚不支持此桌面操作"; Publish(request, false); return;
            }
            Publish(request, true);
        }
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
            ["lock_supported"] = true, ["lock_on_exit"] = _lockOnExit, ["clipboard_supported"] = false, ["privacy_supported"] = false, ["mute_supported"] = false };
        if (locked == null) state.Remove("locked");
        if (request.Length > 0) { state["request_id"] = request; state["ok"] = ok; }
        string json = JsonSerializer.Serialize(state);
        if (request.Length > 0 || json != _lastJson) { _lastJson = json; _send(json); }
    }

    /// <summary>断开、撤权及账户切换时立即清零；仅显式启用退出锁屏才执行锁屏。</summary>
    internal void Finish()
    {
        bool shouldLock = _active && _lockOnExit; _active = false; _lockOnExit = false;
        _challenge.Clear(); _broker.Clear(); _unlockState = "idle"; _message = ""; _lastJson = "";
        if (shouldLock) Win32Interop.LockWorkStation();
    }

    /// <summary>释放凭据交付管道，不留下跨连接授权。</summary>
    public void Dispose() { Finish(); _broker.Dispose(); }
}
