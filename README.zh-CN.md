# LocalUsage

<p align="center">
  <a href="README.md">English</a> | <strong>简体中文</strong>
</p>

<p align="center">
  <img src="docs/assets/hero-banner.jpg" alt="LocalUsage — 离线优先的原生 macOS AI 用量追踪工具" width="100%" />
</p>

一款轻量级、**离线优先**的原生 macOS SwiftUI 桌面应用，用于统计本机 **Claude（多账号）**、**OpenAI Codex（多目录）**、**OpenCode**、**Antigravity / AGY（多目录 / 多账号）** 与 **Cursor** 的 AI 用量与预估费用 —— 灵感来自 [OpenUsage](https://github.com/robinebers/openusage)。

全部用量统计均在本机只读扫描完成——同时支持只读查看 Claude 与 AGY 的 5 小时 / 周限额（绝不刷新 OAuth Token、绝不修改钥匙串）、可撕页每日用量日报与轻量级菜单栏面板，无 Electron / WebView 内存开销。

## 界面截图

### 全部用量总览
类 OpenUsage 风格的中性卡片布局搭配各平台官方品牌图标，聚合全部已启用本地数据源的 2×2 核心指标卡片、近 30 天活动柱状条、胶囊分段筛选器（`7 天` / `30 天` / `90 天`）、交互式消耗曲线与 Token 构成。

<p align="center">
  <img src="docs/assets/zh/screenshot-overview.png" alt="LocalUsage 全部用量总览" width="100%" />
</p>

### 单账号明细、实时限额与悬浮提示
支持只读展示 Claude 与 AGY 的 5 小时 / 周限额剩余百分比与重置倒计时，搭配单账号指标卡片、交互式消耗曲线（柱+曲线 / 每日曲线 / 累计曲线 / 柱状图）、零抖动悬浮提示、滚动友好的被动悬停追踪、Token 构成条与可排序的按模型明细表。

<p align="center">
  <img src="docs/assets/zh/screenshot-detail.png" alt="LocalUsage 单账号明细、实时限额与悬浮提示" width="100%" />
</p>

### 每日用量日报（可撕日历封面 & 用量小票）
支持拖动、触控板双指轻扫、滚轮或直接点击撕开桌面日历封面（含当日主题与开发者黄历「宜 / 忌」），展开热敏小票风格的今日总结——对比今日与昨日的 Token / 费用 / 请求变化、最爱模型与主力工具、近 7 天趋势图、连续活跃天数、缓存命中率与输出/输入比；可配合每日定时系统通知（默认 18:00）。

<p align="center">
  <img src="docs/assets/zh/screenshot-daily-report-cover.png" alt="LocalUsage 每日用量日报 — 可撕日历封面" width="44%" valign="top" />
  &nbsp;&nbsp;&nbsp;
  <img src="docs/assets/zh/screenshot-daily-report-receipt.png" alt="LocalUsage 每日用量日报 — 今日用量小票" width="44%" valign="top" />
</p>

### 菜单栏面板（概览 & 全部汇总）
可选配的紧凑型 macOS 菜单栏弹窗，支持在菜单栏自定义显示今日 **金额** 或 **Token**，弹窗内提供 **概览**（今日费用与 Token 汇总、近 30 天总览与今日活跃数据源占比环）与 **全部汇总**（按平台分组的胶囊进度条卡片及内嵌 Claude / Codex / AGY 5 小时与周限额条，拖动平台标题即可调整分组顺序）双视图切换，并可一键刷新或打开桌面主仪表盘。

<p align="center">
  <img src="docs/assets/zh/screenshot-menubar-overview.png" alt="LocalUsage 菜单栏面板 — 概览" width="44%" valign="top" />
  &nbsp;&nbsp;&nbsp;
  <img src="docs/assets/zh/screenshot-menubar-sources.png" alt="LocalUsage 菜单栏面板 — 全部汇总" width="44%" valign="top" />
</p>

### 设置、日报推送、多账号目录与本地缓存
支持**中文 / English** 实时无重启切换、**跟随系统 / 浅色 / 深色**外观切换、灵活的自动刷新间隔（30 秒至 24 小时、自定义分钟数或仅手动刷新）、菜单栏开关与金额/Token 指标切换、每日日报定时推送配置、自动发现与自定义本地目录、本地 SQLite 增量索引库、Cursor 离线 CSV 导入、按需更新模型定价快照及自定义模型本地单价。

<p align="center">
  <img src="docs/assets/zh/screenshot-settings.png" alt="LocalUsage 设置与多账号目录管理" width="100%" />
</p>

## 离线优先架构

<p align="center">
  <img src="docs/assets/feature-offline.jpg" alt="LocalUsage 离线优先架构" width="100%" />
</p>

## 核心特性

- **离线优先的本地扫描**：基于系统 `libsqlite3` + SwiftUI + Swift Charts 纯只读扫描本机 JSONL 日志与 SQLite 数据库；零第三方依赖、零遥测上报。
- **Claude、OpenAI Codex 与 Antigravity (AGY) 限额查看**：
  - 在单账号明细页与菜单栏「全部汇总」卡片中直观展示剩余百分比进度条与实时重置倒计时（支持 Claude 5 小时、周限额、Sonnet/分模型周限额，Codex 5 小时、周限额，以及 AGY Gemini 5 小时、Gemini 周限额、Argon 周限额）。
  - 菜单栏「全部汇总」卡片还会显示 OpenAI 与 Anthropic 发放的重置卡：已登录账号有几张、各自何时到期。仅展示，LocalUsage 不会替你使用；Claude 的重置卡最多每小时查询一次。
  - 通过 `/usr/bin/security` 与本地凭据文件严格只读读取，绝不刷新或轮换 OAuth Token，绝不回写 macOS 钥匙串或 `.credentials.json`。
  - 内置美国 IP 区域检测（优先 `cloudflare.com/cdn-cgi/trace`，失败自动回退 `ipinfo.io` / `api.country.is`）：当公网 IP 不在美国或检测失败时自动跳过限额请求并给出明确原因。
- **每日用量日报与定时通知**：
  - 专属「今日日报」页面，采用可撕页日历封面（支持拖拽、触控板滑动、滚轮或点击）与热敏小票风统计面板（今日 vs 昨日增减、今日最爱模型与工具、近 7 天趋势、连续活跃天数、缓存命中率与输出/输入比）。
  - 支持自定义每日推送时间（默认 18:00），每天最多推送一次，并在开机或唤醒后自动补发错过的日报；点击通知即可直达并重播今日撕页。
- **中英双语界面（中文 / English）**：首次启动自动跟随 macOS 系统语言，支持在「设置 → 常规」中随时一键切换中英文，无需重启即时生效。
- **自动化与按需模型定价更新**：
  - 每日 GitHub Actions 工作流（`.github/workflows/sync-pricing.yml`）自动从 **LiteLLM** 与 **models.dev** 聚合最新模型价格到 `pricing_litellm_snapshot.json`。
  - 设置页提供可选的 **「立即更新定价」** 按钮，仅在手动点击时拉取最新快照到本地缓存（平时严格离线），且本地自定义模型单价始终优先。
- **Claude（多账号）**：
  - 自动发现 `~/.claude`、`~/.claude-*`（如 `~/.claude-work`）与 `~/.config/claude`。
  - 精确区分 `input`、`output`、`cache_read`、`cache_write (5m/1h)`，支持流式分片去重、`advisor_message` 归因、多账号隔离与只读 5 小时 / 周限额查看。
- **OpenAI Codex（多目录）**：
  - 自动发现 `~/.codex` 与 `~/.codex-*`，读取 Codex CLI、IDE 插件与桌面端写入的会话日志（含已归档会话），按模型统计未缓存输入、缓存读写与输出 Token。
  - 按响应 ID 去重，会话归档或移动后不会重复计数；兼容仅含 `token_count` 事件的旧版日志；Priority（Fast）请求按 Fast 单价估算。
  - 默认显示 Codex 写入本地日志的最新限额并标注记录时间，无需登录与联网；在设置中勾选「显示限额」并登录 ChatGPT 后，改为实时查询该账号的 5 小时 / 周限额（例如你在 OpenCode 中使用的账号）。
- **OpenCode**：
  - 自动发现 `~/.local/share/opencode`，只读取 `opencode*.db` 中各条回复的 Token、费用与模型字段（兼容 opencode 1.x 与 2.x 的数据表），推理 Token 计入输出。
  - 会话分叉或数据迁移产生的副本只计一次；在 opencode 中删除会话后仍保留其用量；`claude-agent` 的回复已写入 Claude 自身日志，因此跳过以免重复计数。
  - 优先采用 opencode 记录的费用；订阅用量记录为 $0，与 Claude、Codex 一样按价格表估算；`-free` 免费模型保持 $0。
- **Antigravity / AGY（多目录 / 多账号）**：
  - 自动发现 `~/.gemini/antigravity*` 下包含 `conversations/*.db` 的目录（`antigravity`、`antigravity-cli`、`antigravity-ide`），并支持在设置中添加任意自定义目录。
  - WAL 安全的只读 SQLite 扫描，兼容旧版内嵌时间戳与新版 `steps.metadata` UUID 关联时间戳的 Protobuf 解码，并支持只读查看 Gemini 5 小时 / 周限额与 Argon 周限额。
  - 完整保留尚未公开定价的新模型（如 `gemini-4-neon`、`gemini-4-hydrogen`）的 Token 统计，并支持配置本地参考单价。
- **Cursor（离线统计 + 可选本地 CSV）**：
  - 读取 `~/.cursor/projects/*/agent-transcripts/**/*.jsonl`（估算 Token 与会话数）、`~/.cursor/ai-tracking/ai-code-tracking.db`（精确模型分布、请求数与 Commit AI 占比）以及 `state.vscdb` 中带索引的 `ItemTable` 每日采纳代码行数（绝不全表扫描 `cursorDiskKV`）。
  - 支持一键本地导入从 Cursor Dashboard 导出的 Usage Events CSV（零网络请求、自动去重合并）。
- **原生 macOS 桌面仪表盘与可选菜单栏面板**：
  - 标准 macOS 桌面窗口（Dock + Cmd+Tab）搭配可选的 OpenUsage 风格菜单栏弹窗（支持切换菜单栏显示金额或 Token、今日费用/Token 概览占比环与内嵌限额条的按平台分组卡片），集成各平台官方品牌图标、浅色 / 深色 / 跟随系统外观、灵活的自动刷新间隔（30 秒至 24 小时 / 自定义 / 仅手动）、默认 30 天统计窗口（`7 天` / `30 天` / `90 天`）、2×2 KPI 卡片、交互式 Swift Charts **消耗曲线**（每日曲线、累计爬坡曲线、柱+曲线叠加、多账号对比曲线、零抖动悬浮提示与平滑滚轮体验）、胶囊 Token 构成条与可排序的按模型明细表。

## 运行环境

- macOS 14.0+（Sonoma 及以上）
- Xcode 或 Swift Command Line Tools

## 构建与打包 `.app`

```bash
# 运行单元测试
swift test

# 构建 Release 可执行文件并打包 dist/LocalUsage.app
bash scripts/build-app.sh

# 构建并同时生成 dist/LocalUsage-<ver>-<arch>.dmg (+ .sha256)
bash scripts/build-app.sh --dmg

# 构建并安装到 ~/Applications/LocalUsage.app（可使用 --install-dir /Applications 安装到系统目录）
bash scripts/build-app.sh --install

# 构建、安装并立即启动
bash scripts/build-app.sh --install --open

# 手动从 LiteLLM + models.dev 同步内置定价快照
python3 scripts/sync-pricing.py
```

向 `main` 分支推送代码变更会自动触发 `.github/workflows/build-dmg.yml` 运行测试、按 Conventional Commits 自动递增语义化版本号（`v1.0.0` → `v1.0.1` / `v1.1.0` / `v2.0.0`）、构建 `.dmg` 并发布**全新的正式 GitHub Release**（完整保留所有历史版本；纯文档变更与每日自动定价同步提交会自动跳过）。同时也支持手动推送 `v*` 标签或通过 `workflow_dispatch` 手动触发发布。

> **仅安装 macOS Command Line Tools（无 Xcode.app）的用户注意**：当 CLT 的 `MacOSX27.0.sdk` 缺少 `SwiftUIMacros` 时，`scripts/build-app.sh` 会自动切换至 `MacOSX26.5.sdk` 完成编译。

## 本地数据源（只读）

| 平台 | 默认扫描路径 |
| :--- | :--- |
| Claude | `~/.claude/projects/**/*.jsonl`, `~/.claude-*/projects/**/*.jsonl`, `~/.config/claude/projects/**/*.jsonl` |
| OpenAI Codex | `~/.codex/{sessions,archived_sessions}/**/*.jsonl`, `~/.codex-*/{sessions,archived_sessions}/**/*.jsonl` |
| OpenCode | `~/.local/share/opencode/opencode*.db` |
| Antigravity (AGY) | `~/.gemini/antigravity*/conversations/*.db`（以及设置中添加的自定义目录） |
| Cursor | `~/.cursor/projects/*/agent-transcripts/**/*.jsonl`, `~/.cursor/ai-tracking/ai-code-tracking.db`, `~/Library/Application Support/Cursor/User/globalStorage/state.vscdb`（仅读取 `ItemTable`） |

应用配置、本地 SQLite 增量索引库与可选导入的 Cursor CSV 缓存仅保存在本机 `~/Library/Application Support/LocalUsage/`。当处于美国 IP 环境时，限额查询仅以严格只读方式读取本机已有的 Claude（`Claude Code-credentials*` 钥匙串 / `.credentials.json`）与 AGY（`gemini` 钥匙串 / `antigravity-oauth-token`）凭据。

## 开源协议

MIT
