# LocalUsage

<p align="center">
  <strong>English</strong> | <a href="README.zh-CN.md">简体中文</a>
</p>

<p align="center">
  <img src="docs/assets/hero-banner.jpg" alt="LocalUsage — Offline-First Native macOS AI Usage Tracker" width="100%" />
</p>

A lightweight, **offline-first** native macOS SwiftUI desktop app for tracking local AI usage across **Claude (multi-account)**, **OpenAI Codex (multi-directory)**, **OpenCode**, **Antigravity / AGY (multi-directory / multi-account)**, and **Cursor** — inspired by [OpenUsage](https://github.com/robinebers/openusage).

All usage analytics run locally from read-only files — with optional read-only Claude & AGY 5-hour / weekly limit display (zero OAuth token refresh or Keychain writes), a tear-off Daily Report, a lightweight menu bar panel, and zero Electron/WebView overhead.

## Screenshots

### Overview Dashboard
OpenUsage-inspired neutral cards with official provider brand icons, 2×2 KPI summary, 30-day activity strip, pill range (`7d` / `30d` / `90d`) & chart-mode controls, interactive consumption curves, and capsule token composition across all enabled local sources.

<p align="center">
  <img src="docs/assets/screenshot-overview.png" alt="LocalUsage Overview Dashboard" width="100%" />
</p>

### Account Detail, Live Limits & Floating Hover Tooltip
Read-only 5-hour & weekly quota bars with live reset countdowns (Claude & AGY), per-account KPI summary, consumption curve (Bars + Curve / Daily / Cumulative / Bars) with zero-jitter floating hover tooltips, scroll-safe chart tracking, token breakdown bar, and sortable per-model cost table.

<p align="center">
  <img src="docs/assets/screenshot-detail.png" alt="LocalUsage Account Detail, Limits and Floating Tooltip" width="100%" />
</p>

### Daily Usage Report (Tear-Off Calendar & Receipt Digest)
Tactile tear-off desk calendar cover (drag down, swipe on trackpad, scroll wheel, or click) with daily headline and developer almanac, revealing a thermal-receipt digest of today vs. yesterday, favorite model & top tool, 7-day trend, active streak, cache hit rate, and output/input ratio — paired with an optional scheduled macOS notification (default 18:00).

<p align="center">
  <img src="docs/assets/screenshot-daily-report-cover.png" alt="LocalUsage Daily Report — Tear-Off Calendar Cover" width="44%" valign="top" />
  &nbsp;&nbsp;&nbsp;
  <img src="docs/assets/screenshot-daily-report-receipt.png" alt="LocalUsage Daily Report — Thermal Receipt Digest" width="44%" valign="top" />
</p>

### Menu Bar Panel (Overview & All Sources)
Optional compact macOS menu bar popover with configurable status-bar metric (**Cost** or **Tokens**), **Overview** (today's cost & tokens headline, 30-day totals, and active source share rings) and **All Sources** (provider-grouped cards with capsule usage bars and embedded Claude/Codex/AGY 5-hour & weekly limit bars; drag a provider's header to reorder the groups), plus quick refresh and one-click jump to the desktop dashboard.

<p align="center">
  <img src="docs/assets/screenshot-menubar-overview.png" alt="LocalUsage Menu Bar Panel — Overview" width="44%" valign="top" />
  &nbsp;&nbsp;&nbsp;
  <img src="docs/assets/screenshot-menubar-sources.png" alt="LocalUsage Menu Bar Panel — All Sources" width="44%" valign="top" />
</p>

### Settings, Daily Report Schedule, Multi-Account Directories & Local Cache
Live **English / 中文** language switching, **Follow System / Light / Dark** appearance modes, flexible auto-refresh intervals (30s to 24h, custom minutes, or manual only), menu bar toggle & Cost/Tokens selector, Daily Report notification schedule, auto-discovered & custom local directories, local SQLite incremental index cache, offline Cursor CSV import, on-demand pricing catalog updates, and local custom model pricing overrides.

<p align="center">
  <img src="docs/assets/screenshot-settings.png" alt="LocalUsage Settings and Multi-Account Management" width="100%" />
</p>

## Offline-First Architecture

<p align="center">
  <img src="docs/assets/feature-offline.jpg" alt="LocalUsage Offline-First Architecture" width="100%" />
</p>

## Features

- **Offline-First Local Scanning**: Pure read-only scanning of local JSONL logs and SQLite databases using system `libsqlite3` + SwiftUI + Swift Charts. Zero third-party dependencies, zero telemetry.
- **Account Limits (Claude, OpenAI Codex & Antigravity / AGY)**:
  - Displays remaining-percentage bars and live reset countdowns in both Account Detail views and Menu Bar All Sources cards (Claude 5-hour, Weekly, Sonnet/model-scoped weekly; Codex 5-hour, Weekly; AGY Gemini 5-hour, Gemini weekly, Argon weekly).
  - Menu Bar All Sources cards also list the saved limit resets OpenAI and Anthropic hand out: how many a signed-in account has and when each expires. Display only — LocalUsage never redeems one. Claude's are checked at most once an hour.
  - Strictly read-only credential access via `/usr/bin/security` and local token files — never refreshes or rotates OAuth tokens and never writes back to macOS Keychain or `.credentials.json`.
  - Protected by a built-in US-IP region gate (`cloudflare.com/cdn-cgi/trace`, with fallback to `ipinfo.io` and `api.country.is`): skips quota requests automatically with a clear notice when the public IP is outside the United States or cannot be verified.
- **Daily Usage Report & Scheduled Notification**:
  - Interactive tear-off calendar cover (drag, trackpad swipe, scroll wheel, or click) revealing a receipt-style daily summary (today vs. yesterday deltas, favorite model & tool, 7-day trend, active streak, cache hit rate, output/input ratio).
  - Optional local macOS notification at a configurable daily delivery time (default 18:00), delivered once per day with wake/launch catch-up; clicking opens and replays today's tear-off page.
- **Bilingual UI (English / 中文)**: Automatically matches your macOS system language on first launch and supports instant zero-restart switching between **English** and **中文** in Settings.
- **Automated & On-Demand Model Pricing Updates**:
  - Daily GitHub Actions workflow (`.github/workflows/sync-pricing.yml`) aggregates fresh model pricing from **LiteLLM** and **models.dev** into `pricing_litellm_snapshot.json`.
  - Optional one-click **"Update Pricing"** button in Settings fetches the latest snapshot to local cache on demand (strictly offline unless clicked), with local custom price overrides always taking precedence.
- **Claude (Multi-Account)**:
  - Auto-discovers `~/.claude`, `~/.claude-*` (e.g. `~/.claude-work`), and `~/.config/claude`.
  - Exact token breakdown (`input`, `output`, `cache_read`, `cache_write 5m/1h`), streaming chunk deduplication, `advisor_message` attribution, per-account isolation, and read-only 5-hour / weekly limit tracking.
- **OpenAI Codex (Multi-Directory)**:
  - Auto-discovers `~/.codex` and `~/.codex-*`, reading the session logs written by the Codex CLI, IDE extension, and desktop app (including archived sessions), with uncached input, cache read/write, and output tokens per model.
  - Deduplicates by response ID, so archiving or moving a session never counts it twice; supports older logs that only contain `token_count` events; prices Priority (Fast) requests at the fast rate.
  - Shows the limits last recorded in Codex's own local logs, with the time — no sign-in or network request. Turn on **Show limits** in Settings and sign in with ChatGPT to read the account's live 5-hour / weekly limits instead, e.g. for the account you use in OpenCode.
- **OpenCode**:
  - Auto-discovers `~/.local/share/opencode`, reading only the token, cost, and model fields of the responses in `opencode*.db` (both the opencode 1.x and 2.x tables), with reasoning tokens counted as output.
  - Counts forked and migrated responses once, keeps the usage of sessions later deleted in opencode, and skips `claude-agent` responses because Claude's own logs already contain them.
  - Uses the cost opencode recorded; subscription usage recorded as $0 is estimated from the pricing catalog like Claude and Codex, while `-free` models stay at $0.
- **Antigravity / AGY (Multi-Directory / Multi-Account)**:
  - Auto-discovers `~/.gemini/antigravity*` directories containing `conversations/*.db` (`antigravity`, `antigravity-cli`, `antigravity-ide`) and lets you add arbitrary custom directories in Settings.
  - WAL-safe read-only SQLite scanning with protobuf decoding for both legacy embedded timestamps and newer `steps.metadata` UUID-linked timestamps, plus read-only Gemini 5-hour / weekly & Argon weekly limit tracking.
  - Retains 100% of tokens even for newly released / unpriced models (e.g., `gemini-4-neon`, `gemini-4-hydrogen`), with optional custom local pricing overrides.
- **Cursor (Offline + Optional Local CSV)**:
  - Reads `~/.cursor/projects/*/agent-transcripts/**/*.jsonl` (estimated tokens + sessions), `~/.cursor/ai-tracking/ai-code-tracking.db` (exact model distribution, request counts, commit AI %), and indexed `ItemTable` daily accepted lines from `state.vscdb` (never full-scans `cursorDiskKV`).
  - Optional one-click local import of Cursor Dashboard exported Usage Events CSV (zero network, deduplicated merge).
- **Native macOS Desktop Dashboard & Optional Menu Bar Panel**:
  - Standard macOS desktop window (Dock + Cmd+Tab) paired with an optional OpenUsage-style menu bar popover (configurable Cost/Tokens menu bar readout, Overview share rings with today's cost & tokens, and provider-grouped All Sources cards with embedded quota bars), official provider brand icons, Light / Dark / Follow System appearance, flexible auto-refresh intervals (30s–24h, custom minutes, or manual only), 2×2 KPI cards, interactive Swift Charts **Consumption Curves** (Daily curve, Cumulative burn curve, Bars + Curve overlay, Multi-account comparison curves with zero-jitter floating tooltips and smooth passive hover scrolling), capsule Token Composition bar, and sortable per-model breakdown table.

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
| OpenAI Codex | `~/.codex/{sessions,archived_sessions}/**/*.jsonl`, `~/.codex-*/{sessions,archived_sessions}/**/*.jsonl` |
| OpenCode | `~/.local/share/opencode/opencode*.db` |
| Antigravity (AGY) | `~/.gemini/antigravity*/conversations/*.db` (plus custom directories in Settings) |
| Cursor | `~/.cursor/projects/*/agent-transcripts/**/*.jsonl`, `~/.cursor/ai-tracking/ai-code-tracking.db`, `~/Library/Application Support/Cursor/User/globalStorage/state.vscdb` (`ItemTable` only) |

App settings, SQLite incremental index cache, and optional imported Cursor CSV cache are stored locally at `~/Library/Application Support/LocalUsage/`. Account limit lookups read existing Claude (`Claude Code-credentials*` Keychain / `.credentials.json`) and AGY (`gemini` Keychain / `antigravity-oauth-token`) tokens strictly read-only when on a US IP.

## License

MIT
