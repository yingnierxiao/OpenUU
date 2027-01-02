import Foundation

/// 与独立 OpenUU iOS 客户端共用 IOSAudioStreamPlayer，不再实现第二套 AAC 解码器。
struct EncodedAudioPacket: Sendable {
    let codec: UInt8
    let flags: UInt8
    let channels: UInt8
    let sampleRate: UInt32
    let timestampUS: UInt64
    let data: Data
}
@_cdecl("hilinka_ios_audio_create")
func hilinkaIOSAudioCreate() -> UnsafeMutableRawPointer { Unmanaged.passRetained(IOSAudioStreamPlayer()).toOpaque() }
@_cdecl("hilinka_ios_audio_destroy")
func hilinkaIOSAudioDestroy(_ raw: UnsafeMutableRawPointer?) { if let raw { Unmanaged<IOSAudioStreamPlayer>.fromOpaque(raw).takeRetainedValue().stop() } }
@_cdecl("hilinka_ios_audio_mute")
func hilinkaIOSAudioMute(_ raw: UnsafeMutableRawPointer?, _ muted: Bool) { if let raw { Unmanaged<IOSAudioStreamPlayer>.fromOpaque(raw).takeUnretainedValue().setMuted(muted) } }
@_cdecl("hilinka_ios_audio_submit")
func hilinkaIOSAudioSubmit(_ raw: UnsafeMutableRawPointer?, _ codec: UInt8, _ flags: UInt8, _ channels: UInt8, _ rate: UInt32, _ timestamp: UInt64, _ bytes: UnsafePointer<UInt8>?, _ length: Int) {
    guard let raw, let bytes, length > 0, length <= 256 * 1024 else { return }
    Unmanaged<IOSAudioStreamPlayer>.fromOpaque(raw).takeUnretainedValue().enqueue(EncodedAudioPacket(codec: codec, flags: flags, channels: channels, sampleRate: rate, timestampUS: timestamp, data: Data(bytes: bytes, count: length)))
}
