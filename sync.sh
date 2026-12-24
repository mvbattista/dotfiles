#!/usr/bin/env bash
# Keep $HOME and this repo aligned, per manifest.txt.
#   sync.sh check   status per tracked file (colored on a tty; --color=always|never, NO_COLOR); non-zero exit on drift
#   sync.sh diff [filter]   colored unified diff per drifted file (repo -, home +); secrets redacted
#   sync.sh browse [filter] side-by-side directory view of normalized repo vs home files (first viewer in VIEWERS)
#   sync.sh merge [filter]  per drifted file: view diff, pull to repo, install to home, or edit in a viewer
#   sync.sh pull    copy drifted home files back into the repo (never commits or pushes)
#   sync.sh push    repo -> home (runs install.sh)
#   sync.sh scan    refuse staged content that looks like a secret (run by hooks/pre-commit)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
MANIFEST="$ROOT/manifest.txt"
PROFILE_FILE="$HOME/.dotfiles-profile"
CMD="${1:-check}"
[ $# -gt 0 ] && shift
COLOR=auto; FILTER=
for a in "$@"; do case "$a" in --color=always) COLOR=always ;; --color=never) COLOR=never ;; -*) ;; *) FILTER="$a" ;; esac; done

# shellcheck source=secret-patterns.sh
. "$ROOT/secret-patterns.sh"

# credentials are refused everywhere; machine/internal details only outside the private work layer
pattern_for() { if [ "$1" = work ]; then echo "$CRED_RE"; else echo "$CRED_RE|$PUBLIC_RE"; fi; }

# Viewer chain: first viewer that supports the mode wins. Reorder by moving a word, or per run with
# DOTFILES_VIEWERS="vimdiff duodiff". A viewer is two functions: <name>_have MODE, <name>_run MODE LEFT RIGHT.
# MODE is dirs (browse) or files (merge's edit).
VIEWERS=(meld duodiff vimdiff)
[ -z "${DOTFILES_VIEWERS:-}" ] || read -r -a VIEWERS <<< "$DOTFILES_VIEWERS"
meld_have() { command -v meld >/dev/null; }
meld_run() { meld "$2" "$3"; }
duodiff_have() { command -v duodiff >/dev/null; }
duodiff_run() { duodiff "$2" "$3"; }
vimdiff_have() { [ "$1" = files ] && command -v vimdiff >/dev/null; }
vimdiff_run() { vimdiff "$2" "$3"; }
# pick_viewer MODE: prints the chosen viewer; says so when it is not the first choice. Non-zero if none.
pick_viewer() {
  local v
  for v in "${VIEWERS[@]}"; do
    declare -F "${v}_have" >/dev/null || continue
    if "${v}_have" "$1"; then
      [ "$v" = "${VIEWERS[0]}" ] || echo "note: ${VIEWERS[0]} not available for $1; using $v" >&2
      echo "$v"; return 0
    fi
  done
  return 1
}

if [ "$CMD" = scan ]; then
  top="$(git rev-parse --show-toplevel)"
  # inside the work/ submodule the repo is private; at the top level it is public
  if [ -n "$(git -C "$top" rev-parse --show-superproject-working-tree)" ]; then re="$(pattern_for work)"; else re="$(pattern_for public)"; fi
  bad=0
  while IFS= read -r f; do
    [ "$f" = secret-patterns.sh ] && continue
    # submodule pointers (mode 160000) have no content to scan
    git -C "$top" ls-files -s -- "$f" | grep -q '^160000' && continue
    hits="$(git -C "$top" show ":$f" | grep -EIn "$re" | cut -d: -f1 | head -5 | tr '\n' ' ' || true)"
    [ -z "$hits" ] || { echo "REFUSED: $f (line(s): $hits)" >&2; bad=1; }
  done < <(git -C "$top" diff --cached --name-only --diff-filter=ACM)
  [ "$bad" = 0 ] || { echo "commit blocked: fix the content (values belong in ~/.secrets)" >&2; exit 1; }
  exit 0
fi

[ -f "$PROFILE_FILE" ] || { echo "no $PROFILE_FILE; run install.sh --profile personal|work first" >&2; exit 2; }
PROFILE="$(cat "$PROFILE_FILE")"
if [ "$CMD" = push ]; then exec "$ROOT/install.sh" --profile "$PROFILE"; fi
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
# shellcheck source=lib.sh
. "$ROOT/lib.sh"

case "$CMD" in check|diff|browse|merge|pull) ;; *) echo "usage: sync.sh check|diff|browse|merge|pull|push|scan [filter] [--color=always|never]" >&2; exit 2 ;; esac

if [ "$COLOR" != never ] && [ -z "${NO_COLOR:-}" ] && { [ "$COLOR" = always ] || [ -t 1 ]; }; then
  RED=$'\e[31m'; GRN=$'\e[32m'; YEL=$'\e[33m'; DIM=$'\e[2m'; RST=$'\e[0m'
else RED=; GRN=; YEL=; DIM=; RST=; fi
row() { printf '%s%-13s%s %s' "$1" "$2" "$RST" "$3"; [ -z "${4:-}" ] || printf ' %s%s%s' "$DIM" "$4" "$RST"; echo; }

# stage_side SRC OUT [json]: write a normalized, credential-redacted copy of SRC at OUT.
stage_side() {
  mkdir -p "$(dirname "$2")"
  if [ "${3:-}" = json ]; then jq -S . "$1" > "$2" 2>/dev/null || : > "$2"
  elif [ -d "$1" ]; then norm_tree "$1" "$2"
  else norm_file "$1" "$2"; fi
  redact_any "$2" "$CRED_RE"
}

# compare REPO_PATH HOME_PATH NAME [json]: sets KIND (ok|drift), ADD (lines only in home), DEL (only in repo).
# Both sides are staged (see stage_side) at $STAGE/{repo,home}/NAME so `diff` can print them with clean headers.
STAGE="$TMP/n"
compare() {
  local a="$STAGE/repo/$3" b="$STAGE/home/$3" d
  [ -n "${KEEP_STAGE:-}" ] || rm -rf "$STAGE"
  ADD=0; DEL=0
  if { [ -d "$1" ] && [ -d "$2" ]; } || { [ -f "$1" ] && [ -f "$2" ]; } || [ "${4:-}" = json ]; then :; else KIND=drift; return; fi
  stage_side "$1" "$a" "${4:-}"; stage_side "$2" "$b" "${4:-}"
  if d="$(diff -ruN "$a" "$b" 2>&1)"; then KIND=ok; return; fi
  KIND=drift
  read -r ADD DEL < <(printf '%s\n' "$d" | awk '/^\+\+\+ /||/^--- /{next} /^\+/{a++} /^-/{r++} END{print a+0, r+0}')
}

# Print the staged diff for NAME (after compare). Color follows the same switch as the status rows.
show_diff() {
  local c=never; [ -n "$GRN" ] && c=always
  ( cd "$STAGE" && git --no-pager diff --no-index --no-prefix --color="$c" "repo/$1" "home/$1" ) || true
}

BACKUP_DIR="$HOME/.dotfiles-backup/$(date +%Y%m%d-%H%M%S)"
n_ok=0; n_drift=0; n_missing=0; n_pulled=0; n_installed=0; n_skipped=0; QUIT=0; drift=0

# pull_row LAYER SRC DST NAME: home -> repo. Refuses secret/machine patterns (lines are reported, never printed).
pull_row() {
  if grep -rEIq "$(pattern_for "$1")" "$3"; then
    echo "REFUSED (secret/machine pattern) at: $(grep -rEIn "$(pattern_for "$1")" "$3" | cut -d: -f1,2 | head -5 | tr '\n' ' ')" >&2
    echo "  fix the home file or move the value to ~/.secrets, then re-run" >&2
    return 1
  fi
  if [ -d "$3" ]; then mkdir -p "$2"; rsync -a --delete "$3/" "$2/"; else mkdir -p "$(dirname "$2")"; cp "$3" "$2"; fi
  echo "pulled: $3 -> $4"
}

# install_row SRC DST NAME: repo -> home. An existing home copy is backed up first (as install.sh does).
install_row() {
  if [ -e "$2" ]; then local rel="${2#"$HOME"/}"; mkdir -p "$BACKUP_DIR/$(dirname "$rel")"; cp -R "$2" "$BACKUP_DIR/$rel"; fi
  mkdir -p "$(dirname "$2")"
  if [ -d "$1" ]; then mkdir -p "$2"; rsync -a --delete "$1/" "$2/"; else cp "$1" "$2"; fi
  case "$2" in "$HOME"/.ssh/*) chmod 700 "$HOME/.ssh"; chmod 600 "$2" ;; esac
  echo "installed: $3 -> $2"
}

# merge_prompt KIND LAYER REPO_PATH SRC DST NAME: ask what to do with one row. KIND: drift|merged|nohome|norepo.
merge_prompt() {
  local kind="$1" layer="$2" repo_path="$3" src="$4" dst="$5" name="$6" opts ans overlay
  while :; do
    case "$kind" in
      merged) opts="[d]iff  [e]dit layer files  [s]kip  [q]uit" ;;
      nohome) opts="[i]nstall repo->home  [s]kip  [q]uit" ;;
      norepo) opts="[p]ull home->repo  [s]kip  [q]uit" ;;
      *)      opts="[d]iff  [p]ull home->repo  [i]nstall repo->home$([ -f "$dst" ] && echo "  [e]dit in $(pick_viewer files 2>/dev/null || echo viewer)" || true)  [s]kip  [q]uit" ;;
    esac
    printf '  %s\n  %s > ' "$name" "$opts"
    read -r ans || { QUIT=1; return; }
    case "$ans" in
      d) [ "$kind" = drift ] || [ "$kind" = merged ] && show_diff "$name" ;;
      p) [ "$kind" = merged ] || [ "$kind" = nohome ] && { echo "  not available here"; continue; }
         if pull_row "$layer" "$src" "$dst" "$name"; then n_pulled=$((n_pulled+1)); return; fi ;;
      i) [ "$kind" = merged ] || [ "$kind" = norepo ] && { echo "  not available here"; continue; }
         install_row "$src" "$dst" "$name"; n_installed=$((n_installed+1)); return ;;
      e) if [ "$kind" = merged ]; then
           overlay="$ROOT/$PROFILE/${repo_path%.json}.$PROFILE.json"
           "${EDITOR:-vi}" "$ROOT/common/$repo_path" $([ -f "$overlay" ] && echo "$overlay" || true)
           echo "  layer files edited by hand; re-run to see the new status"; return
         elif [ "$kind" = drift ] && [ -f "$dst" ] && [ -f "$src" ]; then
           v="$(pick_viewer files)" || { echo "  no file viewer found (${VIEWERS[*]})"; continue; }
           if ! "${v}_run" files "$src" "$dst"; then
             echo "  $v failed; no changes were assumed" >&2
             continue
           fi
           grep -EIq "$(pattern_for "$layer")" "$src" && echo "  warning: repo file now matches the secret/machine pattern; the commit hook will refuse it"
           compare "$src" "$dst" "$name"
           if [ "$KIND" = ok ]; then echo "  now in sync"; return; fi
           echo "  still differs: +$ADD -$DEL"
         else echo "  not available here"; fi ;;
      s) n_skipped=$((n_skipped+1)); return ;;
      q) QUIT=1; return ;;
      *) echo "  ?" ;;
    esac
  done
}

if [ "$CMD" = browse ]; then
  KEEP_STAGE=1; STAGE="$TMP/view"; mkdir -p "$STAGE/repo" "$STAGE/home"
  while read -r layer repo_path home_path flag <&3; do
    case "$layer" in ''|\#*) continue ;; esac
    [ "$layer" = common ] || [ "$layer" = "$PROFILE" ] || continue
    layer_present "$layer" || continue
    dst="${home_path/#\~/$HOME}"; name="$layer/$repo_path"
    case "$name" in *"$FILTER"*) ;; *) continue ;; esac
    if [ "${flag:-}" = merge ]; then src="$(merged_json "$repo_path")"; j=json; else src="$ROOT/$layer/$repo_path"; j=; fi
    [ ! -e "$src" ] || stage_side "$src" "$STAGE/repo/$name" "$j"
    [ ! -e "$dst" ] || stage_side "$dst" "$STAGE/home/$name" "$j"
  done 3< "$MANIFEST"
  v="$(pick_viewer dirs)" || { echo "no directory viewer found (${VIEWERS[*]}); meld and duodiff come from common/Brewfile. Use 'sync.sh merge' for per-file viewing." >&2; exit 1; }
  echo "view only: staged copies, \$HOME and ~ expanded, credential lines redacted; edits here are not saved. Use 'sync.sh merge' to change files."
  "${v}_run" dirs "$STAGE/repo" "$STAGE/home"
  exit 0
fi

[ "$CMD" != merge ] || [ -t 0 ] || [ -n "${SYNC_ASSUME_TTY:-}" ] || { echo "merge needs a terminal (stdin is not a tty)" >&2; exit 2; }

while read -r layer repo_path home_path flag <&3; do
  [ "$QUIT" = 0 ] || break
  case "$layer" in ''|\#*) continue ;; esac
  [ "$layer" = common ] || [ "$layer" = "$PROFILE" ] || continue
  layer_present "$layer" || continue
  dst="${home_path/#\~/$HOME}"
  name="$layer/$repo_path"
  case "$name" in *"$FILTER"*) ;; *) continue ;; esac
  if [ "${flag:-}" = merge ]; then src="$(merged_json "$repo_path")"; else src="$ROOT/$layer/$repo_path"; fi
  if [ ! -e "$dst" ]; then
    row "$RED" "missing-home" "$name" "$dst"; drift=1; n_missing=$((n_missing+1))
    [ "$CMD" != merge ] || merge_prompt nohome "$layer" "$repo_path" "$src" "$dst" "$name"
    continue
  fi
  if [ "${flag:-}" = merge ]; then
    compare "$src" "$dst" "$name" json
    if [ "$KIND" = ok ]; then row "$GRN" ok "$name" "(merged)"; n_ok=$((n_ok+1)); continue; fi
    drift=1; n_drift=$((n_drift+1))
    row "$YEL" drift "$name" "+$ADD -$DEL (merged with $PROFILE overlay)"
    case "$CMD" in
      diff) show_diff "$name" ;;
      merge) show_diff "$name"; merge_prompt merged "$layer" "$repo_path" "$src" "$dst" "$name" ;;
      pull)
        echo "  merged files are not pulled automatically; edit the layer files by hand."
        echo "  top-level keys only in home: $(jq -rn --slurpfile h "$dst" --slurpfile m "$src" '(($h[0]|keys)-($m[0]|keys))|join(",")')" ;;
    esac
    continue
  fi
  if [ ! -e "$src" ]; then
    row "$RED" "missing-repo" "$name"; drift=1; n_missing=$((n_missing+1))
    [ "$CMD" != merge ] || merge_prompt norepo "$layer" "$repo_path" "$src" "$dst" "$name"
    continue
  fi
  compare "$src" "$dst" "$name"
  if [ "$KIND" = ok ]; then row "$GRN" ok "$name"; n_ok=$((n_ok+1)); continue; fi
  drift=1; n_drift=$((n_drift+1))
  case "$CMD" in
    check) row "$YEL" drift "$name" "+$ADD -$DEL" ;;
    diff) row "$YEL" drift "$name" "+$ADD -$DEL"; show_diff "$name" ;;
    merge) row "$YEL" drift "$name" "+$ADD -$DEL"; show_diff "$name"; merge_prompt drift "$layer" "$repo_path" "$src" "$dst" "$name" ;;
    pull) if pull_row "$layer" "$src" "$dst" "$name"; then n_pulled=$((n_pulled+1)); fi ;;
  esac
done 3< "$MANIFEST"

if [ "$CMD" = check ] || [ "$CMD" = diff ]; then
  echo "$n_ok ok, $n_drift drift, $n_missing missing"
  [ "$drift" = 0 ] || echo "${DIM}+ = only in home, - = only in repo (both sides normalized: \$HOME and ~ expanded)${RST}"
fi
if [ "$CMD" = merge ]; then
  echo "pulled $n_pulled, installed $n_installed, skipped $n_skipped$([ -d "$BACKUP_DIR" ] && echo "; backups: $BACKUP_DIR" || true)"
  [ "$n_pulled" = 0 ] || git -C "$ROOT" status --short
fi
if [ "$CMD" = pull ]; then
  git -C "$ROOT" status --short
  layer_present work && git -C "$ROOT/work" status --short || true
fi
{ [ "$CMD" = check ] || [ "$CMD" = diff ]; } && [ "$drift" = 1 ] && exit 1
exit 0
