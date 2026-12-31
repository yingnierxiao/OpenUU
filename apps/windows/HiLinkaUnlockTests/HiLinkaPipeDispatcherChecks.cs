using System.IO.Pipes;
using OpenUU.HiLinkaNative;

/// <summary>使用真实异步命名管道复现 STA 同步等待导致的上下文死锁。</summary>
internal static class HiLinkaPipeDispatcherChecks
{
    /// <summary>UI 线程阻塞等待期间，协议必须在工作线程完成，不能投递回 UI。</summary>
    internal static void Run()
    {
        string name = "HiLinka.PipeRegression." + Guid.NewGuid().ToString("N");
        using var server = new NamedPipeServerStream(name, PipeDirection.InOut, 1, PipeTransmissionMode.Byte, PipeOptions.Asynchronous);
        using var client = new NamedPipeClientStream(".", name, PipeDirection.InOut, PipeOptions.Asynchronous);
        using var stop = new CancellationTokenSource(TimeSpan.FromSeconds(5));
        var serving = Task.Run(async () =>
        {
            await server.WaitForConnectionAsync(stop.Token);
            byte[] request = await HiLinkaPipeProtocol.ReadFrame(server, 32, stop.Token);
            // 强制客户端先进入异步读取，再提供响应，覆盖真实首次连接时序。
            await Task.Delay(100, stop.Token);
            await HiLinkaPipeProtocol.WriteFrame(server, request, stop.Token);
        });
        var context = new NonPumpingSynchronizationContext();
        Exception? failure = null;
        var ui = new Thread(() =>
        {
            SynchronizationContext.SetSynchronizationContext(context);
            try
            {
                client.Connect(1000);
                HiLinkaPipeProtocol.WriteFrame(client, new byte[] { 7, 8, 9 }, stop.Token).GetAwaiter().GetResult();
                byte[] response = HiLinkaPipeProtocol.ReadFrame(client, 32, stop.Token).GetAwaiter().GetResult();
                if (!response.SequenceEqual(new byte[] { 7, 8, 9 })) throw new InvalidOperationException("异步管道响应不匹配");
            }
            catch (Exception error) { failure = error; }
        }) { IsBackground = true };
        ui.SetApartmentState(ApartmentState.STA);
        ui.Start();
        if (!ui.Join(TimeSpan.FromSeconds(3))) throw new InvalidOperationException("STA 管道同步调用死锁，上下文投递数=" + context.Posts);
        if (failure != null) throw new InvalidOperationException("STA 管道调用失败", failure);
        serving.GetAwaiter().GetResult();
        if (context.Posts != 0) throw new InvalidOperationException("协议意外捕获了 UI 上下文");
        Console.WriteLine("PASS: real asynchronous pipe completes during blocked STA dispatch");
    }
}
