using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using OpenUU.Client;
using OpenUU.Shared;

namespace OpenUU.HiLinkaNative;

/// <summary>嵌入式主控复用已认证协议和现有媒体会话，密码只停留在原生控件。</summary>
internal sealed class HiLinkaViewerControls : IDisposable
{
    private readonly RemotePeerSession _session;
    private readonly string _sessionId;
    private JsonElement _desktop = JsonSerializer.SerializeToElement(new { });
    private string _unlockRequest = "";
    private string _fileRequest="";
    private DateTime _fileDeadline;
    private HiLinkaRemoteFiles? _files;
    private readonly System.Windows.Threading.DispatcherTimer _timer=new(){Interval=TimeSpan.FromSeconds(1)};
    private bool _disposed;
    private bool _revokingFiles;
    private readonly ClipboardSyncManager _clipboard=new(){IsEnabled=false};
    private readonly Dictionary<string, object> _settings = new() { ["quality"]=2, ["fps"]=30,
        ["resolution"]=1920, ["bitrate"]=6000, ["custom_bitrate"]=false, ["audio"]=false, ["view_only"]=false, ["cursor"]=true };
    internal HiLinkaViewerControls(RemotePeerSession session) {
        _session=session; _sessionId=session.HiLinkaSessionId;
        _clipboard.OnSendText=(_,text)=>{if(Valid&&!ViewOnly&&Flag(_desktop,"clipboard")&&IsUnlocked&&System.Text.Encoding.UTF8.GetByteCount(text)<=65536)_session.Bridge.SendDesktopCommand(JsonSerializer.Serialize(new{action="clipboard_push",text}));};
        _clipboard.Start();
        _session.Bridge.OnHiLinkaFilesControl=json=>System.Windows.Application.Current?.Dispatcher.BeginInvoke(()=> {if(Valid)_files?.Receive(json);});
        _timer.Tick+=(_,_)=>{if(!Valid){if(!_session.IsConnecting)RevokeFiles();return;}if(_fileRequest.Length>0&&DateTime.UtcNow>=_fileDeadline)RevokeFiles();};_timer.Start();
    }
    private bool Valid => !_disposed && _session.HiLinkaAuthorizationValid() && _session.IsConnected && _session.HiLinkaSessionId==_sessionId;
    internal bool CursorVisible => (bool)_settings["cursor"];
    internal bool ViewOnly => (bool)_settings["view_only"];
    internal object Settings => _settings;
    internal object Desktop => _desktop.EnumerateObject().Where(field => PublicFields.Contains(field.Name)).ToDictionary(field=>field.Name, field=>(object)field.Value.Clone());
    private static readonly HashSet<string> PublicFields = new() { "locked","unlock_supported","unlock_state","lock_supported","lock_on_exit","clipboard_supported","clipboard","privacy_supported","privacy","mute_supported","mute","message","files_supported","files_enabled","displays","display_supported","selected_display","system_supported","restore_sound_supported","restore_sound" };

    /// <summary>接收整份桌面状态，但返回宿主界面时剔除挑战、身份及剪贴板正文。</summary>
    internal void Receive(string? json)
    {
        if (!Valid || json==null || json.Length>70000) return;
        try
        {
            using var doc=JsonDocument.Parse(json); var state=doc.RootElement;
            if(state.ValueKind!=JsonValueKind.Object)return;
            if(Text(state,"action")=="clipboard")
            {
                string text=Text(state,"text");
                if(!ViewOnly&&Flag(_desktop,"clipboard")&&IsUnlocked&&System.Text.Encoding.UTF8.GetByteCount(text)<=65536)
                    _clipboard.ApplyRemoteClipboard(Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(System.Text.Encoding.UTF8.GetBytes("text:"+text))).ToLowerInvariant(),0,text,null,null);
                return;
            }
            _desktop=state.Clone();
            _clipboard.IsEnabled=!ViewOnly&&Flag(state,"clipboard")&&IsUnlocked;
            if(_fileRequest.Length>0&&Text(state,"request_id")==_fileRequest){
                _fileRequest="";
                if(!ViewOnly&&Flag(state,"ok")&&Flag(state,"files_enabled")){
                    _files?.Dispose();_files=new HiLinkaRemoteFiles(_session.Bridge,()=>Valid&&!ViewOnly,RevokeFiles);_files.Open();
                }else RevokeFiles();
            }
            if(ViewOnly&&Flag(state,"files_enabled"))RevokeFiles();
            if(_unlockRequest.Length>0&&Text(state,"request_id")==_unlockRequest)
            {
                _unlockRequest="";
                if(Flag(state,"ok")) PromptUnlock();
            }
        }
        catch(JsonException) { /* 无效响应不能改变本地授权。 */ }
        catch(System.Runtime.InteropServices.COMException) { /* 系统剪贴板忙时不重放旧内容。 */ }
    }
    private bool IsUnlocked => _desktop.TryGetProperty("locked",out var value)&&value.ValueKind==JsonValueKind.False;

    internal void Action(JsonElement input)
    {
        if(!Valid)throw new InvalidOperationException("远控会话已失效。");
        string action=Text(input,"action"),operation=Text(input,"operation");
        if(action=="viewer_settings") { Apply(input.GetProperty("settings")); return; }
        if(ViewOnly&&operation!="status")throw new InvalidOperationException("仅观看模式不能控制桌面。");
        if(action=="desktop_control")
        {
            switch(operation)
            {
                case "unlock":
                    if(_unlockRequest.Length>0||Text(_desktop,"unlock_state")=="submitted")throw new InvalidOperationException("正在等待系统确认。");
                    _unlockRequest=Guid.NewGuid().ToString("N");
                    try{Send(new{action="status",request_id=_unlockRequest});}catch{_unlockRequest="";throw;}
                    return;
                case "clipboard_push":
                    if(!Flag(_desktop,"clipboard")||!IsUnlocked)throw new InvalidOperationException("请开启剪贴板并解锁远端。");
                    string text=System.Windows.Clipboard.ContainsText()?System.Windows.Clipboard.GetText():"";
                    if(System.Text.Encoding.UTF8.GetByteCount(text)>65536)throw new InvalidOperationException("剪贴板文字过长。");
                    Send(new{action="clipboard_push",text});return;
                case "status": case "lock": case "lock_on_exit": case "clipboard": case "clipboard_pull": case "mute": case "privacy": case "restore_sound":
                    Send(new{action=operation,enabled=Flag(input,"enabled"),request_id=Guid.NewGuid().ToString("N")});return;
                default:throw new InvalidOperationException("此主控不支持该操作。");
            }
        }
        if(action=="local_control"&&operation=="files") {
            if(_files!=null)return;
            if(!Flag(_desktop,"files_supported")||_fileRequest.Length>0)throw new InvalidOperationException("文件功能不可用或正在授权。");
            _fileRequest=Guid.NewGuid().ToString("N");_fileDeadline=DateTime.UtcNow.AddSeconds(10);
            try{Send(new{action="file_access",enabled=true,request_id=_fileRequest});}catch{_fileRequest="";throw;}return;
        }
        if(action=="local_control"&&operation=="display") { SelectDisplay(); return; }
        if(action=="system_operation"&&operation is "restart" or "shutdown" or "task_manager")
        {
            if(!Flag(_desktop,"system_supported"))throw new InvalidOperationException("远端不支持系统操作。");
            if(operation=="task_manager"&&Text(_desktop,"user").StartsWith("S-1-",StringComparison.Ordinal))
            {
                if(!IsUnlocked)throw new InvalidOperationException("请先解锁远端。");
                uint id=input.GetProperty("window_id").GetUInt32();
                _session.Bridge.SendKey(id,53,true,false,3);_session.Bridge.SendKey(id,53,false,false,3);return;
            }
            if(operation!="task_manager"&&System.Windows.MessageBox.Show("远端将断开，未保存的工作可能丢失。确认继续？","HiLinka",MessageBoxButton.OKCancel,MessageBoxImage.Warning)!=MessageBoxResult.OK)return;
            if(!Valid||ViewOnly)throw new InvalidOperationException("远控会话已失效。");
            Send(new{action=operation,request_id=Guid.NewGuid().ToString("N")});return;
        }
        throw new InvalidOperationException("不支持的主控操作。");
    }

    private void Apply(JsonElement input)
    {
        if(input.ValueKind!=JsonValueKind.Object)throw new InvalidOperationException("缺少画面设置。");
        var next=new Dictionary<string,object>(_settings);
        foreach(var field in input.EnumerateObject())
        {
            if(!next.ContainsKey(field.Name))throw new InvalidOperationException("此主控不支持该设置。");
            if(next[field.Name] is bool)
            {
                if(field.Value.ValueKind is not(JsonValueKind.True or JsonValueKind.False))throw new InvalidOperationException("设置类型错误。");
                next[field.Name]=field.Value.GetBoolean();
            }
            else
            {
                if(!field.Value.TryGetInt32(out int n)||!(field.Name switch { "quality"=>n is >=1 and <=5,"fps"=>n is 30 or 60,"resolution"=>n is 960 or 1280 or 1920 or 2560,"bitrate"=>n is >=256 and <=100000,_=>false }))throw new InvalidOperationException("无效画质设置。");
                next[field.Name]=n;
            }
        }
        foreach(var item in next)_settings[item.Key]=item.Value;
        _session.HiLinkaConfigureInput(ViewOnly,(bool)_settings["cursor"]);
        _clipboard.IsEnabled=!ViewOnly&&Flag(_desktop,"clipboard")&&IsUnlocked;
        if(ViewOnly){_unlockRequest="";RevokeFiles();}
        _session.IsAudioMuted=!(bool)_settings["audio"];
        _session.Bridge.SendStreamQuality((uint)(int)_settings["quality"],(uint)(int)_settings["resolution"],(uint)(int)_settings["fps"],(uint)((bool)_settings["custom_bitrate"]?(int)_settings["bitrate"]:(int)_settings["quality"]==1?10000:6000),false,true);
    }

    private void PromptUnlock()
    {
        string challenge=Text(_desktop,"challenge"), user=Text(_desktop,"user");
        if(!Valid||ViewOnly||!Flag(_desktop,"locked")||!Flag(_desktop,"unlock_supported")||challenge.Length==0||user.Length==0)return;
        var box=new PasswordBox{Margin=new Thickness(0,12,0,12),MinWidth=300};
        var panel=new StackPanel{Margin=new Thickness(20)};
        panel.Children.Add(new TextBlock{Text="输入远端系统登录密码，本次不保存密码。"});panel.Children.Add(box);
        var dialog=new Window{Title="HiLinka · 验证并解锁",Content=panel,SizeToContent=SizeToContent.WidthAndHeight,WindowStartupLocation=WindowStartupLocation.CenterScreen,ResizeMode=ResizeMode.NoResize};
        var submit=new System.Windows.Controls.Button{Content="验证",IsDefault=true,MinHeight=32};submit.Click+=(_,_)=>dialog.DialogResult=true;panel.Children.Add(submit);
        dialog.Loaded+=(_,_)=>box.Focus();
        try
        {
            if(dialog.ShowDialog()!=true||!Valid||ViewOnly||!Flag(_desktop,"locked")||Text(_desktop,"challenge")!=challenge||Text(_desktop,"user")!=user)return;
            string password=box.Password;
            if(System.Text.Encoding.UTF8.GetByteCount(password) is <1 or >1024||password.Contains('\0'))throw new InvalidOperationException("密码长度无效。");
            Send(new{action="unlock",challenge,user,secret=password,request_id=Guid.NewGuid().ToString("N")});
        }
        finally{box.Clear();}
    }
    private void SelectDisplay()
    {
        if(!Flag(_desktop,"display_supported")||!_desktop.TryGetProperty("displays",out var displays)||displays.ValueKind!=JsonValueKind.Array)throw new InvalidOperationException("远端没有可用显示器。");
        var entries=displays.EnumerateArray().Select(v=>v.Clone()).ToArray();
        var picker=new System.Windows.Controls.ComboBox{ItemsSource=entries.Select(v=>Text(v,"name")).ToArray(),SelectedIndex=0,Margin=new Thickness(16),MinWidth=250};
        var panel=new StackPanel();panel.Children.Add(picker);var dialog=new Window{Title="选择远端显示器",Content=panel,SizeToContent=SizeToContent.WidthAndHeight,WindowStartupLocation=WindowStartupLocation.CenterScreen};
        var button=new System.Windows.Controls.Button{Content="切换",Margin=new Thickness(16)};button.Click+=(_,_)=>dialog.DialogResult=true;panel.Children.Add(button);
        if(dialog.ShowDialog()==true&&Valid&&!ViewOnly&&picker.SelectedIndex>=0&&picker.SelectedIndex<entries.Length)Send(new{action="select_display",display_id=Text(entries[picker.SelectedIndex],"id"),request_id=Guid.NewGuid().ToString("N")});
    }
    private void Send(object value) { if(!Valid||!_session.Bridge.SendDesktopCommand(JsonSerializer.Serialize(value)))throw new InvalidOperationException("桌面请求发送失败。"); }
    private static string Text(JsonElement input,string key)=>input.TryGetProperty(key,out var value)&&value.ValueKind==JsonValueKind.String?value.GetString()??"":"";
    private static bool Flag(JsonElement input,string key)=>input.TryGetProperty(key,out var value)&&value.ValueKind==JsonValueKind.True;
    private void RevokeFiles(){
        if(_revokingFiles)return;_revokingFiles=true;
        try{
        bool revoke=_files!=null||_fileRequest.Length>0||Flag(_desktop,"files_enabled");
        _fileRequest="";var files=_files;_files=null;files?.Dispose();
        if(revoke&&Valid&&!_session.Bridge.SendDesktopCommand("{\"action\":\"file_access\",\"enabled\":false}"))_session.Disconnect();
        }finally{_revokingFiles=false;}
    }
    public void Dispose(){if(_disposed)return;RevokeFiles();_unlockRequest="";if(Valid){_session.Bridge.SendDesktopCommand("{\"action\":\"end\"}");}_disposed=true;_timer.Stop();_clipboard.Stop();_session.Bridge.OnHiLinkaFilesControl=null;_desktop=JsonSerializer.SerializeToElement(new{});}
}
