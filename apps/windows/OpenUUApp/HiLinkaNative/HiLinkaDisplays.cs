using System.Runtime.InteropServices;
namespace OpenUU.HiLinkaNative;

/// <summary>只列举当前活动显示器；选择时重新解析稳定设备名，不能接受客户端传入的原生句柄。</summary>
internal static class HiLinkaDisplays
{
    internal static List<HiLinkaDisplay> Get()
    {
        var list=new List<HiLinkaDisplay>();
        EnumDisplayMonitors(0,0,(nint monitor,nint dc,nint rect,nint data)=>{
            var info=new MONITORINFOEX { size=Marshal.SizeOf<MONITORINFOEX>(), name="" };
            if(list.Count<32&&GetMonitorInfoW(monitor,ref info)&&info.right>info.left&&info.bottom>info.top)
                { double scale=1; if(GetDpiForMonitor(monitor,0,out uint dpiX,out _)==0&&dpiX>0)scale=dpiX/96.0; list.Add(new(info.name,monitor,info.left,info.top,info.right-info.left,info.bottom-info.top,scale)); }
            return true;
        },0);
        return list;
    }
    internal static HiLinkaDisplay Resolve(string id) { var value=Get().FirstOrDefault(d=>d.Id==id); return value!=null&&value.Handle!=0?value:throw new InvalidOperationException("显示器已断开。"); }
    internal static object[] Snapshot()=>Get().Select(d=>(object)new {id=d.Id,name=d.Id,width=d.Width,height=d.Height}).ToArray();
    [StructLayout(LayoutKind.Sequential,CharSet=CharSet.Unicode)] private struct MONITORINFOEX { public int size,left,top,right,bottom,workLeft,workTop,workRight,workBottom,flags;[MarshalAs(UnmanagedType.ByValTStr,SizeConst=32)] public string name; }
    private delegate bool MonitorCallback(nint monitor,nint dc,nint rect,nint data);
    [DllImport("shcore.dll")] private static extern int GetDpiForMonitor(nint monitor,int kind,out uint x,out uint y);
    [DllImport("user32.dll")] private static extern bool EnumDisplayMonitors(nint dc,nint rect,MonitorCallback callback,nint data);
    [DllImport("user32.dll",CharSet=CharSet.Unicode)] private static extern bool GetMonitorInfoW(nint monitor,ref MONITORINFOEX info);
}
