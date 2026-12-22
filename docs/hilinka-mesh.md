# HiLinka mesh integration / HiLinka 私网接入

## English

This fork exposes `openuu_core::mesh::{MeshNetwork, MeshPeer, MeshHost, connect_mesh}` for an application that already owns a private network. It uses OpenUU's existing authenticated QUIC transport and native media/control protocol. It does not create a TUN, enumerate peers, register with a coordinator, start mDNS, or dial public relays. The existing standalone OpenUU APIs retain their behavior.

The caller constructs an aligned RFC1918 IPv4 network and binds `MeshHost` to its exact mesh IP. Wildcard, public and outside-network listeners are rejected before opening a socket. Port zero is available for local testing; production callers must advertise the returned port.

`MeshPeer` contains an OpenUU device ID, authenticated public key, certificate fingerprint, assigned mesh IP and monotonic expiry. The host application must obtain this binding through its authenticated control plane or an explicit pairing workflow. **Being on the mesh or knowing the access code does not grant remote-control permission.** Do not derive authorization from untrusted device names or IP addresses alone.

Grants last at most 300 seconds. Call `replace_authorized_peers` with fresh grants after an authorized control-plane refresh, or an empty list to revoke all clients. Missing, changed or expired grants close existing sessions, even when the control plane is unavailable. A client connection is also bounded by its supplied host grant; call `renew_host_authorization` before expiry after a verified control-plane refresh to keep the same session. Expired or changed identities require a new handshake. Dropping a `MeshConnection` closes it; dropping a `MeshHost` closes all of its connections.

The API always requires the access code, including for identities trusted by the standalone app. It disables remote files and terminal service before the host handshake. Keyboard/mouse/video channels are exposed only after the authenticated identity, source mesh IP and current grant match. The host must still obtain the operating system's capture/input permissions and decide whether to forward those events. This module does not inject input or capture a real screen itself.

The host application must report its own mesh path (UDP P2P, TCP P2P or relay). An inner QUIC connection is not evidence that the outer mesh connection is direct.

Run the isolated regression:

```sh
cargo test --locked -p openuu-core --lib mesh::tests
```

The tests use real QUIC sockets on loopback and include a 256 KiB synthetic video payload; they do not measure screen quality, hardware codecs or physical NAT traversal. Loopback network construction is only compiled in unit tests. Android integration must account for application UID exclusions from the existing VPN. The macOS and Windows components accept `--hilinka-profile` and `--hilinka-config-dir`. HiLinka renews the private profile, supplies explicit pairing grants and sends short-lived commands through that user-private directory. `--hilinka-identity` exports public pairing fields without starting a window. Native video and input keep the existing hardware/media pipeline; they do not pass through JSON. Incoming control requires `allow_control: true` independently of an outgoing pairing.

## 简体中文

本 fork 通过 `openuu_core::mesh::{MeshNetwork, MeshPeer, MeshHost, connect_mesh}` 接入已拥有私网的宿主应用，复用 OpenUU 现有 QUIC 鉴权、媒体和控制协议。不创建 TUN，不自行枚举设备，不注册协调服务，不启动 mDNS，不连接公网中继。独立 OpenUU 原有接口保持原行为。

宿主传入对齐的 RFC1918 IPv4 网段，将 `MeshHost` 绑定到本机确切的 mesh 地址。通配、公网及网段外监听地址会在创建 socket 前被拒绝。测试可用端口零，正式调用方须公布实际返回的监听端口。

`MeshPeer` 保存 OpenUU 设备编号、认证公钥、证书指纹、分配的 mesh IP 和单调时钟到期时间。宿主必须通过已鉴权控制面或明确的配对流程取得这组身份绑定。**仅获准入网或知道访问码，均不自动获得远控权限。** 不能通过不可信设备名或 IP 地址推导授权。

授权最长 300 秒。控制面确认后调用 `replace_authorized_peers` 更新授权，传空列表可撤销全部客户端。授权移除、身份变化或过期会关闭已有会话，控制面离线也不会延长权限。客户端会话同样受传入的被控设备授权期限限制；控制面验证通过后，可在到期前调用 `renew_host_authorization` 保持原会话。已经到期或身份变化时必须重新握手。释放 `MeshConnection` 会关闭连接，释放 `MeshHost` 会关闭其全部会话。

这条路径始终要求访问码，不继承独立应用的信任设备免密设置。被控握手前关闭文件和终端服务。只有认证身份、来源 mesh IP 和有效授权匹配后，才向宿主返回键鼠与视频通道。宿主仍负责录屏、辅助功能等系统权限，以及决定是否执行输入事件；本模块不自行捕获真实屏幕或注入输入。

P2P/中继状态应取自宿主 mesh。内层 QUIC 连接并不能证明外层 mesh 是直连。

上面的测试命令使用真实回环 QUIC socket 和 256 KiB 合成视频数据，不衡量画面质量、硬件编解码或真实 NAT 打洞。允许回环网段的构造只在单元测试编译。Android 接入须处理现有 VPN 对应用自身 UID 的排除。macOS、Windows 组件已支持 `--hilinka-profile` 和 `--hilinka-config-dir`，HiLinka 持续更新短期配置并通过用户私有目录发送命令；`--hilinka-identity` 仅输出公开配对信息。画面和输入继续使用现有原生媒体管线，不经过 JSON。入站控制必须单独设置 `allow_control: true`，不能因建立了出站配对而自动获准。

## Embedded desktop SDK / 进程内桌面 SDK

HiLinka must use the native library targets, not launch the standalone OpenUU GUI. macOS builds `libHiLinkaRemoteNative.dylib` with `scripts/build-macos-native-sdk.sh`; Windows builds `hilinka_remote_native.dll` plus managed/media libraries with `scripts/build-windows.ps1 -NativeComponent -SkipZip -SkipInstaller -OutDir <directory>`. The Windows component currently requires an installed Microsoft .NET Desktop Runtime 8 or later. Its WPF renderer uses a dedicated STA thread inside the HiLinka process. macOS entry points run on the existing AppKit main thread. Both expose `hilinka_desktop_create/action/free_string/destroy/last_error`; JSON carries configuration and small control operations only. Video stays on native callbacks and decoding queues.

The embedding app owns device management, pairing, permission UI and windows. No standalone app startup, tray, coordinator, mDNS or Dock proxy process is needed. The macOS SDK currently supplies full-desktop streaming; per-app sharing, mobile embedding, clipboard and audio acceptance remain separate validation items. Compilation and public-identity smoke tests do not prove a real screen/input round trip.

HiLinka 必须使用原生库目标，而不是启动独立 OpenUU 界面。macOS 通过 `scripts/build-macos-native-sdk.sh` 构建 `libHiLinkaRemoteNative.dylib`；Windows 通过 `scripts/build-windows.ps1 -NativeComponent -SkipZip -SkipInstaller -OutDir <目录>` 构建 `hilinka_remote_native.dll` 与托管、媒体依赖库。Windows 组件当前要求已安装 Microsoft .NET Desktop Runtime 8 或更新版本，WPF 渲染运行在 HiLinka 同一进程的独立 STA 线程；Mac 接口由 HiLinka 已有 AppKit 主线程调用。两端统一暴露 `hilinka_desktop_create/action/free_string/destroy/last_error`。JSON 只传配置与少量控制命令，视频直接进入原生回调和解码队列。

设备管理、配对、权限界面和窗口归 HiLinka，不需要启动独立应用、托盘、协调服务、mDNS 或 Dock 代理进程。Mac SDK 当前提供完整桌面流；单应用共享、移动端接入、剪贴板及音频验收仍需单独完成。编译与公开身份冒烟测试不能当作真实画面与输入往返验收。


## Shared window UI / 统一窗口界面

The embedded SDK currently reuses AppKit/WPF viewer windows. These are not the final HiLinka UI. HiLinka will own its Tauri/HTML session window and toolbar, with native video surfaces attached to a trusted host window. Native handles belong to Rust, not webpage input. Video must stay off JSON/Base64 bridges. Window closure, focus, DPI changes, IME, authorization expiry and native callback teardown require explicit validation.

内嵌 SDK 当前仍复用 AppKit/WPF 远控窗口，并不是最终 HiLinka 界面。HiLinka 将使用 Tauri/HTML 会话窗口和工具栏，把原生画面表面挂到可信宿主窗口。系统句柄由 Rust 管理，不能由网页传入。视频不能经 JSON/Base64 桥传输。窗口关闭、焦点、DPI、输入法、授权到期及原生回调销毁必须单独验收。

Run python3 scripts/smoke-native-sdk.py <library> on the build host to verify initialization diagnostics, in-process ownership, account identity isolation/retention and rejection of an unauthorized listener. This regression does not capture or control the desktop.

在构建主机执行 python3 scripts/smoke-native-sdk.py <动态库>，验证初始化诊断、进程归属、账号身份隔离及保留、无授权监听拒绝。该回归不采集或控制桌面，不能当作真实互控验收。


## macOS surface ABI / macOS 画面表面

`hilinka_desktop_surface(handle, parent_nsview, request_json)` attaches a native video/input surface to a trusted host view. The host obtains the pointer internally; never expose it to HTML. Requests carry `action`, `target`, `session_id`, `window_id` and normalized `x/y/width/height` in `[0,1]`. `attach`, `resize`, `focus` and `detach` operate only on an active authorized viewer. Replies use the existing JSON/free-string ownership contract. Close the matching native window with `close_window` before destroying the host window. This stops sharing that view; it does not close the remote application. A new connection receives a different session ID. Video stays in native decoder queues.

该 ABI 由宿主传入可信 NSView；HTML 只提交布局比例，不能传入指针。操作绑定有效授权、设备会话和远端窗口编号。关闭宿主窗口前调用 `close_window` 停止对应分享并释放输入/解码资源，不退出远端应用。重新连接会生成新的会话编号。窗口状态经低频 JSON 同步，视频不经过 JSON。Windows 目前尚未提供该表面接口。

Native regression (requires macOS 14.4+ for displayed pixel-buffer inspection; fixture is an FFmpeg-generated 320x180 SMPTE H.264 frame):

原生回归命令（读取显示像素缓冲需要 macOS 14.4+；测试素材为 FFmpeg 生成的 320×180 SMPTE H.264 帧）：

```sh
swift test --disable-sandbox --package-path apps/macos -c release --filter NativeSurfaceTests
```

The three native regressions cover real H.264 decode, native geometry/input release and WKWebView/native hit-area separation; they do not prove remote capture, network transport or actual two-device control. 三项测试验证真实 H.264 解码、原生布局与输入释放、WKWebView/原生画面的点击区域隔离，不能代替两台设备的采集、传输和互控验收。
