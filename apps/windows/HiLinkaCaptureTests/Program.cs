using OpenUU.HiLinkaNative;

/// <summary>通过实际协议解析器验证采集失败、恢复和会话隔离。</summary>
internal static class Program
{
    /// <summary>测试不创建连接、不读取真实凭据或桌面。</summary>
    private static void Main()
    {
        var state = new HiLinkaCaptureState();
        Check(state.Receive("{\"capture_error\":\"未找到可共享的主显示器\"}"), "接收宿主采集失败");
        Check(state.Error == "未找到可共享的主显示器", "连接成功不能掩盖采集错误");
        foreach (var invalid in new string?[] { null, "{", "[]", "{\"capture_error\":true}", "{\"action\":\"clipboard\"}", new string('x', 70001) })
            Check(!state.Receive(invalid) && state.Error.Length > 0, "无关或非法状态不覆盖错误");
        Check(state.Receive("{\"capture_error\":\"\"}") && state.Error == "", "宿主恢复清除错误");
        state.Receive("{\"capture_error\":\"旧会话\"}");
        state.Clear();
        Check(state.Error == "", "新会话不继承旧错误");
        Console.WriteLine("10 capture-state regression checks passed");
    }

    /// <summary>断言失败立即让构建回归返回非零退出码。</summary>
    private static void Check(bool condition, string message)
    {
        if (!condition) throw new Exception(message);
    }
}
