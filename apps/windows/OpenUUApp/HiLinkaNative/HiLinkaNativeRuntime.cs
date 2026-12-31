using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using System.Text.Json;
using System.Windows.Threading;
using OpenUU.App;

namespace OpenUU.HiLinkaNative;

/// <summary>由 HiLinka 进程内的 .NET hosting 入口调用，WPF 窗口运行在同进程专用 STA 线程。</summary>
public static class HiLinkaNativeRuntime
{
    [ThreadStatic] private static string? _lastError;

    /// <summary>被控媒体仍使用专用 STA；服务不创建主窗口或独立客户端界面。</summary>
    internal static Dispatcher ServiceDispatcher => Ui.Value;

    /// <summary>由正式助手进入 SCM 或交互会话服务角色，网页与远端不能调用此入口。</summary>
    [UnmanagedCallersOnly(CallConvs = [typeof(CallConvCdecl)])]
    public static int WindowsService(nint mode)
    {
        try { return HiLinkaHostServiceEntry.Run(Marshal.PtrToStringUTF8(mode) ?? ""); }
        catch { return 1; }
    }

    private static readonly Lazy<Dispatcher> Ui = new(() =>
    {
        var ready = new TaskCompletionSource<Dispatcher>(TaskCreationOptions.RunContinuationsAsynchronously);
        var thread = new Thread(() =>
        {
            try
            {
                // 原生宿主没有托管入口程序集，必须明确指定 XAML 资源所在程序集。
                System.Windows.Application.ResourceAssembly = typeof(OpenUUApplication).Assembly;
                // 只加载原生窗口需要的资源；不调用原应用 Run / OnStartup。
                var app = new System.Windows.Application { ShutdownMode = System.Windows.ShutdownMode.OnExplicitShutdown };
                // 使用普通资源宿主，避免 Dispatcher 启动时触发独立应用的 OnStartup。
                app.Resources.MergedDictionaries.Add(new System.Windows.ResourceDictionary {
                    Source = new Uri("pack://application:,,,/OpenUU;component/Views/ThemeResources.xaml", UriKind.Absolute)
                });
                ready.SetResult(Dispatcher.CurrentDispatcher);
                Dispatcher.Run();
                GC.KeepAlive(app);
            }
            catch (Exception error) { ready.TrySetException(error); }
        }) { IsBackground = true, Name = "HiLinka remote native UI" };
        thread.SetApartmentState(ApartmentState.STA);
        thread.Start();
        return ready.Task.GetAwaiter().GetResult();
    });

    [UnmanagedCallersOnly(CallConvs = [typeof(CallConvCdecl)])]
    public static nint Create(nint directory, nint name)
    {
        _lastError = null;
        try
        {
            var folder = Marshal.PtrToStringUTF8(directory) ?? throw new ArgumentException("Missing private directory.");
            var model = Marshal.PtrToStringUTF8(name) ?? "HiLinka";
            return Ui.Value.Invoke(() => GCHandle.ToIntPtr(GCHandle.Alloc(new HiLinkaNativeSession(folder, model))));
        }
        catch (Exception error) { _lastError = error.GetBaseException().Message; return 0; }
    }

    /// <summary>与 Create 在同一调用线程读取具体错误，避免把依赖缺失误报为普通初始化失败。</summary>
    [UnmanagedCallersOnly(CallConvs = [typeof(CallConvCdecl)])]
    public static nint LastError() => Marshal.StringToCoTaskMemUTF8(_lastError ?? "");

    [UnmanagedCallersOnly(CallConvs = [typeof(CallConvCdecl)])]
    public static nint Action(nint handle, nint request)
    {
        object response;
        try
        {
            var json = Marshal.PtrToStringUTF8(request) ?? throw new ArgumentException("Missing native request.");
            if (json.Length > 262144) throw new ArgumentException("Native request too large.");
            using var document = JsonDocument.Parse(json);
            var value = document.RootElement.Clone();
            var result = Ui.Value.Invoke(() => ((HiLinkaNativeSession)GCHandle.FromIntPtr(handle).Target!).Action(value));
            response = new { ok = true, result };
        }
        catch (Exception error) { response = new { ok = false, error = error.Message }; }
        return Marshal.StringToCoTaskMemUTF8(JsonSerializer.Serialize(response));
    }

    [UnmanagedCallersOnly(CallConvs = [typeof(CallConvCdecl)])]
    public static nint Surface(nint handle, nint parent, nint request) {
        object response;
        try {
            var json = Marshal.PtrToStringUTF8(request) ?? throw new ArgumentException("Missing surface request.");
            if (json.Length > 4096) throw new ArgumentException("Surface request too large.");
            using var document = JsonDocument.Parse(json);
            var value = document.RootElement.Clone();
            var result = Ui.Value.Invoke(() => ((HiLinkaNativeSession)GCHandle.FromIntPtr(handle).Target!).Surface(parent,value));
            response = new { ok = true, result };
        } catch(Exception error) { response = new { ok = false, error = error.GetBaseException().Message }; }
        return Marshal.StringToCoTaskMemUTF8(JsonSerializer.Serialize(response));
    }

    [UnmanagedCallersOnly(CallConvs = [typeof(CallConvCdecl)])]
    public static void Destroy(nint handle)
    {
        if (handle == 0) return;
        try
        {
            Ui.Value.Invoke(() =>
            {
                var root = GCHandle.FromIntPtr(handle);
                if (root.Target is HiLinkaNativeSession session) session.Dispose();
                root.Free();
            });
        }
        catch { /* 进程退出期间调度器可能已停止，此时由操作系统回收本进程资源。 */ }
    }
}
