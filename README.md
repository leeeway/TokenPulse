<div align="center">

# ⚡ TokenPulse

**Native macOS Menu Bar & CLI Real-Time AI Token, Prompt Cache & Quota Monitor**  
**原生 macOS 状态栏与终端 AI 产品上下行 Token、缓存命中率及配额实时监控插件**

[![Platform](https://img.shields.io/badge/platform-macOS%2014%2B-blue?logo=apple)](https://github.com/leeeway/TokenPulse)
[![Swift](https://img.shields.io/badge/Swift-6.0-orange?logo=swift)](https://swift.org)
[![License: MIT](https://img.shields.io/badge/License-MIT-green.svg)](LICENSE)
[![PRs Welcome](https://img.shields.io/badge/PRs-welcome-brightgreen.svg)](https://github.com/leeeway/TokenPulse/pulls)

</div>

---

## 下载 / Downloads

[项目官网 / Website](https://lwblog.cn/projects/tokenpulse/) · [全部项目 / All projects](https://lwblog.cn/projects/)

- [macOS Apple Silicon · 0.2.11 Preview](https://github.com/leeeway/TokenPulse/releases/tag/mac-v0.2.11)：macOS 14+，包含应用压缩包与 SHA-256 校验文件。
- [Windows x64 · 0.5.9 Preview](https://github.com/leeeway/TokenPulse/releases/tag/windows-v0.5.9)：Windows 11 x64，独立 Windows 客户端及校验文件。

预览包尚未获得 Apple 公证或 Windows 代码签名，请阅读对应版本说明。Windows 使用与构建说明见 [windows/README.md](windows/README.md)。个人网站集成源码与部署说明见 [integrations/lwblog](integrations/lwblog/README.md)。

---

## ✨ Why TokenPulse? / 为什么做这个项目？

重度 AI 开发者每天同时在 Mac 上运行 **Claude Code、OpenAI Codex、Google Antigravity、Cursor、Ollama** 等多个 AI 编程与对话工具，却常常面临三大痛点：
1. **黑盒焦虑**：不知道当前会话实时消耗了多少上下行 Token，也不清楚距离 5 小时 / 7 天 Rate Limit 配额上限还有多远。
2. **上下文膨胀无感知**：Agent 工具 90% 的 Token 来自上下文读取，缺少直观的 **Cache Hit Ratio（缓存命中率）** 监控来判断上下文是否被有效缓存。
3. **订阅回本难量化**：每月支付 $20 / $200 的 Pro/Max 订阅，到底相当于消耗了价值多少美金的官方 API Token？

**TokenPulse** 采用 **100% Local-First（纯本地零隐私泄露、零 HTTPS 证书侵入）** 的混合适配器架构，常驻 macOS 顶部状态栏并提供极客向 `tokenpulse` 终端仪表盘。

---

## 🚀 Key Features / 核心特性

- **📊 状态栏实时跳字 (Menu Bar Live Ticker)**
  - 首次使用默认「最低剩余配额（紧凑）」。也可选择「固定显示 Codex 5 小时配额」、「总 Token + 等效美金」、「上下行 Token」、「仅显示 API 价值」或「仅图标（最省空间）」。
- **🔌 多 AI 产品零侵入自动采集 (Zero-Config Read-Only Local Adapters)**
  - **Claude Code**：只读解析 `~/.claude/projects/**/*.jsonl`，精确提取 `input_tokens`、`cache_creation_input_tokens`、`cache_read_input_tokens`、`output_tokens`。
  - **OpenAI Codex**：只读解析 `~/.codex/sessions/**/*.jsonl`，提取上下行 Token、推理 Token (`reasoning_output_tokens`)，以及 **5 小时 & 7 天滚动窗口 Rate Limit 百分比配额进度条**。
  - **Google Antigravity / Gemini**：只读解析 `~/.gemini/antigravity/brain/**/.system_generated/logs/transcript.jsonl` 的每步 Planner 上下行与缓存 Token。
  - **Ollama 本地大模型**：只读查询本地 `127.0.0.1:11434/api/ps`，监控正在运行的本地模型与显存占用。
  - **自定义工具扩展 (`~/.tokenpulse/custom_events.jsonl`)**：任何自定义脚本、Hook 或第三方 Agent 只需向本地 JSONL 文件追加一行计数即可纳入统计，**零端口监听、零网络代理**。
- **💰 缓存命中率透视与「白嫖订阅回本」计算器 (Subscription ROI)**
  - 使用版本化的 `compat-v1` 内置兼容费率估算缓存节省和等效 API 金额，支持复制分享摘要；未知型号使用明确标注的回退费率，不代表实时官方价格或实际账单。
- **🔥 防爆表熔断预警 (High Burn-Rate Alert)**
  - 当后台 Agent 5 分钟内高频消耗超过阈值时，状态栏图标自动切换为火焰预警并高亮提示。
- **Codex 配额账本与周报（Mac 0.2.0 / Windows 0.5.0）**
  - 从「配额账本」打开独立窗口，查看本轮周周期、90 天历史及自定义时段，主面板继续保持精简。
  - Mac 和 Windows 的账本历史页分别显示近 30 天从本机 Codex 日志观测到的 5 小时和周配额重置次数。
  - 主面板与账本使用同一份原生配额观测。重置到点先显示「待更新」并刷新日志，新记录写入后再显示余额。
  - 紧凑样式在菜单栏直接显示 Codex 最低有效剩余配额，例如 `21%`。剩余 20% 或以下时显示红色感叹号。悬停可查看重置时间。可从「状态栏样式」开启低额度系统通知，默认关闭，每个窗口每个周期最多一次。
  - 固定 5 小时样式显示如 `5h 91%`，到期等待新读数时显示 `5h —`，悬停可查看配额状态和重置时间。实时面板在应用运行期间保留同一可读日志来源中已确认的较新配额，避免日志轮转后倒退到旧周期。
  - 周周期来自日志明确给出的 10080 分钟窗口和重置时刻；起点标注为推定，重置后无新观测时等待更新，不自动归零。
  - 账本仅统计原生 Codex 日志；自定义 JSONL 的 Codex 事件不会混入。100% 配额记录之后的真实用量继续计入，推理已含于输出。
  - 一键导出离线 HTML 与 UTF-8 BOM CSV，包含模型、每日明细和费率版本，不含正文、会话 ID 或本地日志路径。导出报告是点击时冻结的快照，可用浏览器打印为 PDF。
  - 本地仅保留近 90 天的周期数字摘要，可清空历史或从现存日志重建；不会删除原始日志和手动导出的报告。Mac 账本位于 `~/Library/Application Support/TokenPulse/ledger`，Windows 位于 `%LOCALAPPDATA%\TokenPulse\ledger`。
- **Mac 低功耗刷新**
  - 文件变更通过 FSEvents 合并触发刷新，连续写入最多每 4 秒扫描一次；后台每 30 秒补扫，唤醒后重新检查目录。首次启动仍需读取现存日志。
  - 展开状态栏面板立即刷新；面板可见时每 4 秒从内存更新统计，关闭后停止这项显示刷新。后台继续维护菜单栏数字与账本。
  - Claude、Codex、Antigravity 与自定义 JSONL 按字节偏移增量读取，保留未完成行；截断、替换或检测到改写时重新解析。未变化的文件复用缓存，来源没有变化时复用事件排序。
  - Ollama 自动查询成功后最短间隔 15 秒；失败后按 30 秒、60 秒退避。手动刷新和展开面板可立即重试。
- **配额重置时间与精简明细（Mac 0.1.1）**
  - 配额进度条下直接显示本地重置日期、时间；到期后显示“待更新”，缺失时明确提示。仅展示日志中的时间，不推算额度已恢复。
  - 状态栏面板按最近活跃时间展示最多 3 个产品，完整总量、CLI 与 JSON 输出仍包含全部产品。
- **刘海屏紧凑显示**
  - 紧凑样式通常只占一个百分比的宽度。也可手动选择「仅图标（最省空间）」。升级时保留已保存的样式。
  - 悬停查看当前周期、Token 与估算金额；点击打开完整面板。可在底部「状态栏样式」中切换。
  - macOS 仍可能在空间不足时隐藏菜单栏项目；可在外接屏上按住 Command 将图标拖向右侧，再切回内置屏。
- **费用依据与 CLI 配额（Mac 0.1.3）**
  - CLI 使用日志记录的配额窗口、重置时间和套餐；缺失套餐显示未知。
  - 金额标注为 `compat-v1` 内置兼容估算，悬停查看每百万 Token 费率及模型是否精确匹配内置条目。未知模型明确提示回退；现有费率和统计金额保持兼容，这不是实时官方报价或实际账单。
- **刷新可靠性与偏好记忆（Mac 0.1.2）**
  - 快速切换周期时，后台旧结果不会覆盖最新选择；日志扫描与 Ollama 查询并行，先展示日志统计。周期和状态栏样式保存到当前应用的 UserDefaults，重启后恢复，首次使用默认“今日”。
  - 重置时间同时显示剩余时长和本地时刻；到期只提示“待更新”，不推算服务端额度。配额在同一日志文件内按记录时间选择最新值。
  - 原生日志缺失或无效的用量时间仅计入“全部”，不进入日历周期、趋势和实时告警。面板会提示时间未知记录数；自定义 JSONL 的必填字段和编码格式保持兼容。
  - 底栏显示最近扫描时间，标题区区分读取中、LIVE、需检查和超过 75 秒未成功扫描的状态。悬停可查看默认日志目录的访问问题、时间未知记录和 Ollama 状态；尚未创建的工具目录不当作错误。该检查不代表逐行验证第三方日志。

---

## 🏗️ Architecture / 架构设计

```mermaid
flowchart LR
    subgraph LocalLogs["本地零侵入只读数据源 (Read-Only Local Files)"]
        CC["Claude Code\n~/.claude/projects/**/*.jsonl"]
        CX["OpenAI Codex\n~/.codex/sessions/**/*.jsonl"]
        AG["Antigravity\n~/.gemini/antigravity/brain/**"]
        OL["Ollama Engine\n127.0.0.1:11434/api/ps"]
        CF["Custom JSONL\n~/.tokenpulse/custom_events.jsonl"]
    end

    subgraph Core["TokenPulseCore (Swift 6)"]
        AD["ProviderAdapter Protocol\nIncremental JSONL Tail Cache"]
        PE["PricingEngine\nAPI Cost & Cache Savings"]
        UC["UsageCollector\nToday / 7D / 30D / All Aggregator"]
    end

    subgraph Surfaces["展示层 (Surfaces)"]
        MB["macOS MenuBar App\n(SwiftUI MenuBarExtra)"]
        CLI["Terminal CLI\n(tokenpulse --all / --json)"]
    end

    CC & CX & AG & OL & CF --> AD
    AD --> PE --> UC
    UC --> MB & CLI
```

---

## 🔒 Security & Privacy / 安全原理（为什么不需要安装 CA 证书、也不做网络代理？）

很多开发者会好奇：**“TokenPulse 是怎么监控 Claude / Codex / Gemini 的 Token 消耗的？需要安装 CA 根证书抓包或配置本地代理网关吗？会不会有证书或 API Key 泄漏风险？”**

**答案是：完全不需要安装任何 CA 证书，不启动任何代理网关，也不做任何 HTTPS 流量劫持（Zero MITM、Zero Proxy、Zero Port Listener）。**

### 1. 传统「CA 证书抓包/代理网关」vs. TokenPulse「旁路元数据只读解析」

| 对比维度 | ❌ 传统 HTTPS 代理抓包方案 (MITM Proxy / Gateway) | ✅ TokenPulse 零侵入旁路只读架构 |
| :--- | :--- | :--- |
| **工作原理** | 在系统钥匙串安装自签名 **Root CA 根证书**，或将 `ANTHROPIC_BASE_URL` 指向本地代理网关劫持 TLS 流量 | 直接**只读解析**各 AI 客户端在本地磁盘生成的官方会话元数据日志（`.jsonl`）中的数字统计字段 |
| **CA 私钥泄漏风险** | **极高**：本地必须保存 CA 私钥以动态签发证书；一旦私钥被恶意脚本读取，全机所有网站（网银、GitHub、企业内网）HTTPS 均可被静默伪造 | **零风险**：完全不生成、不安装、不接触任何 CA 证书或系统钥匙串（`Keychain`） |
| **本地端口暴露面** | 必须常驻监听代理端口，存在被网页跨站请求（CSRF/CORS）探测的风险 | **零监听端口**：`TokenPulse` 不开启任何 TCP/HTTP 服务端监听端口（`lsof` 零端口占用） |
| **API Key 暴露面** | 代理进程内存中明文流转 `Authorization: Bearer sk-...` 密钥 | **零接触**：本地日志中不含 API Key，TokenPulse 永不触碰任何鉴权凭据 |
| **代码与 Prompt 隐私** | 全量对话正文与源码片段必须经过代理层解密 | **只读数字，不读正文**：解析器仅提取 `input_tokens`、`cache_read_input_tokens`、`output_tokens` 等整型计数器，丢弃对话内容 |
| **网络连接稳定性** | 破坏客户端 Certificate Pinning（证书固定），常导致断连、限流或账号风控 | **100% 原生直连**：AI 客户端与官方服务器保持原生端到端 TLS 加密通信，TokenPulse 仅在旁路读取文件变更 |

### 2. 四重本地安全保障（Defense-in-Depth）
1. **100% 离线与零监听端口**：不开启任何本地 HTTP/TCP 监听服务，没有任何外网请求或遥测上报。
2. **零第三方依赖（Zero Supply-Chain Risk）**：[`Package.swift`](Package.swift) 不引入任何第三方开源库，100% 基于 Apple 官方原生 `Foundation`、`SwiftUI` 构建，彻底杜绝第三方依赖投毒。
3. **严格的权限收敛**：本地自定义事件目录 `~/.tokenpulse` 强制采用 `0700` 权限，数据文件强制采用 `0600`（仅当前系统用户可读写）。
4. **代码极简可审计**：全项目仅 4 个核心源文件（位于 [`Sources/TokenPulseCore/`](Sources/TokenPulseCore)），共约 1,200 行纯 Swift 代码，5 分钟即可完成全量源码白盒审计。

---

## 📦 Quick Start / 快速开始

### 1. 编译打包 macOS 状态栏应用与 CLI

环境要求：**macOS 14.0+**，Xcode Command Line Tools (**Swift 6.0+**)。

```bash
git clone https://github.com/leeeway/TokenPulse.git
cd TokenPulse

# 一键编译 Release 版本并生成 macOS 原生 .app 应用包
chmod +x scripts/build-app.sh
./scripts/build-app.sh

# 启动 macOS 顶部状态栏应用
open dist/TokenPulse.app
```

### 2. 使用终端命令行工具 (`tokenpulse`)

```bash
# 查看近 30 天各 AI 工具上下行 Token 与等效 API 价值面板
./dist/tokenpulse --30d

# 查看全部历史汇总
./dist/tokenpulse --all

# 查看今日实时统计
./dist/tokenpulse --today

# 输出单行状态（适合嵌入 tmux / SketchyBar / BitBar / Raycast）
./dist/tokenpulse --status-bar

# 导出标准 JSON 结构
./dist/tokenpulse --json
```

### 3. 接入 Antigravity CLI 配额（可选）

将以下 `statusLine` 属性合并到 `~/.gemini/antigravity-cli/settings.json`，把命令中的路径改为实际安装位置。如果已经配置自定义状态行，请先备份旧命令；此配置使用 TokenPulse 作为自定义状态行，并保留 CLI 内置状态行。[Google 官方状态行文档](https://antigravity.google/docs/cli/statusline/)

```json
{
  "statusLine": {
    "type": "command",
    "command": "\"/Applications/TokenPulse.app/Contents/Helpers/tokenpulse\" --antigravity-statusline",
    "stack_with_default": true
  }
}
```

在 TokenPulse 的「状态栏样式」菜单中打开「在 Antigravity 输入框内展示」即可启用。它只在 Antigravity 桌面窗口处于前台时贴靠在输入框底部工具栏内，以紧凑浅色胶囊样式展示 5 小时 / 周最低剩余比例与 Antigravity 近 5 分钟的 Token 均速（`5m … tok/s`，按输入和输出计数）。点击后可向上展开查看各配额池和重置时间，再点可收起，明细里也能直接关闭。使用「允许定位 Antigravity 输入框」可以选择授予 macOS 辅助功能权限，以便精准贴靠输入框位置；TokenPulse 仅读取界面几何信息，不读输入内容。[Windows 接入说明](windows/README.md#antigravity-cli-配额可选)

配额属于最近一次写入状态行的 CLI 账号，桌面客户端的 Token 用量仍来自本机日志。TokenPulse 只落盘配额池、余量、时间和从账号邮箱生成的短标记。Mac 端监听本地快照变化。胶囊或总览可见时，每约两秒检查一次快照的文件属性，漏掉文件事件时也能读到新快照。超过五分钟未同步时，仍可显示的余额会标为「上次同步」。5 小时配额到达重置时间后，菜单栏面板和胶囊会显示「待更新」，此时仍可显示的周余额标为「上次同步」，直到收到新数据。服务端更新由官方 CLI 提供。用 `/statusline disable` 可停止同步，需要删除快照时清理 `~/Library/Application Support/TokenPulse/antigravity-quota.json`。

CLI 暂时没有返回配额时，保留上一份读数及其原始时间。收到明确的新账号标记时切换账号，新账号从自己的配额记录开始显示。

---

## 🧩 Adding a New Provider Adapter / 贡献新适配器

TokenPulse 采用极简的模块化协议设计。只需实现 `ProviderAdapter` 协议（位于 [`Sources/TokenPulseCore/Adapters.swift`](Sources/TokenPulseCore/Adapters.swift)），不到 50 行代码即可支持一个新的 AI 客户端：

```swift
public protocol ProviderAdapter: Sendable {
    var provider: AIProvider { get }
    func scan() -> AdapterScanResult
}
```

欢迎提交 PR 扩展更多本地 AI 工具（如 Cline、Roo Code、Windsurf、Aider、OpenCode、ChatBox 等）！

---

## 🧪 Running Tests / 运行测试

```bash
swift test
```

---

## 📄 License

This project is licensed under the [MIT License](LICENSE).
