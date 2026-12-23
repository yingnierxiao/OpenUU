# Native Windows controller / Linux virtual desktop acceptance

## English

Run only on named test machines. The Linux test creates a dedicated X11 window on an isolated Xvfb display; it does not read or inject into the logged-in desktop. Both peers use the actual native components and short-lived, identity-bound mesh profiles on existing private addresses. It does not create routes or change a VPN. Never supply a public or wildcard address.

1. Build the Windows native SDK, then build `apps/windows/HiLinkaCrossMachineTests/HiLinkaCrossMachineTests.csproj` with `-p:OpenUUNativeDir=<absolute SDK directory> -o <output directory>`.
2. Run that executable in the interactive Windows session with one argument: a private acceptance directory. It writes only the public `controller-public.json` identity, then waits up to 60 seconds for an atomically published `connection.json`.
3. On Linux, create an owner-only test directory, set `OPENUU_NATIVE_TEST_IP` to its actual private IP, `OPENUU_CROSS_CONTROLLER_IP` to the Windows private IP, `OPENUU_CROSS_TEST_DIR` to the directory, `OPENUU_CROSS_NETWORK` explicitly to `10.0.0.0/24` (HiLinka) or `10.126.126.0/24` (EasyTier), `OPENUU_NATIVE_TEST_DESKTOP=isolated-xvfb`, and `XDG_SESSION_TYPE=x11`. Execute:

```sh
timeout --kill-after=3 210 xvfb-run -a -s '-screen 0 1280x800x24 +extension COMPOSITE' \
  dbus-run-session -- cargo test --locked --manifest-path crates/openuu-linux/Cargo.toml \
  --no-default-features --lib windows_controller_virtual_desktop \
  -- --include-ignored --test-threads=1 --nocapture
```

4. Exchange only the two public identities over an authenticated administration connection. Atomically publish `controller-public.json` and `grant.json` (`{"access_code":"<random single-test code>"}`) to the Linux test directory. Wait for `ready.json`; the host binds its exact private IP on UDP 39581.
5. Publish Windows `connection.json` atomically with `target` (Linux IP), `access_code`, and a `profile` containing version 1, `network` matching `OPENUU_CROSS_NETWORK`, the actual Windows `local_ip`, `lease_expires_at` (Unix seconds, now + 120), `host_enabled: false`, and one Linux public peer with its `ip`, `allow_control: false`, and diagnostic `path`. Only the two named test subnets are accepted; both actual endpoint IPs must belong to the selected subnet. Do not create fake addresses or routes for this check. Repeated runs must remove the old connection file first, retain the Windows identity directory, and restart the test process.
6. Require `controller-result.json` with `ok: true`, all four decoded/rendered quadrant colors, a successful reconnect, old-session rejection, and controller expiry. Create Linux `finish`, then require Linux exit code 0 and `host-result.json` with the four exact X11 clicks, text, and host expiry. Preserve `decoded-linux-desktop.png` as the rendered-video proof. Clean up only these test processes and files after collection; do not record access codes in logs.

The mouse sends use the production Windows bridge; Linux verifies actual XTest events. The separate `HiLinkaSurfaceTests` covers viewport geometry. This fixture does not generate physical mouse input into the Windows Tauri application, exercise account discovery, or validate HiLinka overlay routing, Wayland, or a physical login desktop.

## 简体中文

只在指定测试机器运行。Linux 用例在独立 Xvfb 中创建测试窗口，不读取或操作登录桌面。两端通过现有私网和短期设备授权运行真实组件，不修改系统路由或 VPN。

按以上步骤构建并启动 Windows 专用验收程序、Linux 显式用例，通过已有 SSH 交换公开身份与短期会话授权。所有配置先写临时文件再原子重命名，不能让测试进程读到未传完的 JSON。重复执行时先删除上一轮连接文件，保留 Windows 身份目录，再启动进程。通过 `OPENUU_CROSS_NETWORK` 显式选择正在运行的 HiLinka `10.0.0.0/24` 或 EasyTier `10.126.126.0/24`，两端填实际本机 IP，监听 UDP 39581。不要填公网、通配或无关网络地址，也不要临时添加假 IP 来替代真实 mesh 验收。

通过条件同时包括 Windows `controller-result.json`、Linux `host-result.json` 及 Linux 退出码 0：真实 H.264 解码与四块颜色渲染、四个点击位置、完整文字、重连、旧会话输入拒绝，以及两端授权到期。Windows 截图仅包含合成测试桌面。通过后清理本轮测试进程，禁止把访问码写入日志。

这证明 Windows 原生桥到 Linux X11 的实际视频和输入链路，不代表 Windows Tauri 的真实点按、账号发现、HiLinka mesh 路由、Wayland 或物理登录桌面均已验收。2026 年 12 月本轮在 Windows 和 Linux 两台机器、现有 EasyTier 私网下通过。
