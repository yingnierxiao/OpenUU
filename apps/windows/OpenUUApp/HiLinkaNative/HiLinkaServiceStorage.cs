using System.IO;
using System.Security.AccessControl;
using System.Security.Principal;

namespace OpenUU.HiLinkaNative;

/// <summary>服务仅写入管理员或 SYSTEM 拥有的私有目录，拒绝链接和可被普通用户改写的历史目录。</summary>
internal static class HiLinkaServiceStorage
{
    /// <summary>原子创建私有目录；既有目录必须已具有可信所有者和访问规则，不能先写入再修正权限。</summary>
    internal static void EnsureDirectory(string path)
    {
        var directory = new DirectoryInfo(path);
        var system = new SecurityIdentifier(WellKnownSidType.LocalSystemSid, null);
        var admins = new SecurityIdentifier(WellKnownSidType.BuiltinAdministratorsSid, null);
        if (!directory.Exists)
        {
            var security = new DirectorySecurity();
            using var identity = WindowsIdentity.GetCurrent();
            security.SetOwner(identity.IsSystem ? system : admins);
            security.SetAccessRuleProtection(true, false);
            foreach (var sid in new[] { system, admins })
                security.AddAccessRule(new FileSystemAccessRule(sid, FileSystemRights.FullControl,
                    InheritanceFlags.ContainerInherit | InheritanceFlags.ObjectInherit, PropagationFlags.None, AccessControlType.Allow));
            directory.Create(security);
        }
        directory.Refresh();
        if ((directory.Attributes & FileAttributes.ReparsePoint) != 0) throw new UnauthorizedAccessException("服务数据目录不能是链接。");
        var actual = directory.GetAccessControl();
        var owner = actual.GetOwner(typeof(SecurityIdentifier));
        if (owner == null || (!owner.Equals(system) && !owner.Equals(admins))) throw new UnauthorizedAccessException("服务数据目录所有者不可信。");
        foreach (FileSystemAccessRule rule in actual.GetAccessRules(true, true, typeof(SecurityIdentifier)))
            if (rule.AccessControlType == AccessControlType.Allow && !rule.IdentityReference.Equals(system) && !rule.IdentityReference.Equals(admins))
                throw new UnauthorizedAccessException("服务数据目录存在非管理员访问授权。");
    }

    /// <summary>逐层创建身份目录，不能让中间层链接或显式访问规则绕过根目录约束。</summary>
    internal static string IdentityDirectory(string root, string sid, string scope)
    {
        string current = root;
        EnsureDirectory(current);
        foreach (string part in new[] { "clients", sid, scope })
        {
            current = Path.Combine(current, part);
            EnsureDirectory(current);
        }
        return current;
    }
}
