@AGENTS.md

## Required before writing code

Run `git fetch origin main` and check whether `main` has new commits (`git log HEAD..origin/main --oneline`). If it does, update (pull / rebase onto `origin/main`) before starting.

## Required after every feature

After completing any new feature or change, always:

1. Run `bash scripts/build-app.sh --install --open` (build, install, and launch the app locally).
2. Run the `/thermo-nuclear-code-quality-review` skill (`.claude/skills/thermo-nuclear-code-quality-review/`) to self-review the change, and fix the issues it raises.
3. Commit the change with a Conventional Commit message. Do not push unless explicitly asked.

Work on a new branch for each feature, not directly on `main`.
