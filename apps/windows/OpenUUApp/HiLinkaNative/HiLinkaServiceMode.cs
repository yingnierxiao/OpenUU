namespace OpenUU.HiLinkaNative;

/// <summary>正式助手的服务角色仅由受保护的本机入口设置，不接受网页或远端命令设置。</summary>
internal static class HiLinkaServiceMode
{
    internal static bool Enabled { get; set; }
}
