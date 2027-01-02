using System.IO;
using System.Security.Principal;
using OpenUU.Service;
namespace OpenUU.HiLinkaNative;

/// <summary>文件根目录位于 SYSTEM 管理的私有父目录，防止普通用户替换 Downloads 路径后诱使服务访问其他位置。</summary>
internal static class HiLinkaFileRoot
{
    internal static string Create(string sid)
    {
        string canonicalSid=new SecurityIdentifier(sid).Value;
        string parent=Path.Combine(OpenUUServiceConstants.ProgramDataConfigDir,"Transfers");
        HiLinkaServiceStorage.EnsureDirectory(parent);
        string root=Path.Combine(parent,canonicalSid);
        HiLinkaServiceStorage.EnsureDirectory(root);
        return root;
    }
}
