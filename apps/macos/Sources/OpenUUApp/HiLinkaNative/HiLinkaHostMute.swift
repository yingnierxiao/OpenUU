import CoreAudio
import Foundation

/// 静音仅改变系统支持的输出静音属性，结束时恢复原来的值。
final class HiLinkaHostMute {
    private var originals: [AudioObjectID: UInt32] = [:]
    private var active = false
    /// 返回当前输出设备，设备切换时不沿用旧设备编号。
    private func device() -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value = AudioObjectID(0); var size = UInt32(MemoryLayout<AudioObjectID>.size)
        return AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &value) == noErr && value != 0 ? value : nil
    }
    /// 只读写硬件声明可写的静音属性，不通过音量归零模拟静音。
    private func address() -> AudioObjectPropertyAddress { AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: kAudioObjectPropertyScopeOutput, mElement: kAudioObjectPropertyElementMain) }
    /// 不支持此属性的输出设备在手机上明确不可操作。
    var supported: Bool {
        guard let id = device() else { return false }; var key = address(); var writable = DarwinBoolean(false)
        return AudioObjectHasProperty(id, &key) && AudioObjectIsPropertySettable(id, &key, &writable) == noErr && writable.boolValue
    }
    /// 保存每个被修改设备的原值，防止重开开关覆盖恢复点。
    @discardableResult func set(_ enabled: Bool) -> Bool {
        if !enabled { restore(); return true }
        guard supported, let id = device() else { return false }
        var key = address(); var value: UInt32 = 0; var size = UInt32(MemoryLayout<UInt32>.size)
        if originals[id] == nil {
            guard AudioObjectGetPropertyData(id, &key, 0, nil, &size, &value) == noErr else { return false }; originals[id] = value
        }
        value = 1
        guard AudioObjectSetPropertyData(id, &key, 0, nil, size, &value) == noErr else { return false }
        active = true; return true
    }
    /// 会话期间输出设备变更时也静音新设备；无法操作则报告失败。
    func tick() -> Bool { !active || set(true) }
    /// 仅恢复本会话仍持有的静音值，尊重本机用户后来主动解除静音。
    func restore() {
        for (id, original) in originals {
            var key = address(); var current: UInt32 = 0; var size = UInt32(MemoryLayout<UInt32>.size)
            if AudioObjectGetPropertyData(id, &key, 0, nil, &size, &current) == noErr && current == 1 {
                var value = original; _ = AudioObjectSetPropertyData(id, &key, 0, nil, size, &value)
            }
        }
        originals.removeAll(); active = false
    }
    /// 用户明确选择保持当前静音时只释放本会话恢复记录，不伪装已经恢复。
    func keepCurrent() { originals.removeAll(); active = false }
    deinit { restore() }
}
