using System.Security.AccessControl;
using System.Security.Principal;

namespace OpenUU.HiLinkaNative;

/// <summary>解锁通知事件始终由 SYSTEM 拥有并独占访问，避免默认所有者与校验要求不一致。</summary>
internal static class HiLinkaUnlockEvent
{
    /// <summary>构造系统事件的完整安全描述符，不依赖进程令牌的默认所有者。</summary>
    internal static EventWaitHandleSecurity CreateSecurity()
    {
        var system = new SecurityIdentifier(WellKnownSidType.LocalSystemSid, null);
        var security = new EventWaitHandleSecurity();
        security.SetOwner(system);
        security.AddAccessRule(new EventWaitHandleAccessRule(system, EventWaitHandleRights.FullControl, AccessControlType.Allow));
        return security;
    }

    /// <summary>创建固定会话事件，并拒绝由其他主体预先创建的同名事件。</summary>
    internal static EventWaitHandle Create()
    {
        var changed = EventWaitHandleAcl.Create(false, EventResetMode.AutoReset, @"Local\HiLinka.Unlock.Request.v1", out _, CreateSecurity());
        try
        {
            if (!changed.GetAccessControl().GetOwner(typeof(SecurityIdentifier))!.Equals(new SecurityIdentifier(WellKnownSidType.LocalSystemSid, null)))
                throw new UnauthorizedAccessException("解锁事件所有者无效。");
            return changed;
        }
        catch { changed.Dispose(); throw; }
    }
}
