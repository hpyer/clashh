<p align="center">
  <img src="AppScope/resources/base/media/clashh_icon.png" width="108" alt="ClashH">
</p>

<h1 align="center">ClashH</h1>

<p align="center"><strong>鸿蒙原生 · 简洁易用 · 开源自由</strong></p>

<p align="center">
  基于 mihomo 内核的 HarmonyOS 原生网络代理客户端（仅发布源码，暂不提供预编译安装包）。
</p>

<p align="center">
  <img src="https://img.shields.io/badge/HarmonyOS-6.1%2B-2673FA" alt="HarmonyOS 6.1+">
  <img src="https://img.shields.io/badge/ArkTS-ArkUI-2673FA" alt="ArkTS / ArkUI">
  <img src="https://img.shields.io/badge/mihomo-源码构建-blue" alt="mihomo 源码构建">
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-GPL--3.0-blue" alt="GPL-3.0"></a>
  <a href="https://github.com/hpyer/clashh"><img src="https://img.shields.io/github/stars/hpyer/clashh" alt="GitHub Stars"></a>
</p>

<p align="center">
  <a href="docs/guide/user-guide.md">使用指南</a> ·
  <a href="docs/build.md">构建指南</a> ·
  <a href="docs/architecture/technical-design.md">技术方案</a> ·
  <a href="docs/release-notes/">更新记录</a> ·
  <a href="https://github.com/hpyer/clashh/issues">反馈建议</a>
</p>

## 项目说明

ClashH 是一款基于 **mihomo** 内核的 HarmonyOS 原生网络代理应用，采用 ArkTS / ArkUI + NAPI 进程内内核架构，将安全、可靠与原生体验作为核心原则，源码、内核补丁与构建流程全部公开。

本仓库（[hpyer/clashh](https://github.com/hpyer/clashh)）由 [Hpyer](https://github.com/hpyer) 基于原作者 [LanceC417](https://github.com/LanceC417) 开源的 [LanceC417/clashh](https://github.com/LanceC417/clashh) 二次开发与维护，完整保留原作者署名与 GPL-3.0-only 开源许可。

## 界面预览

<p align="center">
  <img src="docs/screenshots/01-home.png" width="22%" alt="首页：连接、速率、分流模式与代理选择">
  <img src="docs/screenshots/03-config.png" width="22%" alt="配置：订阅、月流量与代理供应商">
  <img src="docs/screenshots/04-tools.png" width="22%" alt="工具：连接诊断、日志与设置">
  <img src="docs/screenshots/05-config-detail.png" width="22%" alt="配置详情：名称、订阅地址与保存">
</p>

<sub>以上为脱敏界面预览，实际效果以当前源码构建为准。</sub>

## 功能简介

- **鸿蒙原生体验**：原生导航、深浅色与中英文切换、1×2 桌面服务卡片快捷连接。
- **一站式首页**：连接控制、实时上下行与本次连接总量、出口 IP 检测、规则 / 全局 / 直连分段切换、代理组排序与一键全部测速。
- **配置与代理供应商**：支持远程订阅、多协议节点链接、本地 YAML 与扫码导入；展示单配置本机月流量、订阅自动检查状态及代理供应商用量。
- **连接诊断与隐私保护**：内置活跃连接详情、请求记录、脱敏日志、Geo 资源管理与本地密码加密备份恢复。

详细操作说明见 [使用指南](docs/guide/user-guide.md)，支持的配置格式与后台保活机制见 [技术方案与设计说明](docs/architecture/technical-design.md)。

## 本地开发依赖

| 依赖 | 要求 | 说明 |
| --- | --- | --- |
| 操作系统 | macOS（Apple Silicon / Intel）或 Windows（x64） | DevEco Studio 仅提供 macOS 与 Windows 版本（Windows 下运行 `.sh` 脚本需使用 Git Bash 或 WSL）；仓库路径必须为**纯 ASCII 字符**（避免 `hvigorw` 报错） |
| [DevEco Studio](https://developer.huawei.com/consumer/cn/deveco-studio/) | 支持 HarmonyOS API 26（SDK 26.0.0） | 提供 OHOS SDK、NDK、`hvigorw`、`ohpm`、`hdc` |
| [go-ohos](https://gitcode.com/openharmony-sig/ohos_golang_go) | OpenHarmony SIG Go 1.24+（支持 `arm64`） | 用于交叉编译 `libflclash.so`（见仓库 Releases） |
| [Go](https://go.dev/dl/) | 1.24+ | 运行宿主端 Go 单元测试 |
| [Node.js](https://nodejs.org/) | 24+ | 运行宿主端 ArkTS/TS 回归测试与官网开发 |
| [Python 3](https://www.python.org/downloads/) | 3.x | 生成 OHOS TUN 编译 overlay |
| 测试设备 | HarmonyOS 6.1（API 23+）ARM64 真机 | VPN / TUN 与桌面卡片需在真机验证（模拟器不支持） |

## 本地开发与调试步骤

### 1. 克隆仓库并初始化 mihomo 内核源码

```bash
git clone https://github.com/hpyer/clashh.git
cd clashh/proxy_core/src/flclash
./init_core.sh
```

脚本会按 `kernel/upstream.sh` 拉取锁定版本的 mihomo 源码并自动应用 `kernel/patches/*.patch`（离线环境可使用 `./init_core.sh local`）。

### 2. 编译原生内核（`libflclash.so`）

```bash
cd proxy_core/src/flclash
go mod download

export OHOS_NATIVE_HOME=/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/native
export GO_OHOS=/path/to/go-ohos
./build.sh arm64
```

> 执行 `./build.sh arm64` 前请先运行 `go mod download`，确保 `gvisor` / `sing-tun` 依赖已缓存到本地。编译产物输出至 `proxy_core/libs/arm64-v8a/libflclash.so`。

### 3. 准备工程配置与安装 ArkTS 依赖

返回仓库根目录：

```bash
# 仅在本地不存在时复制，切勿覆盖已有签名配置
test -f build-profile.json5 || cp build-profile.example.json5 build-profile.json5

# 安装 HarmonyOS 模块依赖（使用 DevEco Studio 自带 ohpm）
ohpm install --all
```

在 DevEco Studio 中打开项目，通过 **File → Project Structure → Signing Configs** 配置本机自动签名（`build-profile.json5` 已被 `.gitignore` 忽略，请勿提交签名材料）。

### 4. 构建、安装与真机调试

- **IDE 方式**：连接 ARM64 鸿蒙真机，在 DevEco Studio 顶部选择目标设备与 `entry` 模块，直接点击 **Run / Debug**。
- **命令行方式**：

```bash
export DEVECO_SDK_HOME=/Applications/DevEco-Studio.app/Contents/sdk

# 构建调试版 HAP（需已配置本机签名）
hvigorw --no-daemon --mode module -p product=development -p buildMode=debug assembleHap

# 安装并启动到已连接真机
hdc install -r entry/build/development/outputs/default/entry-default-signed.hap
hdc shell aa start -a EntryAbility -b cn.hpyer.clashh
```

仅验证无签名编译是否通过时，可执行：

```bash
hvigorw --no-daemon --mode module -p product=default -p buildMode=release assembleHap
```

### 5. 运行测试与提交前检查

```bash
# 1. 宿主端 ArkTS/TS 自动化回归测试（Node.js 24，220+ 用例）
node --test tools/*.test.mjs

# 2. Go 内核宿主单元测试
cd proxy_core/src/flclash && go test -count=1 . ./tunprobe

# 3. Python TUN overlay 测试
cd proxy_core/src/flclash && python3 -m unittest test_ohos_tun_overlay.py

# 4. Shell 语法与敏感信息检查
for f in scripts/*.sh proxy_core/src/flclash/*.sh; do bash -n "$f"; done
bash scripts/check-no-secrets.sh
```

### 6. 官网本地开发（可选）

```bash
cd website
npm install
npm run dev       # http://127.0.0.1:5173/
npm run build     # 产物输出至 website/dist/
```

更完整的环境排查与命令行签名安装流程见 [构建指南](docs/build.md) 与 [从 0 到真机安装指南](docs/guide/zero-to-device-install.md)。

## 延伸文档

- [技术方案与设计说明](docs/architecture/technical-design.md)（架构、后台保活与断线恢复、可靠性与安全设计、支持的配置格式）
- [架构概览](docs/architecture/overview.md) · [RPC 协议](docs/api/protocol.md) · [数据模型](docs/api/types.md) · [内核版本与补丁](kernel/README.md)
- [使用指南](docs/guide/user-guide.md) · [构建指南](docs/build.md) · [更新记录](docs/release-notes/)

## 开源许可与版权说明

ClashH 采用 **GPL-3.0-only** 开源许可发布。

- **当前维护者**：[Hpyer](https://github.com/hpyer)（[hpyer/clashh](https://github.com/hpyer/clashh)）
- **原作者与上游项目**：[LanceC417](https://github.com/LanceC417)（[LanceC417/clashh](https://github.com/LanceC417/clashh)）
- **上游社区贡献者**：[ArchieFu](https://github.com/ArchieFu)（[PR #1](https://github.com/LanceC417/clashh/pull/1)）、[KorionCN](https://github.com/KorionCN)（[PR #2](https://github.com/LanceC417/clashh/pull/2)）
- **致谢开源项目**：[mihomo](https://github.com/MetaCubeX/mihomo)、[ClashBox](https://github.com/xiaobaigroup/ClashBox) 等，详见 [LICENSE](LICENSE) 与 [第三方声明](NOTICE.md)。

> ClashH 仅为代理客户端，不提供任何代理服务或订阅；请依法合规使用，本软件不提供任何担保。
