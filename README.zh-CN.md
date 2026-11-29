# LocalUsage

<p align="center">
  <a href="README.md">English</a> | <strong>简体中文</strong>
</p>

<p align="center">
  <img src="docs/assets/hero-banner.jpg" alt="LocalUsage — 离线优先的原生 macOS AI 用量追踪工具" width="100%" />
</p>

一款轻量级、**离线优先**的原生 macOS SwiftUI 桌面应用，用于统计本机 **Claude（多账号）**、**Antigravity / AGY（多目录 / 多账号）** 与 **Cursor** 的 AI 用量与预估费用 —— 灵感来自 [OpenUsage](https://github.com/robinebers/openusage)。

不轮询 5 小时 / 周额度、不刷新 OAuth Token、无 Electron / WebView 内存开销，并可选配轻量级菜单栏面板。

## 界面截图

### 全部用量总览
类 OpenUsage 风格的中性卡片布局，聚合全部已启用本地数据源的 2×2 核心指标卡片、近 31 天活动柱状条、胶囊分段筛选器、交互式消耗曲线与 Token 构成。

<p align="center">
  <img src="docs/assets/zh/screenshot-overview.png" alt="LocalUsage 全部用量总览" width="100%" />
</p>

### 单账号明细、悬浮 Tooltip 与按模型用量统计
单账号消耗曲线（支持柱+曲线 / 每日曲线 / 累计曲线 / 柱状图），零抖动悬浮提示、滚动友好的被动悬停追踪、Token 构成条与支持排序及缓存写入列、占比条的按模型明细表。

<p align="center">
  <img src="docs/assets/zh/screenshot-detail.png" alt="LocalUsage 单账号明细与悬浮提示" width="100%" />
</p>

### 菜单栏面板（概览 & 全部汇总）
可选配的紧凑型 macOS 菜单栏弹窗，支持 **概览**（今日活跃数据源占比环）与 **全部汇总**（按平台分组的胶囊进度条卡片）双视图切换，并可一键刷新或打开桌面主仪表盘。

<p align="center">
  <img src="docs/assets/zh/screenshot-menubar-overview.png" alt="LocalUsage 菜单栏面板 — 概览" width="44%" valign="top" />
  &nbsp;&nbsp;&nbsp;
  <img src="docs/assets/zh/screenshot-menubar-sources.png" alt="LocalUsage 菜单栏面板 — 全部汇总" width="44%" valign="top" />
</p>

### 中英文切换、浅色 / 深色外观、多账号目录与本地缓存
支持**中文 / English** 实时无重启切换、**跟随系统 / 浅色 / 深色**外观切换、菜单栏入口开关、自动发现与自定义本地目录、本地 SQLite 增量索引库、Cursor 离线 CSV 导入、按需更新模型定价快照及自定义模型本地单价。

<p align="center">
  <img src="docs/assets/zh/screenshot-settings.png" alt="LocalUsage 设置与多账号目录管理" width="100%" />
</p>

## 离线优先架构

<p align="center">
  <img src="docs/assets/feature-offline.jpg" alt="LocalUsage 100% 离线优先架构" width="100%" />
</p>

## 核心特性

- **离线优先的本地扫描**：基于系统 `libsqlite3` + SwiftUI + Swift Charts 纯只读扫描本机 JSONL 日志与 SQLite 数据库；零第三方依赖、零后台联网请求。
- **中英双语界面（中文 / English）**：首次启动自动跟随 macOS 系统语言，支持在「设置 → 常规」中随时一键切换中英文，无需重启即时生效。
- **自动化与按需模型定价更新**：
  - 每日 GitHub Actions 工作流（`.github/workflows/sync-pricing.yml`）自动从 **LiteLLM** 与 **models.dev** 聚合最新模型价格到 `pricing_litellm_snapshot.json`。
  - 设置页提供可选的 **「立即更新定价」** 按钮，仅在手动点击时拉取最新快照到本地缓存（平时严格离线），且本地自定义模型单价始终优先。
- **Claude（多账号）**：
  - 自动发现 `~/.claude`、`~/.claude-*`（如 `~/.claude-work`）与 `~/.config/claude`。
  - 精确区分 `input`、`output`、`cache_read`、`cache_write (5m/1h)`，支持流式分片去重、`advisor_message` 归因与多账号隔离。
- **Antigravity / AGY（多目录 / 多账号）**：
  - 自动发现 `~/.gemini/antigravity*` 下包含 `conversations/*.db` 的目录（`antigravity`、`antigravity-cli`、`antigravity-ide`），并支持在设置中添加任意自定义目录。
  - WAL 安全的只读 SQLite 扫描，兼容旧版内嵌时间戳与新版 `steps.metadata` UUID 关联时间戳的 Protobuf 解码。
  - 完整保留尚未公开定价的新模型（如 `gemini-4-neon`、`gemini-4-hydrogen`）的 Token 统计，并支持配置本地参考单价。
- **Cursor（离线统计 + 可选本地 CSV）**：
  - 读取 `~/.cursor/projects/*/agent-transcripts/**/*.jsonl`（估算 Token 与会话数）、`~/.cursor/ai-tracking/ai-code-tracking.db`（精确模型分布、请求数与 Commit AI 占比）以及 `state.vscdb` 中带索引的 `ItemTable` 每日采纳代码行数（绝不全表扫描 `cursorDiskKV`）。
  - 支持一键本地导入从 Cursor Dashboard 导出的 Usage Events CSV（零网络请求、自动去重合并）。
- **原生 macOS 桌面仪表盘与可选菜单栏面板**：
  - 标准 macOS 桌面窗口（Dock + Cmd+Tab）搭配可选的 OpenUsage 风格菜单栏弹窗（今日占比环概览与按平台分组卡片），支持浅色 / 深色 / 跟随系统外观、2×2 KPI 卡片、交互式 Swift Charts **消耗曲线**（每日曲线、累计爬坡曲线、柱+曲线叠加、多账号对比曲线、零抖动悬浮提示与平滑滚轮体验）、胶囊 Token 构成条与可排序的按模型明细表。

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
| Antigravity (AGY) | `~/.gemini/antigravity*/conversations/*.db`（以及设置中添加的自定义目录） |
| Cursor | `~/.cursor/projects/*/agent-transcripts/**/*.jsonl`, `~/.cursor/ai-tracking/ai-code-tracking.db`, `~/Library/Application Support/Cursor/User/globalStorage/state.vscdb`（仅读取 `ItemTable`） |

应用配置与可选导入的 Cursor CSV 缓存仅保存在本机 `~/Library/Application Support/LocalUsage/`。

## 开源协议

MIT
