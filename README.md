# LocalUsage

<p align="center">
  <strong>English</strong> | <a href="README.zh-CN.md">简体中文</a>
</p>

<p align="center">
  <img src="docs/assets/hero-banner.jpg" alt="LocalUsage — Offline-First Native macOS AI Usage Tracker" width="100%" />
</p>

A lightweight, **offline-first** native macOS SwiftUI desktop app for tracking local AI usage across **Claude (multi-account)**, **Antigravity / AGY (multi-directory / multi-account)**, and **Cursor** — inspired by [OpenUsage](https://github.com/robinebers/openusage).

No 5-hour / weekly quota polling. No OAuth token refresh. No Electron/WebView overhead. Optional lightweight menu bar panel.

## Screenshots

### Overview Dashboard
OpenUsage-inspired neutral cards with 2×2 KPI summary, 31-day activity strip, pill range & chart-mode controls, interactive consumption curves, and capsule token composition across all enabled local sources.

<p align="center">
  <img src="docs/assets/screenshot-overview.png" alt="LocalUsage Overview Dashboard" width="100%" />
</p>

### Account Detail, Floating Hover Tooltip & Model Breakdown
Per-account consumption curve (Bars + Curve / Daily / Cumulative / Bars) with zero-jitter floating hover tooltips, scroll-safe chart tracking, token breakdown bar, and sortable per-model cost table with cache-write breakdown and share bars.

<p align="center">
  <img src="docs/assets/screenshot-detail.png" alt="LocalUsage Account Detail and Floating Tooltip" width="100%" />
</p>

### Menu Bar Panel (Overview & All Sources)
Optional compact macOS menu bar popover with **Overview** (today's share rings per active source) and **All Sources** (provider-grouped cards with capsule usage bars) tabs, plus quick refresh and one-click jump to the desktop dashboard.

<p align="center">
  <img src="docs/assets/screenshot-menubar-overview.png" alt="LocalUsage Menu Bar Panel — Overview" width="44%" valign="top" />
  &nbsp;&nbsp;&nbsp;
  <img src="docs/assets/screenshot-menubar-sources.png" alt="LocalUsage Menu Bar Panel — All Sources" width="44%" valign="top" />
</p>

### Language, Appearance, Multi-Account Directories & Local Cache
Live **English / 中文** language switching, **Follow System / Light / Dark** appearance modes, optional menu bar extra toggle, auto-discovered & custom local directories, local SQLite incremental index cache, offline Cursor CSV import, on-demand pricing catalog updates, and local custom model pricing overrides.

<p align="center">
  <img src="docs/assets/screenshot-settings.png" alt="LocalUsage Settings and Multi-Account Management" width="100%" />
</p>

## Offline-First Architecture

<p align="center">
  <img src="docs/assets/feature-offline.jpg" alt="LocalUsage 100% Offline-First Architecture" width="100%" />
</p>

## Features

- **Offline-First Local Scanning**: Pure read-only scanning of local JSONL logs and SQLite databases using system `libsqlite3` + SwiftUI + Swift Charts. Zero third-party dependencies, zero background network calls.
- **Bilingual UI (English / 中文)**: Automatically matches your macOS system language on first launch and supports instant zero-restart switching between **English** and **中文** in Settings.
- **Automated & On-Demand Model Pricing Updates**:
  - Daily GitHub Actions workflow (`.github/workflows/sync-pricing.yml`) aggregates fresh model pricing from **LiteLLM** and **models.dev** into `pricing_litellm_snapshot.json`.
  - Optional one-click **"Update Pricing"** button in Settings fetches the latest snapshot to local cache on demand (strictly offline unless clicked), with local custom price overrides always taking precedence.
- **Claude (Multi-Account)**:
  - Auto-discovers `~/.claude`, `~/.claude-*` (e.g. `~/.claude-work`), and `~/.config/claude`.
  - Exact token breakdown (`input`, `output`, `cache_read`, `cache_write 5m/1h`), streaming chunk deduplication, `advisor_message` attribution, and per-account isolation.
- **Antigravity / AGY (Multi-Directory / Multi-Account)**:
  - Auto-discovers `~/.gemini/antigravity*` directories containing `conversations/*.db` (`antigravity`, `antigravity-cli`, `antigravity-ide`) and lets you add arbitrary custom directories in Settings.
  - WAL-safe read-only SQLite scanning with protobuf decoding for both legacy embedded timestamps and newer `steps.metadata` UUID-linked timestamps.
  - Retains 100% of tokens even for newly released / unpriced models (e.g., `gemini-4-neon`, `gemini-4-hydrogen`), with optional custom local pricing overrides.
- **Cursor (Offline + Optional Local CSV)**:
  - Reads `~/.cursor/projects/*/agent-transcripts/**/*.jsonl` (estimated tokens + sessions), `~/.cursor/ai-tracking/ai-code-tracking.db` (exact model distribution, request counts, commit AI %), and indexed `ItemTable` daily accepted lines from `state.vscdb` (never full-scans `cursorDiskKV`).
  - Optional one-click local import of Cursor Dashboard exported Usage Events CSV (zero network, deduplicated merge).
- **Native macOS Desktop Dashboard & Optional Menu Bar Panel**:
  - Standard macOS desktop window (Dock + Cmd+Tab) paired with an optional OpenUsage-style menu bar popover (Overview share rings & provider-grouped All Sources cards), Light / Dark / Follow System appearance, 2×2 KPI cards, interactive Swift Charts **Consumption Curves** (Daily curve, Cumulative burn curve, Bars + Curve overlay, Multi-account comparison curves with zero-jitter floating tooltips and smooth passive hover scrolling), capsule Token Composition bar, and sortable per-model breakdown table.

## Requirements

- macOS 14.0+ (Sonoma or newer)
- Xcode or Swift Command Line Tools

## Build & Package `.app`

```bash
# Run unit tests
swift test

# Build release binary and package dist/LocalUsage.app
bash scripts/build-app.sh

# Build release binary and also package dist/LocalUsage-<ver>-<arch>.dmg (+ .sha256)
bash scripts/build-app.sh --dmg

# Build and install to ~/Applications/LocalUsage.app (use --install-dir /Applications for system-wide)
bash scripts/build-app.sh --install

# Build, install, and launch immediately
bash scripts/build-app.sh --install --open

# Manually sync the bundled pricing snapshot from LiteLLM + models.dev
python3 scripts/sync-pricing.py
```

Pushing code changes to `main` automatically runs tests, increments the semantic version (`v1.0.0` → `v1.0.1` / `v1.1.0` / `v2.0.0` based on Conventional Commits), builds a `.dmg`, and publishes a **new immutable GitHub Release** via `.github/workflows/build-dmg.yml` (preserving all historical releases; docs-only and daily pricing bot commits are skipped). Manual `v*` tags and `workflow_dispatch` builds are also supported.

> **Note for macOS Command Line Tools without Xcode.app**: `scripts/build-app.sh` automatically detects if `MacOSX26.5.sdk` should be used when CLT's `MacOSX27.0.sdk` omits `SwiftUIMacros`.

## Data Locations (Read-Only)

| Provider | Default Local Sources |
| :--- | :--- |
| Claude | `~/.claude/projects/**/*.jsonl`, `~/.claude-*/projects/**/*.jsonl`, `~/.config/claude/projects/**/*.jsonl` |
| Antigravity (AGY) | `~/.gemini/antigravity*/conversations/*.db` (plus custom directories in Settings) |
| Cursor | `~/.cursor/projects/*/agent-transcripts/**/*.jsonl`, `~/.cursor/ai-tracking/ai-code-tracking.db`, `~/Library/Application Support/Cursor/User/globalStorage/state.vscdb` (`ItemTable` only) |

App settings and optional imported Cursor CSV cache are stored locally at `~/Library/Application Support/LocalUsage/`.

## License

MIT
