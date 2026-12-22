/// 被控生命周期接口，不依赖 GTK；独立桌面与 HiLinka 复用同一采集协调器。
pub trait HostUiController: Send + Sync {
    fn active_pin(&self) -> String;
    fn active_port(&self) -> u16;
    fn is_running(&self) -> bool;
    fn set_enabled(&self, enabled: bool) -> Result<(), String>;
    fn regenerate_pin(&self, strong: bool) -> String;
    fn set_stream_tuning(&self, target_fps: u32, dynamic_res: bool);
}
