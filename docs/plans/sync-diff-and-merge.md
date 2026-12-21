# Better diff and merge in `sync.sh`

Status: approved 2026-12-21; all phases implemented; phase 4 uncommitted. Not done: `.syncignore` (deferred), real duodiff run (not installed on this machine)

## Goal

`sync.sh check` says `drift: <path>` and nothing else. Add colored per-file diffs and a per-file merge flow, with less noise and no secret leaks.

## Findings (current behavior, verified 2026-12-21)

| Problem | Evidence |
|---|---|
| No content shown, only names | `check` prints `drift: common/.zshrc` |
| False drift from templating | repo `.zprofile` has `$HOME/.docker/bin`, home has the expanded absolute path |
| False drift from the layering design | repo `.gitconfig` omits `[user]`; it lives in `~/.gitconfig.local`; repo `.zshrc` sources `~/.zshrc.local` |
| Merged JSON gives no diff | `settings.json`: `pull` prints only top-level keys present in home |
| Directories give no per-file detail | `diff -rq` is silenced |
| A diff would print live home content | a token in a live file would land in the terminal and transcripts (happened once) |
| No resolve step | resolving means hand-copying or `pull` of the whole file |

Tools on this machine: `git` (color, `--word-diff`), `vimdiff`, `meld`.

## Design

| Piece | Behavior |
|---|---|
| Normalize | Before comparing, expand `$HOME` / `~` in the repo side to the literal home path. Removes the `.zprofile` class of false drift. |
| `check` (default) | One colored status line per manifest row: `ok`, `drift +N -M`, `missing in home`, `missing in repo`, `merged drift`. Same exit codes as today. |
| `diff [path]` | Unified diff, repo (`-`) vs home (`+`), per drifted file. Directories diff per file. Merged JSON: `jq -S` both sides, then diff. |
| Color | On when stdout is a tty; off for pipes or `NO_COLOR`; `--color=always` forces. Renderer = first available viewer in the chain below, ending at plain `git diff --no-index --color` / `diff -u`. |
| Redaction | Every line matching `CRED_RE` prints as `<redacted:xxxx>` (4 hex of the line's sha1, so a changed secret still shows as a change). Applied to both sides, also before the `check` counts. `PUBLIC_RE` (paths, IPs) is not redacted: it would hide real differences on lines containing the home path. |
| `merge [path]` | Per drifted file, prompt: `[d]iff  [p]ull home->repo  [i]nstall repo->home  [e]dit (first available file viewer in the chain)  [s]kip  [q]uit`. `p` keeps the existing refusal on secret patterns. `i` backs up to `~/.dotfiles-backup/<ts>/` like `install.sh`. Merged JSON offers only `d` and `e` (edit the layer files by hand). |
| Hunk level | Picking hunks happens in the tool `merge`'s `e` opens, on the real files: duodiff stages and saves hunks natively, vimdiff does `do`/`dp`. |
| `browse` (optional) | If `duodiff` is on PATH: stage normalized repo files and tracked home files into two scratch dirs and run `duodiff <repo-view> <home-view>`. View only (edits to staged copies are lost; duodiff does not follow symlinks, so real files cannot be staged by link). With no directory viewer it says so and points to `merge`. Staged copies go through the same normalization and credential redaction as `diff`, and only tracked paths are staged (`~/.secrets` never is). |
| Known differences | Optional `ignore` column or `.syncignore` for intentional repo-vs-home differences (identity lines in `.gitconfig`). Decide after seeing the normalized output. |

## Viewer chain (reorderable)

Default order: `duodiff`, `vimdiff`. Defined once as one array at the top of `sync.sh`, so reordering is moving a word:

```bash
VIEWERS=(duodiff vimdiff)   # first available wins; override per run: DOTFILES_VIEWERS="vimdiff duodiff"
```

Each viewer is a small block of two functions (`<name>_have MODE`, `<name>_run MODE LEFT RIGHT`, MODE = `dirs` or `files`), so a viewer is added, removed or reordered without touching the others.

| Viewer | Detect | Scope | Picks hunks |
|---|---|---|---|
| duodiff | `command -v duodiff` | directory pair (`browse`, view only) and file pair (`merge` edit) | yes, natively: stage hunks and save, copy blocks or whole files with `L`/`R`; its `D` key hands the pair to an external tool |
| vimdiff | `command -v vimdiff` (already at `/usr/bin`) | file pair (`merge` edit) | yes (`do`/`dp`) |

Assumption: the script runs on machines already set up by `setup/mac/init.sh`, which installs `duodiff` through `common/Brewfile`. `sync.sh` never installs anything and never calls `brew`. Resolution per run: walk the chain and use the first viewer that is on PATH; if none of the preferred ones is found, say so in one line and use vimdiff. Getting packages onto a machine is a separate project: see [brew-sync](brew-sync.md).

## Phases

| # | Phase | Files | Verify |
|---|---|---|---|
| 1 | Normalize `$HOME` and add the colored status table to `check` | `sync.sh`, `lib.sh` | `./sync.sh check` on this machine; `.zprofile` no longer drifts |
| 2 | `diff` subcommand with color detection, renderer fallback and redaction | `sync.sh`, `lib.sh` | planted fake token in a scratch home is redacted; pipe output has no escape codes |
| 3 | `merge` subcommand (prompt loop, pull/install/edit) | `sync.sh` | scratch `$HOME` test, not the real one |
| 3b | Viewer chain (`VIEWERS` array, detect/run blocks, `DOTFILES_VIEWERS` override) and `browse` | `sync.sh` | scratch `$HOME` with stub `duodiff` on PATH; assert chain order, `DOTFILES_VIEWERS` override, fall-through to vimdiff when duodiff is absent |
| 4 | `test-sync.sh` (scratch `$HOME`, like `setup/mac/test-init.sh`) and docs | `setup/mac/` or repo root, `README.md`, `CLAUDE.md` | `bash -n`, test script, `./sync.sh check` |

## Constraints

- Writes to the real `$HOME` only through `merge` choices the user makes; all tests use a scratch `$HOME`.
- Field ownership: `pull` and `merge` touch only the file chosen, never other rows.
- Public repo: no employer-specific content in the script or docs.
- Commit per phase, gitmoji style; no push unasked.

## Open questions

1. Resolved: viewer chain duodiff, vimdiff; hunk picking happens in the tool opened (vimdiff or duodiff's external tool).
2. Deferred until after phase 1 (decided 2026-12-21): `.syncignore` for intentional differences (identity, include lines) or accept them as drift. After phase 1: `common/.gitconfig` (+13 -5) and `common/.zshrc` still show drift; revisit with the real diffs from phase 2.
3. Resolved: `duodiff` is in `common/Brewfile`; no install logic in `sync.sh` (brew work moves to [brew-sync](brew-sync.md)).
