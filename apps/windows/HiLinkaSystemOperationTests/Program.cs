using OpenUU.HiLinkaNative;

/// <summary>仅检查固定命令计划，绝不调用 Execute，不执行真实重启、关机或任务管理器。</summary>
internal static class Program
{
    private static void Main()
    {
        foreach(var action in new[]{"restart","shutdown"})
        {
            var plan=HiLinkaSystemOperations.Plan(action);
            string file=Path.GetFileName(plan.File);
            Check(file=="shutdown.exe"&&plan.Arguments.SequenceEqual(new[]{action=="restart"?"/r":"/s","/t","0"}));
        }
        foreach(var action in new[]{"","restart /f","shutdown;calc","exec","Restart","task_manager"})
        {
            try{HiLinkaSystemOperations.Plan(action);throw new Exception("accepted unknown operation");}catch(InvalidOperationException){}
        }
        var audio=new HiLinkaAudioPreferences();
        audio.Mute(true);audio.Subscribe(true);audio.Subscribe(false);
        Check(audio.Muted&&!audio.Subscribed&&audio.CaptureEnabled);
        audio.Subscribe(true);audio.Mute(false);
        Check(!audio.Muted&&audio.Subscribed&&audio.CaptureEnabled);
        audio.Mute(true);audio.Reset();Check(!audio.Muted&&!audio.Subscribed&&!audio.CaptureEnabled);
        Console.WriteLine("PASS: 2 simulated power plans and 6 invalid actions; no processes launched");
    }
    private static void Check(bool condition){if(!condition)throw new Exception("unexpected command plan");}
}
