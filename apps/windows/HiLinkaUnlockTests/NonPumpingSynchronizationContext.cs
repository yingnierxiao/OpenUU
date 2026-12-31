namespace OpenUU.HiLinkaNative;

/// <summary>模拟被同步 IPC 调用占用的 UI 上下文，投递后不执行回调。</summary>
internal sealed class NonPumpingSynchronizationContext : SynchronizationContext
{
    private int _posts;
    internal int Posts => Volatile.Read(ref _posts);

    /// <summary>记录捕获 UI 上下文的行为，避免测试靠实际窗口和用户点击推动。</summary>
    public override void Post(SendOrPostCallback callback, object? state) => Interlocked.Increment(ref _posts);
}
