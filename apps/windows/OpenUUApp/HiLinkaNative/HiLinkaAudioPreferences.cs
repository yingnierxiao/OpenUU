namespace OpenUU.HiLinkaNative;

/// <summary>播放订阅与被控静音分别保存，采集器维持现有 WASAPI 静音恢复生命周期。</summary>
internal sealed class HiLinkaAudioPreferences
{
    private volatile bool _subscribed;
    internal bool Subscribed => _subscribed;
    internal bool Muted { get; private set; }
    internal bool CaptureEnabled => _subscribed || Muted;
    internal void Subscribe(bool enabled) => _subscribed=enabled;
    internal void Mute(bool enabled) => Muted=enabled;
    internal void Reset(){_subscribed=false;Muted=false;}
}
