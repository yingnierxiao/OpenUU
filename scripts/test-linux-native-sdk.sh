#!/usr/bin/env bash
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
: "${OPENUU_NATIVE_TEST_IP:?Set a local private IPv4 address for the isolated mesh SDK test}"
# 测试窗口由用例创建，不访问登录桌面、不依赖终端焦点，也不修改系统路由。
export OPENUU_NATIVE_TEST_DESKTOP=isolated-xvfb
export XDG_SESSION_TYPE=x11
timeout --kill-after=3 45 xvfb-run -a -s '-screen 0 1280x800x24 +extension COMPOSITE' \
  dbus-run-session -- cargo test --locked \
  --manifest-path "$ROOT_DIR/crates/openuu-linux/Cargo.toml" --no-default-features --lib \
  native:: -- --include-ignored --test-threads=1 --nocapture
