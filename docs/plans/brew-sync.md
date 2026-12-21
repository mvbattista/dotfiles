# Sync Homebrew packages across machines (base, work, personal)

Status: plan only, nothing implemented. Follow-up to [sync-diff-and-merge](sync-diff-and-merge.md), which assumes machines were set up by `setup/mac/init.sh`.

## Goal

Keep the Brewfiles in the repo and what is actually installed on each Mac in step, per layer, with a check and a guided reconcile. Same shape as `sync.sh` for dotfiles: `check`, `diff`, `pull`, `push`.

## Current state (verified 2026-12-21)

| Item | Fact |
|---|---|
| Layers with a Brewfile | `common/Brewfile` (130 lines, 61 entries), `personal/Brewfile` (21 lines, 18 entries) |
| `work/Brewfile` | absent; work-only entries still sit in `common/` as candidates (see `work/PLAN.md` Phase C) |
| Stale markers | 31 entries in `common/` and 11 in `personal/` tagged `not installed` (wish-list, unverified) |
| Install path | `setup/mac/init.sh` runs `brew bundle` on `common/Brewfile`, then `<profile>/Brewfile` if present |
| Third-party taps | `akunzai/tap/duodiff` (full name, Homebrew 6+ trust), `heroku/brew` |
| Test rule | never run real `brew` to test; `setup/mac/test-init.sh` stubs it |

## Design

| Piece | Behavior |
|---|---|
| Source of truth | Brewfiles per layer. A machine's wanted set = common + its profile layer (work, personal). |
| `brew-sync.sh check` | Compare wanted set vs installed (`brew bundle check`, `brew bundle list`, `brew leaves`, `brew list --cask`). Three buckets: missing here (in Brewfile, not installed), extra here (installed, in no Brewfile), and `not installed` markers that are now installed. Colored, one line per package. Exit non-zero on drift. |
| `diff` | Same data as a unified diff of sorted package lists, installed (`+`) vs Brewfile (`-`). |
| `pull` | For each extra package, prompt: add to common / add to profile layer / ignore. Writes the Brewfile line, with a `# description` from `brew desc`. Never edits other lines. |
| `push` | `brew bundle` for missing entries; shows the list and asks first. Never `--cleanup` unless asked. |
| Cross-machine view | Optional: record per-machine installed sets under `~/.dotfiles-backup/` or a private `work/` file, then report packages present on one profile and absent on another. |
| Ownership | A package line lives in exactly one layer. Moving a line between layers is a manual step with a prompt, never automatic. Work-flavoured entries go to `work/` only. |
| Safety | Real `brew` only in `push` after confirmation. Tests use a stub `brew` and a scratch `$HOME`. No secrets involved. |
| Classification | Reuse the Phase C list in `work/PLAN.md` (heroku and its tap, fastlane, robo-3t, another-redis-desktop-manager, cyberduck; slack, zoom, google-chrome) as the first reconcile pass. |

## Phases

| # | Phase | Verify |
|---|---|---|
| 1 | Resolve Phase C classification by hand (user decisions), create `work/Brewfile` if needed | `init.sh` test for both profiles via `setup/mac/test-init.sh` |
| 2 | `check` and `diff` (read-only, stubbed-brew tests) | scratch home, stub outputs |
| 3 | `pull` prompts, Brewfile line writer | tests assert only the chosen line changes |
| 4 | `push` with confirmation | stub `brew`, assert no `--cleanup`, no call without a yes |
| 5 | Optional cross-machine report; docs (README, `setup/mac/README.md`, `CLAUDE.md`) | docs match commands |

## Open questions

1. Is `brew bundle dump` output (installed set) trusted as "extra", or only top-level `brew leaves` plus casks, to avoid listing dependencies?
2. Do `not installed` markers get resolved automatically, or kept as a hand-edited wish-list?
3. Where does the cross-machine snapshot live, so work package names stay out of the public repo?
4. Add `mas` and `vscode` entries to the scope, or only `brew` and `cask`?
