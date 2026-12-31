using System.Text.Json;

namespace OpenUU.HiLinkaNative;

/// <summary>解析已认证桌面状态中的采集错误，与连接错误和剪贴板消息分开。</summary>
internal sealed class HiLinkaCaptureState
{
    internal string Error { get; private set; } = "";

    /// <summary>只接受明确的字符串字段；缺失、非法和超长状态均不改变当前错误。</summary>
    internal bool Receive(string? json)
    {
        if (json is not { Length: <= 70000 }) return false;
        try
        {
            using var document = JsonDocument.Parse(json);
            if (document.RootElement.ValueKind != JsonValueKind.Object ||
                !document.RootElement.TryGetProperty("capture_error", out var value) ||
                value.ValueKind != JsonValueKind.String) return false;
            Error = value.GetString() ?? "";
            return true;
        }
        catch (JsonException) { return false; }
    }

    /// <summary>新连接和断开时清除前一会话的采集错误。</summary>
    internal void Clear() { Error = ""; }
}
