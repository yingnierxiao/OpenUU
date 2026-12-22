using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Interop;
using OpenUU.HiLinkaNative;

internal static class Program
{
    [STAThread]
    private static void Main()
    {
        // 独立测试窗口，不读取或操控用户桌面；复用真实 SDK 表面实现。
        using var parent = new HwndSource(new HwndSourceParameters("HiLinka surface regression") {
            Width=1280, Height=800, WindowStyle=unchecked((int)0x80000000) });
        var input = new Grid();
        using var surface = new HiLinkaNativeSurface(input);
        using var rect = JsonDocument.Parse("{\"x\":0,\"y\":0.08,\"width\":1,\"height\":0.92}");
        var geometry = JsonSerializer.SerializeToElement(surface.Update(parent.Handle,rect.RootElement,new Size(1280,800)));
        var bounds = geometry.GetProperty("surface").EnumerateArray().Select(p=>p.GetInt32()).ToArray();
        Check(bounds.SequenceEqual(new[]{0,64,1280,736}),"HTML viewport excludes toolbar");
        Check(Math.Abs(input.ActualWidth/input.ActualHeight-1.6)<0.001,"video and input keep remote aspect ratio");
        var first = surface.Handle;
        Check(first!=0,"native child created");
        surface.Focus(true);
        surface.Detach();
        Check(surface.Handle==0,"detach releases HWND");
        surface.Update(parent.Handle,rect.RootElement,new Size(800,1280));
        Check(surface.Handle!=0 && Math.Abs(input.ActualWidth/input.ActualHeight-0.625)<0.001,"reattach and portrait resize");
        using var invalid=JsonDocument.Parse("{\"x\":0,\"y\":0.2,\"width\":1,\"height\":1}");
        bool rejected=false;
        try {surface.Update(parent.Handle,invalid.RootElement,new Size(1280,800));}
        catch(InvalidOperationException){rejected=true;}
        Check(rejected,"reject out-of-bounds viewport");
        Console.WriteLine("6 native Windows surface checks passed; this is not a remote desktop E2E test.");
    }

    private static void Check(bool valid,string message)
    {
        if(!valid) throw new InvalidOperationException(message);
        Console.WriteLine("PASS "+message);
    }
}
