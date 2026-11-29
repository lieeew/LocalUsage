# LocalUsage Agent Guidelines

LocalUsage is a lightweight, offline-first native macOS SwiftUI desktop app (`macOS 14.0+`, zero third-party dependencies).

## Build & Verification

- Run unit tests: `swift test`
- Build `.app` bundle: `bash scripts/build-app.sh`
- Build & package `.dmg` (+ `.sha256`): `bash scripts/build-app.sh --dmg`
- Build & install locally: `bash scripts/build-app.sh --install --open`
- Shell scripts under `scripts/` must remain compatible with macOS default **Bash 3.2** (`set -euo pipefail`, no Bash 4+ syntax, no unbound empty array expansion).

## Release & Versioning Policy

- **Immutable incremental GitHub Releases (never overwrite an existing Release)**:
  - Code pushes to `main` trigger `.github/workflows/build-dmg.yml`, which runs `swift test`, resolves the next semantic version via `scripts/next-release-version.sh`, builds/verifies the `.dmg`, and creates a **new** GitHub Release + `vX.Y.Z` tag marked `--latest`.
  - All historical Releases are preserved permanently. **Do not** introduce or force-push a mutable `latest` tag/release that overwrites previous releases.
- **Conventional Commits drive automatic SemVer bumps** (initial release starts at `v1.0.0` when no `vX.Y.Z` tag exists):
  - `fix:`, `perf:`, `refactor:`, `chore:`, `ci:`, etc. → **patch** (`v1.0.0` → `v1.0.1`)
  - `feat:` / `feat(scope):` → **minor** (`v1.0.1` → `v1.1.0`)
  - `feat!:` / `fix!:` or `BREAKING CHANGE:` in commit body → **major** (`v1.1.0` → `v2.0.0`)
  - Always write clear Conventional Commit subjects on `main`, because the workflow builds the Release `What's Changed` section directly from `git log <prev_tag>..HEAD`.
- **Skipped paths**: Changes touching only `README.md`, `README.zh-CN.md`, `AGENTS.md`, `LICENSE`, `.gitignore`, `docs/**`, `Sources/LocalUsageCore/Resources/pricing_litellm_snapshot.json`, or `.github/workflows/sync-pricing.yml` do not trigger a release build.
- **Manual / re-run behavior**:
  - Pushing an explicit `vX.Y.Z` tag or running `workflow_dispatch` (with optional `version` override and `publish_release` toggle) publishes that version cleanly.
  - Re-running the workflow on a commit that already has a `vX.Y.Z` tag reuses that tag idempotently instead of minting a duplicate version.
- **Legacy `latest` cleanup rule**: If deleting a GitHub Release manually, always delete the GitHub Release *before* (or together with via `gh release delete <tag> --cleanup-tag`) deleting the remote git tag, otherwise GitHub converts the Release into an untagged draft.

## Feature Completion Workflow

- **Before writing any code**, run `git fetch origin main` and check whether `main` has new commits (e.g. `git log HEAD..origin/main --oneline`). If it does, update first (pull, or rebase your branch onto `origin/main`) before starting work.
- After **every** completed feature or change, before reporting it done:
  1. Run `bash scripts/build-app.sh --install --open` to build, install, and launch the app locally.
  2. Self-review the change with the `/thermo-nuclear-code-quality-review` skill (vendored at `.claude/skills/thermo-nuclear-code-quality-review/SKILL.md`; agents without skill support should read that file and follow it), and fix the issues it raises.
  3. `git commit` the change with a Conventional Commit subject (see the release policy above). Commit only — do not push unless explicitly asked.
- New features go on a dedicated branch (e.g. `feat/<topic>`), not directly on `main`.
- Toolchain note: `scripts/build-app.sh` already auto-selects `MacOSX26.5.sdk` when only Command Line Tools are installed. Plain `swift build` / `swift test` do not, so if they fail with `plugin for module 'SwiftUIMacros' not found`, prefix them with `SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk`.
