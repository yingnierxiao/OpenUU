using System.IO;
using System.Buffers.Binary;
using OpenUU.HiLinkaNative;
using System.Security.AccessControl;
using System.Security.Principal;

/// <summary>运行真实挑战和 IPC 解析实现，测试不读取实际用户密码，也不提交系统登录。</summary>
internal static class Program
{
    /// <summary>覆盖单次使用、目标变化、撤权、超时和分帧边界。</summary>
    private static async Task Main(string[] args)
    {
        HiLinkaPipeDispatcherChecks.Run();
        await HiLinkaPipeAuthenticationChecks.Run();
        if (args.Contains("--pipe-only", StringComparer.Ordinal)) return;
        // SYSTEM 默认对象所有者可能为管理员组；事件必须显式声明与运行时校验一致的所有者。
        var eventSecurity = HiLinkaUnlockEvent.CreateSecurity();
        Check(eventSecurity.GetOwner(typeof(SecurityIdentifier)) is SecurityIdentifier eventOwner && eventOwner.IsWellKnown(WellKnownSidType.LocalSystemSid), "解锁事件必须显式由 SYSTEM 拥有");
        Check(eventSecurity.GetAccessRules(true, true, typeof(SecurityIdentifier)).Cast<EventWaitHandleAccessRule>().All(rule => ((SecurityIdentifier)rule.IdentityReference).IsWellKnown(WellKnownSidType.LocalSystemSid)), "解锁事件只能授权 SYSTEM");
        var challenge = new HiLinkaUnlockChallenge();
        string value = challenge.Issue("owner", 1000);
        Check(challenge.Consume(value, "owner", 29_999), "有效授权可提交一次");
        Check(!challenge.Consume(value, "owner", 29_999), "授权不能重放");
        value = challenge.Issue("owner", 1000);
        Check(!challenge.Consume(value, "other", 2000), "不能跨用户提交");
        Check(!challenge.Consume(value, "owner", 2000), "失败也消费授权");
        value = challenge.Issue("owner", 1000);
        Check(!challenge.Consume(value, "owner", 31_000), "过期边界不能提交");
        value = challenge.Issue("owner", 1000); challenge.Clear();
        Check(!challenge.Consume(value, "owner", 2000), "断连后不能提交");
        value = challenge.Issue("owner", 1000); string next = challenge.Issue("owner", 2000);
        Check(!challenge.Consume(value, "owner", 2001), "新请求撤销旧挑战");
        Check(!challenge.Consume(next, "owner", 2001), "旧挑战攻击也撤销当前授权");

        using var stream = new MemoryStream();
        await HiLinkaPipeProtocol.WriteFrame(stream, new byte[] { 1, 2, 3 }, CancellationToken.None);
        stream.Position = 0;
        Check((await HiLinkaPipeProtocol.ReadFrame(stream, 3, CancellationToken.None)).SequenceEqual(new byte[] { 1, 2, 3 }), "有界帧完整读取");
        foreach (int size in new[] { -1, 4, int.MaxValue })
        {
            byte[] header = new byte[4]; BinaryPrimitives.WriteInt32LittleEndian(header, size);
            await Reject(new MemoryStream(header), 3, "异常长度在分配前拒绝");
        }
        await Reject(new MemoryStream(new byte[] { 3, 0, 0, 0, 1 }), 3, "截断帧不能视为成功");
        // 与当前真实 WTS API 核对布局；测试只读状态，不执行锁屏或认证。
        Check(HiLinkaWindowsSession.Locked().HasValue, "真实交互会话必须能解析锁屏标记");
        string directory = Path.Combine(Path.GetTempPath(), "HiLinkaUnlockChecks-" + Guid.NewGuid().ToString("N"));
        using var identity = WindowsIdentity.GetCurrent();
        bool elevated = new WindowsPrincipal(identity).IsInRole(WindowsBuiltInRole.Administrator);
        try
        {
            if (!elevated)
            {
                try { HiLinkaServiceStorage.EnsureDirectory(directory); throw new InvalidOperationException("非管理员不能创建可信服务目录"); }
                catch (IOException) { /* 当前过滤令牌不能分配管理员所有权，必须拒绝创建。 */ }
                catch (UnauthorizedAccessException) { /* 权限边界按预期拒绝。 */ }
                Console.WriteLine("PASS: 15 authorization, IPC, real WTS and non-admin rejection checks; elevated storage checks pending");
                return;
            }
            HiLinkaServiceStorage.EnsureDirectory(directory);
            HiLinkaServiceStorage.EnsureDirectory(directory);
            string target = HiLinkaServiceStorage.IdentityDirectory(directory, "S-1-5-21-test", new string('A', 64));
            Check(Directory.Exists(target), "私有身份目录可用");
            string link = Path.Combine(directory, "link");
            Directory.CreateSymbolicLink(link, target);
            RejectDirectory(link, "拒绝链接目录");
            Directory.Delete(link);
            var info = new DirectoryInfo(target); var acl = info.GetAccessControl();
            acl.AddAccessRule(new FileSystemAccessRule(new SecurityIdentifier(WellKnownSidType.WorldSid, null), FileSystemRights.Read, AccessControlType.Allow));
            info.SetAccessControl(acl);
            RejectDirectory(target, "拒绝非管理员可访问目录");
            Console.WriteLine("PASS: authorization, IPC, real WTS and elevated service storage checks");
        }
        finally { if (Directory.Exists(directory)) Directory.Delete(directory, true); }
    }

    /// <summary>服务必须拒绝不可信目录，不能写入后再补救权限。</summary>
    private static void RejectDirectory(string path, string label)
    {
        try { HiLinkaServiceStorage.EnsureDirectory(path); }
        catch (UnauthorizedAccessException) { return; }
        throw new InvalidOperationException(label);
    }

    /// <summary>错误帧必须抛出 IO 错误，不能返回部分内容继续处理。</summary>
    private static async Task Reject(Stream stream, int limit, string label)
    {
        try { await HiLinkaPipeProtocol.ReadFrame(stream, limit, CancellationToken.None); }
        catch (IOException) { return; }
        throw new InvalidOperationException(label);
    }

    /// <summary>首个失败立即终止，便于构建和 CI 定位。</summary>
    private static void Check(bool condition, string label) { if (!condition) throw new InvalidOperationException(label); }
}
