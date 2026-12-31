#!/bin/bash
# ===========================================================================
# flclash 交叉编译脚本
# 将 mihomo 内核（Go）交叉编译为 HarmonyOS 可加载的动态库 libflclash.so
#
# 构建参数（GOOS/标签/gcflags）与历史 build 1000009 预编译内核的 go version -m 记录一致，
# 便于对照回溯；源码与 Go module 不同，产物不能与历史二进制字节一致，也无法复现它：
#   GOOS=openharmony GOARCH=arm64 CGO_ENABLED=1
#   -buildmode=c-shared -tags "ohos with_gvisor" -gcflags="all=-N -l"
#   使用 -trimpath 和 -buildvcs=false 去除本机路径和工作区状态，保留调试符号。CGO 使用 OHOS NDK clang 与 sysroot。
#
# 前置条件：
#   1. DevEco Studio 自带的 OHOS NDK（含 sysroot 与 clang 工具链）
#      OHOS_NATIVE_HOME=/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/native
#   2. OpenHarmony SIG Go 工具链（go-ohos，当前仅支持 arm64）
#      GO_OHOS=/path/to/go-ohos/bin/go
#   4. Python 3（生成只用于 OHOS 构建的依赖 overlay，不修改 Go 模块缓存）
#   3. 内核源码 core/（执行 ./init_core.sh 初始化，版本见 kernel/upstream.sh）
#
# 用法：
#   ./build.sh                # 编译 arm64（默认，MatePad / 手机）
# ===========================================================================

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
CORE_DIR="$SCRIPT_DIR/core"

# ---- 参数 -------
ARCH="${1:-arm64}"           # arm64（当前工具链唯一支持）
if [ "$ARCH" = "arm64" ]; then
  TARGET="aarch64"
  OUTDIR="arm64-v8a"
else
  TARGET="x86_64"
  OUTDIR="x86_64"
fi

# ---- 工具链路径（按需修改） ----
OHOS_NATIVE_HOME="${OHOS_NATIVE_HOME:-/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/native}"
GO_OHOS="${GO_OHOS:-go-ohos}"

TOOLCHAIN="$OHOS_NATIVE_HOME/llvm"
OUTPUT="$SCRIPT_DIR/../../libs/$OUTDIR/libflclash.so"
UPSTREAM_FILE="$SCRIPT_DIR/../../../kernel/upstream.sh"
if [ -z "${CORE_VERSION:-}" ] && [ -f "$UPSTREAM_FILE" ]; then
  # shellcheck source=../../../kernel/upstream.sh
  source "$UPSTREAM_FILE"
  CORE_VERSION="${MIHOMO_VERSION:-}"
fi
CORE_VERSION="${CORE_VERSION:-$(git -C "$CORE_DIR" describe --tags --always --dirty 2>/dev/null || echo development)}"

if [ ! -x "$GO_OHOS" ] && ! command -v "$GO_OHOS" >/dev/null 2>&1; then
  echo "错误：未找到 go-ohos。请设置 GO_OHOS=/path/to/go-ohos/bin/go" >&2
  exit 1
fi
if [ ! -x "$TOOLCHAIN/bin/clang" ]; then
  echo "错误：未找到 OHOS NDK clang：$TOOLCHAIN/bin/clang" >&2
  exit 1
fi
if [ "$ARCH" != "arm64" ]; then
  echo "错误：当前 OpenHarmony SIG Go 工具链仅支持 arm64" >&2
  exit 1
fi
if [ ! -e "$CORE_DIR" ] && [ ! -L "$CORE_DIR" ]; then
  echo "错误：未找到内核源码 core/，请先运行 ./init_core.sh" >&2
  exit 1
fi

# ---- 编译环境 ----
export CC="$TOOLCHAIN/bin/clang"
export CXX="$TOOLCHAIN/bin/clang++"
export CGO_AR="$TOOLCHAIN/bin/llvm-ar"
export GOOS="openharmony"
export GOARCH="$ARCH"
export GOARM64="${GOARM64:-v8.0}"
export CGO_ENABLED="1"
export CGO_CFLAGS="-Wno-error -ftls-model=global-dynamic --target=$TARGET-linux-ohos --sysroot=$OHOS_NATIVE_HOME/sysroot"
export CGO_LDFLAGS="--sysroot=$OHOS_NATIVE_HOME/sysroot --target=$TARGET-linux-ohos"

echo "==> 编译 libflclash.so ($ARCH)"
mkdir -p "$(dirname "$OUTPUT")"
cd "$SCRIPT_DIR"
# The platform supplies a documented VPN virtual-interface descriptor, not a
# socket to probe. Keep the adaptation scoped to this OHOS build and never
# change the module cache, external dependency lockfiles or system permissions.
TMP_BASE="${TMPDIR:-/tmp}"
OVERLAY_DIR="$(mktemp -d "${TMP_BASE%/}/clashh-ohos-tun.XXXXXX")"
trap 'chmod -R u+w -- "$OVERLAY_DIR" 2>/dev/null || true; rm -rf -- "$OVERLAY_DIR"' EXIT
GVisorDir="$("$GO_OHOS" list -m -f '{{.Dir}}' github.com/metacubex/gvisor)"
SingTunDir="$("$GO_OHOS" list -m -f '{{.Dir}}' github.com/metacubex/sing-tun)"
MihomoDir="$("$GO_OHOS" list -m -f '{{.Dir}}' github.com/metacubex/mihomo)"
# Go 1.25+ forbids -overlay replacements under GOMODCACHE. Stage temporary
# copies in OVERLAY_DIR and redirect them via a temporary go.work without
# modifying go.mod, go.sum, or the module cache.
cp -R "$GVisorDir" "$OVERLAY_DIR/gvisor"
cp -R "$SingTunDir" "$OVERLAY_DIR/sing-tun"
cat > "$OVERLAY_DIR/go.work" <<EOF
go 1.25.0

use "$SCRIPT_DIR"

replace (
	github.com/metacubex/gvisor => "$OVERLAY_DIR/gvisor"
	github.com/metacubex/sing-tun => "$OVERLAY_DIR/sing-tun"
)
EOF
GVisorWorkDir="$(GOWORK="$OVERLAY_DIR/go.work" "$GO_OHOS" list -m -f '{{.Dir}}' github.com/metacubex/gvisor)"
SingTunWorkDir="$(GOWORK="$OVERLAY_DIR/go.work" "$GO_OHOS" list -m -f '{{.Dir}}' github.com/metacubex/sing-tun)"
python3 "$SCRIPT_DIR/prepare_ohos_tun_overlay.py" "$GVisorWorkDir" "$SingTunWorkDir" "$OVERLAY_DIR" "$MihomoDir"

# -tags "ohos with_gvisor" 与发行版预编译内核一致；-gcflags 亦保持一致以便对照回溯。
GOTOOLCHAIN=local GOWORK="$OVERLAY_DIR/go.work" "$GO_OHOS" build -trimpath -buildvcs=false -overlay "$OVERLAY_DIR/overlay.json" -buildmode c-shared \
  -tags "ohos with_gvisor" \
  -gcflags "all=-N -l" \
  -ldflags "-X main.Version=$CORE_VERSION" \
  -o "$OUTPUT" .

echo "==> 完成: proxy_core/libs/$OUTDIR/libflclash.so"
