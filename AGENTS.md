# AGENTS.md

面向在 **ClashH** 仓库中工作的 AI 编程代理的操作指南。

## 项目概览

ClashH 是一款基于 **mihomo** 内核（`Alpha` @ `f295ba6da4928af24f6f4c15f732e728b045db0a` + `kernel/patches/` 补丁）的 HarmonyOS 原生网络代理客户端（API 23+ / 目标 SDK 26.0.0，ARM64）。

### 仓库结构与架构

ClashH 采用四层原生架构（另含静态官网与宿主回归测试集）：

- **`entry/`**（HarmonyOS HAP，ArkTS / ArkUI）：主界面（`pages/`、`components/`、`viewmodel/`）、`EntryAbility`、核心服务（`VpnControlService`、`BackgroundKeeper`、`VpnRecovery`、`ProfileRepository`、`BackupService`）以及 1×2 动态桌面服务卡片（`entry/src/main/ets/widget/pages/ClashCard.ets`）。
- **`proxy_core/`**（HarmonyOS HAR，ArkTS + NAPI）：`ClashClient`（RPC 客户端）、`SocketProxyService`（基于 Unix Domain LocalSocket 与 NDJSON 分帧的 RPC 服务端）、`ClashVpnAbility`（`VpnExtensionAbility`），以及位于 `proxy_core/src/main/cpp/types/libflclash/` 的 NAPI `.d.ts` 声明。
- **`proxy_core/src/flclash/`**（Go 模块 `clashh/core`）：NAPI 桥接（`ohos-napi`）与 mihomo 内核封装，使用 `go-ohos` + OHOS NDK 交叉编译为 `proxy_core/libs/arm64-v8a/libflclash.so`。由于 HarmonyOS NEXT 禁止普通应用 `fork`/`exec` 自带二进制，内核以动态库形式在进程内运行。
- **`kernel/`**：上游 mihomo 版本锁定脚本（`upstream.sh`）、补丁（`patches/`）与内核说明（`kernel/README.md`）。上游内核源码（`proxy_core/src/flclash/core/`）由脚本拉取生成，不提交到 Git。
- **`tools/`**：宿主端 Node.js 24 自动化回归测试（`tools/*.test.mjs`），通过 Node 的 `stripTypeScriptTypes` 直接加载并测试真实 ArkTS/TS 模块。
- **`scripts/`**：仓库密钥与签名材料检查（`check-no-secrets.sh`）、发布标签一致性检查（`check-release-consistency.sh`）以及 GPL-3.0 内核源码打包脚本（`package-kernel-source.sh`）。
- **`website/`**：基于 Vue 3 + Vite 的静态产品官网（Node >= 22，部署于 Cloudflare Pages）。
- **`docs/`**：架构设计（`docs/architecture/overview.md`）、RPC 协议（`docs/api/protocol.md`）、构建指南（`docs/build.md`）以及从 0 到真机安装指南（`docs/guide/zero-to-device-install.md`）。

## 环境准备命令

### 前置依赖

- **DevEco Studio**（支持 HarmonyOS API 26 / SDK 26.0.0，提供 OHOS NDK、`hvigorw`、`ohpm`、`hdc`）
- **`go-ohos`**（OpenHarmony SIG Go 1.24+ 工具链，支持 `openharmony/arm64`），用于编译 `libflclash.so`
- **Go 1.24+**，用于运行宿主端 Go 单元测试
- **Node.js 24**，用于运行 `tools/*.test.mjs`
- **Python 3**，用于生成 OHOS TUN 编译 overlay
- **纯 ASCII 仓库路径**：若工作区路径包含中文等非 ASCII 字符，`hvigorw` 会报 `00306003 INVALID_PROJECT_PATH`。

### 1. 初始化锁定版本的 mihomo 内核源码

```bash
cd proxy_core/src/flclash
./init_core.sh
```

- 按 `kernel/upstream.sh` 拉取锁定提交，依次应用 `kernel/patches/*.patch`，并校验 `core/tunnel/statistic/request_notify.go` 中存在 `DefaultRequestNotify`。
- 离线替代方式（需在仓库根目录预先准备已打补丁的 `mihomo/` 目录）：`./init_core.sh local`。

### 2. 编译原生内核（`libflclash.so`）

```bash
cd proxy_core/src/flclash
go mod download
export OHOS_NATIVE_HOME=/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/native
export GO_OHOS=/path/to/go-ohos
./build.sh arm64
```

- **注意**：执行 `./build.sh arm64` 前必须先执行 `go mod download`。Python TUN overlay 脚本会通过 `go list -m -f '{{.Dir}}'` 查询 `gvisor`/`sing-tun` 源码路径，若模块未提前缓存到本地会导致构建失败。
- 产物路径：`proxy_core/libs/arm64-v8a/libflclash.so`（已被 Git 忽略）。
- 构建配方：`GOOS=linux GOARCH=arm64 CGO_ENABLED=1`、OHOS clang（`--target=aarch64-linux-ohos`）、`-buildmode=c-shared`、`-tags "ohos with_gvisor"`、`-gcflags="all=-N -l"`。

### 3. 准备 HarmonyOS 工程配置与 ArkTS 依赖

```bash
# 仅在 build-profile.json5 不存在时复制（切勿覆盖已有的本地签名配置）
test -f build-profile.json5 || cp build-profile.example.json5 build-profile.json5

# 安装 HarmonyOS 依赖（使用 DevEco Studio 自带的 ohpm）
ohpm install --all
```

若不先用 DevEco Studio 打开工程而直接命令行构建，需确认 `hvigor/hvigor-config.json5` 已存在（详见 `docs/guide/zero-to-device-install.md`）。

### 4. 安装官网依赖

```bash
cd website && npm install
```

## 开发工作流

### HarmonyOS 应用（ArkTS / UI）

为已连接的 HarmonyOS 真机构建调试版 HAP（需先在 DevEco Studio 的 **File → Project Structure → Signing Configs** 中配置本机签名）：

```bash
export DEVECO_SDK_HOME=/Applications/DevEco-Studio.app/Contents/sdk
hvigorw --no-daemon --mode module -p product=development -p buildMode=debug assembleHap
```

安装并启动到已连接的 ARM64 设备（以 `AppScope/app.json5` 中当前配置的 `bundleName` 为准）：

```bash
hdc install -r entry/build/development/outputs/default/entry-default-signed.hap
hdc shell aa start -a EntryAbility -b cn.hpyer.clashh
```

无签名验证工程能否通过编译（产出 `entry/build/default/outputs/default/entry-default-unsigned.hap`）：

```bash
hvigorw --no-daemon --mode module -p product=default -p buildMode=release assembleHap
```

### Go 内核修改

修改 `proxy_core/src/flclash/` 下代码后，先运行宿主端 Go 测试，再通过 `./build.sh arm64` 重新生成 `libflclash.so`，最后重新执行 `hvigorw ... assembleHap`。

### 官网本地开发

```bash
cd website
npm run dev       # http://127.0.0.1:5173/
npm run build     # 产物输出到 website/dist/
npm run preview
```

## 测试指南

CI 检查定义在 `.github/workflows/repo-checks.yml`。提交前应在本地运行对应测试集：

### 宿主端 ArkTS/TS 回归测试（Node.js 24）

```bash
# 运行全部宿主端回归测试（220+ 用例）
node --test tools/*.test.mjs

# 运行单个测试文件
node --test tools/clash-vpn-lifecycle.test.mjs

# 按测试名称过滤运行
node --test --test-name-pattern="backup" tools/*.test.mjs
```

### Go 内核宿主测试

需先通过 `./proxy_core/src/flclash/init_core.sh` 初始化 `proxy_core/src/flclash/core/`：

```bash
cd proxy_core/src/flclash
go test -count=1 . ./tunprobe

# 运行指定 Go 测试
go test -count=1 -run "TestName" .
```

### Python TUN Overlay 测试

需在 `proxy_core/src/flclash` 目录下执行，以便正常导入 `prepare_ohos_tun_overlay`：

```bash
cd proxy_core/src/flclash
python3 -m unittest test_ohos_tun_overlay.py
```

### Shell 语法与敏感信息检查

```bash
# 对仓库内所有 Shell 脚本做语法检查
for f in scripts/*.sh proxy_core/src/flclash/*.sh; do bash -n "$f"; done

# 只读检查签名材料与凭据（不输出任何密钥值）
bash scripts/check-no-secrets.sh

# 扫描完整 Git 历史（CI 使用）
bash scripts/check-no-secrets.sh --history
```

### 真机与 Hypium 测试

- Hypium 单元/设备测试位于 `entry/src/test/*.test.ets`、`entry/src/ohosTest/`、`proxy_core/src/test/*.test.ets` 和 `proxy_core/src/ohosTest/`。
- 宿主端测试和 HAP 编译通过**不能**替代真机验证；VPN/TUN 连通性、socket 保护、后台保活与桌面卡片效果必须在 HarmonyOS 真机上验证（模拟器不足以验证 VPN）。

## 代码规范与架构约束

- **单文件行数**：单源码文件控制在 1,000 行以内。
- **静态检查与严格模式**：
  - ArkTS / TypeScript：`code-linter.json5`（`@typescript-eslint/no-unused-vars: "warn"`）。
  - C / C++ / NAPI：`.clang-tidy` 与 `.clangd`。
  - 严格构建选项：`build-profile.example.json5` 中启用了 `caseSensitiveCheck: true`、`useNormalizedOHMUrl: true`。
- **多语言与主题**：
  - 代码注释优先使用中文，与周边代码风格保持一致。
  - 同步维护 `entry/src/main/resources/zh_CN` 与 `en_US` 字符串资源；语言名称按各语言自称显示。
  - 同步维护浅色（`base/element/color.json`）与深色（`dark/element/color.json`）主题色值。
- **双层配置清洗**：订阅与运行配置同时在 ArkTS（`entry/src/main/ets/utils/ConfigSanitizer.ts`）与 Go（`proxy_core/src/flclash/` 中的 `sanitizeRuntimeRawConfig`）两层清洗。严禁不可信订阅开启 `allow-lan`、额外入站监听、`dns.listen` 或破坏内置 fake-ip / DoH DNS 兜底策略。
- **配置操作租约**：`ProfileOperationLease` 统一协调 VPN 启动、配置切换、订阅更新与救援恢复，不得绕过租约直接修改配置或内核状态。
- **Socket 出站保护**：HarmonyOS 要求在启动转发监听前完成逐连接出站保护（`installSocketProtection` / `completeSocketProtection`），防止 VPN 路由环回。
- **TUN 路由策略**：`sing_tun` 必须始终保持 `AutoRoute: false`，路由交由 HarmonyOS 系统 VPN 框架管理。
- **桌面服务卡片（`ClashCard.ets`）**：运行在独立的系统 FRS 渲染进程（`isDynamic: true`，`supportDimensions: ["1*2"]`），不可导入应用模块、不可读取 `AppStorage`、不可直接调用 `ClashClient`；只能通过 `postCardAction`（`call` / `router`）与原始类型 `FormBindingData` 交互。

## 构建验证与发布

### 校验内核产物

```bash
SO=proxy_core/libs/arm64-v8a/libflclash.so
file "$SO"                                           # 应为 ELF 64-bit LSB shared object, ARM aarch64
go version -m "$SO"                                  # 核对 clashh/core、linux/arm64、c-shared、ohos,with_gvisor
nm -D --defined-only "$SO" | grep InitializeModule   # JS NAPI 方法由入口动态注册，不体现为 ELF 符号
```

### 版本一致性与 GPL-3.0 源码打包

```bash
# 查看 AppScope 版本与最近标签的信息性对比
bash scripts/check-release-consistency.sh

# 严格标签校验（用于 .github/workflows/release-tag-check.yml）
bash scripts/check-release-consistency.sh --tag v0.2.0 --require-worktree-match

# 分发基于公开源码构建的 HAP 时，打包对应 mihomo 与封装源码以满足 GPL-3.0 要求
./scripts/package-kernel-source.sh <版本号>
# 输出：dist/clashh-kernel-src-<版本号>.tar.gz
```

### 官网部署

Cloudflare Pages 直接以 `website/` 为根目录构建，构建命令 `npm ci && npm run build`，输出目录 `dist`。

## 安全注意事项

- **严禁提交签名材料或敏感信息**：`build-profile.json5`、`.sign/`、证书、密钥库（`.p12`、`.cer`、`.p7b`、`.csr`）、口令、华为账号 token、订阅链接、节点凭据及原始日志均须保留在本地且不被 Git 跟踪。
- **保持模板干净**：`build-profile.example.json5` 中的 `signingConfigs` 必须始终保持为 `[]`。
- **禁止日志泄露**：不要在日志或测试输出中打印订阅链接/token、节点密码、JWT 或 accessToken。
- **离线加密备份恢复**：`BackupService` / `BackupCrypto` 使用 HarmonyOS `CryptoArchitectureKit`（AES-256-GCM + PBKDF2-SHA256），恢复操作必须在 VPN 断开且经用户明确确认后才可执行。
- **诊断隐私白名单**：`DiagnosticSnapshot` 采用固定字段白名单，不得包含原始日志、订阅地址、节点信息或目标主机地址。

## 提交与 Pull Request 规范

- 提交信息遵循 Conventional Commits（可选作用域），例如 `feat(ui): ...`、`fix(global): ...`、`perf(startup): ...`、`chore(ui): ...`、`build(kernel): ...`、`docs(website): ...`。
- 提交或发起 PR 前，确保以下检查全部通过：
  1. `for f in scripts/*.sh proxy_core/src/flclash/*.sh; do bash -n "$f"; done`
  2. `bash scripts/check-no-secrets.sh`
  3. `node --test tools/*.test.mjs`
  4. `cd proxy_core/src/flclash && go test -count=1 . ./tunprobe`
  5. `cd proxy_core/src/flclash && python3 -m unittest test_ohos_tun_overlay.py`（修改 TUN overlay 相关代码时）
- 确认 `git status --short` 未包含应忽略的本地/构建产物（`build-profile.json5`、`hvigor/`、`proxy_core/libs/`、`proxy_core/src/flclash/core/`、`entry/build/`）。
