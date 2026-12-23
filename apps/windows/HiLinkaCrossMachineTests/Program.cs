using System.IO;
using System.Reflection;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using OpenUU.Client;

/// <summary>独立跨机验收窗：连接真实 Linux SDK，只接收测试 Xvfb 的画面和输入。</summary>
internal static class Program
{
    private const uint Desktop = 0x7fffff00;
    private static object _native = null!;
    private static MethodInfo _action = null!;
    private static string _root = "";

    [STAThread]
    private static int Main(string[] args)
    {
        if(args.Length!=1) throw new ArgumentException("Provide a private cross-machine test directory.");
        _root=Path.GetFullPath(args[0]);
        Directory.CreateDirectory(_root);
        var application=new Application {ShutdownMode=ShutdownMode.OnExplicitShutdown};
        application.Resources.MergedDictionaries.Add(new ResourceDictionary {
            Source=new Uri("pack://application:,,,/OpenUU;component/Views/ThemeResources.xaml",UriKind.Absolute)});
        application.Startup+=async (_,_)=> {
            try {await Run(); application.Shutdown(0);}
            catch(Exception error) {
                File.WriteAllText(Path.Combine(_root,"error.log"),error.ToString());
                if(_native!=null) File.WriteAllText(Path.Combine(_root,"status-at-error.json"),Call(new {action="status"}).GetRawText());
                application.Shutdown(1);
            }
            finally {if(_native is IDisposable value) value.Dispose();}
        };
        return application.Run();
    }

    private static JsonElement Call(object request)
    {
        try {return JsonSerializer.SerializeToElement(_action.Invoke(_native,[JsonSerializer.SerializeToElement(request)]));}
        catch(TargetInvocationException error) {throw error.InnerException??error;}
    }

    private static async Task Run()
    {
        var type=typeof(RemotePeerSession).Assembly.GetType("OpenUU.HiLinkaNative.HiLinkaNativeSession",true)!;
        _native=Activator.CreateInstance(type,BindingFlags.Instance|BindingFlags.NonPublic,null,
            [Path.Combine(_root,"identity"),"Windows cross-machine acceptance"],null)!;
        _action=type.GetMethod("Action",BindingFlags.Instance|BindingFlags.NonPublic)!;
        File.WriteAllText(Path.Combine(_root,"controller-public.json"),Call(new {action="identity"}).GetRawText());
        await Wait(()=>File.Exists(Path.Combine(_root,"connection.json")),60,"Linux test grant");
        using var connection=JsonDocument.Parse(File.ReadAllText(Path.Combine(_root,"connection.json")));
        var value=connection.RootElement;
        string target=value.GetProperty("target").GetString()!;
        string code=value.GetProperty("access_code").GetString()!;
        var profile=value.GetProperty("profile").Clone();
        Call(new {action="configure",profile});
        void Connect()=>Call(new {action="connect",target,name="Linux virtual desktop",port=39581,access_code=code});
        RemotePeerSession Session() {
            var state=type.GetField("_state",BindingFlags.Instance|BindingFlags.NonPublic)!.GetValue(_native)!;
            var sessions=(IEnumerable<RemotePeerSession>)state.GetType().GetProperty("HiLinkaSessions",BindingFlags.Instance|BindingFlags.NonPublic|BindingFlags.Public)!.GetValue(state)!;
            return sessions.Last();
        }
        string SessionId()=>Call(new {action="status"}).GetProperty("sessions")[0].GetProperty("session_id").GetString()!;
        Connect();
        await Wait(()=>Call(new {action="status"}).GetProperty("sessions").EnumerateArray().Any(s=>s.GetProperty("connected").GetBoolean()),20,"authenticated QUIC");
        var session=Session();
        await Wait(()=>session.TotalDecodedFramesAcrossWindows()>=3,20,"actual Windows H.264 decode");
        using var parent=new HwndSource(new HwndSourceParameters("HiLinka isolated cross-machine acceptance") {
            Width=1100,Height=760,WindowStyle=unchecked((int)0x80000000)});
        var surface=type.GetMethod("Surface",BindingFlags.Instance|BindingFlags.NonPublic)!;
        object Attach()=>surface.Invoke(_native,[parent.Handle,JsonSerializer.SerializeToElement(new {
            action="attach",target,session_id=SessionId(),window_id=Desktop,x=0d,y=0.08d,width=1d,height=0.92d})])!;
        Attach();
        var windows=(System.Collections.IDictionary)typeof(RemotePeerSession).GetField("_proxyWindows",BindingFlags.Instance|BindingFlags.NonPublic)!.GetValue(session)!;
        var remote=(FrameworkElement)windows[Desktop]!;
        var grid=(Grid)remote.FindName("InteractiveSurface");
        await Task.Delay(500);
        var bitmap=new RenderTargetBitmap((int)Math.Ceiling(grid.ActualWidth),(int)Math.Ceiling(grid.ActualHeight),96,96,PixelFormats.Pbgra32);
        bitmap.Render(grid);
        var encoder=new PngBitmapEncoder();encoder.Frames.Add(BitmapFrame.Create(bitmap));
        using(var file=File.Create(Path.Combine(_root,"decoded-linux-desktop.png")))encoder.Save(file);
        var pixels=new byte[bitmap.PixelWidth*bitmap.PixelHeight*4];
        bitmap.CopyPixels(pixels,bitmap.PixelWidth*4,0);
        var expected=new[]{(204,51,51),(51,204,85),(51,85,204),(204,204,51)};
        for(int index=0;index<4;index++) {
            int x=bitmap.PixelWidth*(index%2==0?1:3)/4,y=bitmap.PixelHeight*(index<2?1:3)/4,offset=(y*bitmap.PixelWidth+x)*4;
            var (r,g,b)=expected[index];
            Check(Math.Abs(pixels[offset]-b)<40&&Math.Abs(pixels[offset+1]-g)<40&&Math.Abs(pixels[offset+2]-r)<40,"decoded quadrant "+index);
        }
        foreach(var (x,y) in new[]{(160f,100f),(1120f,100f),(160f,700f),(1120f,700f)}) {
            session.Bridge.SendMouse(Desktop,x,y,type:1,button:0,clickCount:1,modifiers:0);
            session.Bridge.SendMouse(Desktop,x,y,type:2,button:0,clickCount:1,modifiers:0);
            await Task.Delay(80);
        }
        Call(new {action="input_text",target,session_id=SessionId(),window_id=Desktop,text="hilinka-cross-machine"});
        await Task.Delay(750);
        long decoded=session.TotalDecodedFramesAcrossWindows();
        var firstId=SessionId();
        Call(new {action="disconnect"});
        Connect();
        await Wait(()=>Session().IsConnected&&Session().TotalDecodedFramesAcrossWindows()>=2,20,"disconnect/reconnect video");
        Check(SessionId()!=firstId,"reconnect creates fresh session");
        bool staleRejected=false;
        try {Call(new {action="input_text",target,session_id=firstId,window_id=Desktop,text="must-not-arrive"});}
        catch(InvalidOperationException) {staleRejected=true;}
        Check(staleRejected,"old session input rejected");
        var shortProfile=JsonSerializer.Deserialize<Dictionary<string,JsonElement>>(profile.GetRawText())!;
        shortProfile["lease_expires_at"]=JsonSerializer.SerializeToElement(DateTimeOffset.UtcNow.ToUnixTimeSeconds()+2);
        Call(new {action="configure",profile=shortProfile});
        await Wait(()=>!Session().IsConnected,6,"controller lease expiry");
        File.WriteAllText(Path.Combine(_root,"controller-result.json"),JsonSerializer.Serialize(new {
            ok=true,decoded_frames=decoded,width=bitmap.PixelWidth,height=bitmap.PixelHeight,
            rendered_quadrants=4,mouse_events_sent=4,text_sent=true,reconnect=true,stale_input_rejected=true,controller_expiry=true,
            boundary="native SDK through a private test network; not the installed Tauri workflow"}));
    }

    private static void Check(bool condition,string label) {if(!condition) throw new InvalidOperationException(label);}
    private static async Task Wait(Func<bool> condition,int seconds,string label) {
        var deadline=DateTime.UtcNow.AddSeconds(seconds);
        while(DateTime.UtcNow<deadline) {if(condition())return;await Task.Delay(100);}
        throw new TimeoutException(label);
    }
}
