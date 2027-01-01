using OpenUU.Shared;

namespace OpenUU.HiLinkaNative;

/// <summary>只输出无载荷的受控诊断分类；凭据、文本提交和剪贴板正文不进入日志页。</summary>
internal static class HiLinkaRemoteLogSnapshot
{
    internal static string Read() => string.Join(Environment.NewLine,
        OpenUULogger.Shared.RecentEntries(limit: 600)
            .Where(entry => entry.Category is "UNLOCK" or "CAPTURE" or "REMOTE")
            .Select(entry => entry.Formatted));
}
