using System.IO;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using Microsoft.Win32;
using OpenUU.Shared;

namespace OpenUU.HiLinkaNative;

/// <summary>文件窗口仅选择本机路径；目录请求、进度和数据流复用 OpenUU 核心。</summary>
internal sealed class HiLinkaRemoteFiles : IDisposable
{
    private const long MaxFile=512L*1024*1024;
    private readonly OpenUUBridge _bridge;
    private readonly Func<bool> _valid;
    private readonly Action _closed;
    private readonly Window _window;
    private readonly System.Windows.Controls.ListBox _list=new();
    private readonly TextBlock _status=new(){Text="正在读取目录…",Margin=new Thickness(10)};
    private JsonElement[] _entries=Array.Empty<JsonElement>();
    private string _root="",_path="",_parent="",_transfer="";
    private ulong _request;
    private bool _disposed;
    internal HiLinkaRemoteFiles(OpenUUBridge bridge,Func<bool> valid,Action closed)
    {
        _bridge=bridge;_valid=valid;_closed=closed;
        var root=new DockPanel();var buttons=new StackPanel{Orientation=System.Windows.Controls.Orientation.Horizontal};
        var up=new System.Windows.Controls.Button{Content="上一级 / 刷新",Margin=new Thickness(6)};up.Click+=(_,_)=>Send("list_dir",_path!=_root&&_parent.Length>0?_parent:_path);buttons.Children.Add(up);
        var upload=new System.Windows.Controls.Button{Content="上传",Margin=new Thickness(6)};upload.Click+=(_,_)=>Upload();buttons.Children.Add(upload);
        var cancel=new System.Windows.Controls.Button{Content="取消传输",Margin=new Thickness(6)};cancel.Click+=(_,_)=>CancelTransfer();buttons.Children.Add(cancel);
        DockPanel.SetDock(buttons,Dock.Top);root.Children.Add(buttons);DockPanel.SetDock(_status,Dock.Bottom);root.Children.Add(_status);root.Children.Add(_list);
        _window=new Window{Title="HiLinka · 文件传输（专用目录）",Width=760,Height=520,Content=root,WindowStartupLocation=WindowStartupLocation.CenterScreen};
        _list.MouseDoubleClick+=(_,_)=>OpenEntry();_window.Closed+=(_,_)=>Dispose();
    }
    private bool Live=>!_disposed&&_valid();
    internal void Open(){_window.Show();Send("get_roots","");}
    private void Send(string op,string path)
    {
        if(!Live)return;
        if(!_bridge.HiLinkaFsRequest(JsonSerializer.Serialize(new{req_id=++_request,op,path})))_status.Text="文件请求发送失败";
    }
    internal void Receive(string json)
    {
        if(!Live||json.Length>1024*1024)return;
        try
        {
            using var doc=JsonDocument.Parse(json);var evt=doc.RootElement;string type=Text(evt,"type");
            if(type=="fs_response"&&evt.GetProperty("req_id").GetUInt64()==_request)
            {
                if(!evt.GetProperty("ok").GetBoolean()){_status.Text="远端拒绝文件操作";return;}
                var value=evt.GetProperty("result_json");
                if(Text(evt,"result_kind")=="roots"){_root=Text(value,"home_path");Send("list_dir",_root);}
                else if(Text(evt,"result_kind")=="list_dir")
                {
                    _path=Text(value,"path");_parent=Text(value,"parent_path");
                    _entries=value.GetProperty("entries").EnumerateArray().Take(1000).Select(v=>v.Clone()).ToArray();
                    _list.ItemsSource=_entries.Select(v=>(Flag(v,"is_dir")?"▸ ":"↓ ")+Text(v,"name")).ToArray();_status.Text=_path;
                }
            }
            else if(type=="fs_transfer_progress"&&Text(evt,"transfer_id")==_transfer)
            {
                long total=evt.GetProperty("total_bytes").GetInt64(),done=evt.GetProperty("transferred_bytes").GetInt64();
                if(total>MaxFile||done>MaxFile){CancelTransfer();_status.Text="单个文件上限为 512 MiB";return;}
                int state=evt.GetProperty("state").GetInt32();
                if(state is 0 or 3 or 4){_transfer="";_status.Text=state==0?"文件传输完成":state==4?"传输已取消":"文件传输失败";if(state==0)Send("list_dir",_path);}
                else _status.Text=total>0?$"文件传输 {Math.Clamp((int)(done*100.0/total),0,100)}%":"文件传输中…";
            }
        }
        catch(Exception error) when(error is JsonException or InvalidOperationException or KeyNotFoundException or FormatException){_status.Text="文件响应无效，请刷新重试";}
    }
    private void OpenEntry()
    {
        if(!Live||_list.SelectedIndex<0||_list.SelectedIndex>=_entries.Length)return;var entry=_entries[_list.SelectedIndex];
        if(Flag(entry,"is_dir")){Send("list_dir",Text(entry,"path"));return;}
        if(_transfer.Length>0){_status.Text="请先完成当前传输";return;}
        if(entry.TryGetProperty("size",out var size)&&size.GetInt64()>MaxFile){_status.Text="单个文件上限为 512 MiB";return;}
        var dialog=new Microsoft.Win32.SaveFileDialog{FileName=Path.GetFileName(Text(entry,"name"))};
        if(dialog.ShowDialog(_window)!=true||!Live)return;
        _transfer=Guid.NewGuid().ToString("N");
        if(!_bridge.HiLinkaFsDownload(++_request,_transfer,Text(entry,"path"),dialog.FileName)){_transfer="";_status.Text="下载请求发送失败";}
    }
    private void Upload()
    {
        if(!Live||_transfer.Length>0){_status.Text="请先完成当前传输";return;}
        var dialog=new Microsoft.Win32.OpenFileDialog{Multiselect=false};if(dialog.ShowDialog(_window)!=true||!Live)return;
        try
        {
            if(new FileInfo(dialog.FileName).Length>MaxFile){_status.Text="单个文件上限为 512 MiB";return;}
            string separator=_path.Contains('\\')?"\\":"/";string path=_path.TrimEnd('/','\\')+separator+Path.GetFileName(dialog.FileName);
            _transfer=Guid.NewGuid().ToString("N");if(!_bridge.HiLinkaFsUpload(_transfer,dialog.FileName,path)){_transfer="";_status.Text="上传请求发送失败";}
        }
        catch(Exception error) when(error is IOException or UnauthorizedAccessException){_status.Text="无法读取所选文件";}
    }
    private void CancelTransfer(){if(_transfer.Length>0)_bridge.HiLinkaFsCancel(_transfer);_transfer="";}
    private static string Text(JsonElement input,string key)=>input.TryGetProperty(key,out var value)&&value.ValueKind==JsonValueKind.String?value.GetString()??"":"";
    private static bool Flag(JsonElement input,string key)=>input.TryGetProperty(key,out var value)&&value.ValueKind==JsonValueKind.True;
    public void Dispose(){if(_disposed)return;_disposed=true;CancelTransfer();_window.Close();_closed();}
}
