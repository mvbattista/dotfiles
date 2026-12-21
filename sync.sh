#!/usr/bin/env bash
# Keep $HOME and this repo aligned, per manifest.txt.
#   sync.sh check   status per tracked file (colored on a tty; --color=always|never, NO_COLOR); non-zero exit on drift
#   sync.sh diff [filter]   colored unified diff per drifted file (repo -, home +); secrets redacted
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

case "$CMD" in check|diff|pull) ;; *) echo "usage: sync.sh check|diff|pull|push|scan [filter] [--color=always|never]" >&2; exit 2 ;; esac

if [ "$COLOR" != never ] && [ -z "${NO_COLOR:-}" ] && { [ "$COLOR" = always ] || [ -t 1 ]; }; then
  RED=$'\e[31m'; GRN=$'\e[32m'; YEL=$'\e[33m'; DIM=$'\e[2m'; RST=$'\e[0m'
else RED=; GRN=; YEL=; DIM=; RST=; fi
row() { printf '%s%-13s%s %s' "$1" "$2" "$RST" "$3"; [ -z "${4:-}" ] || printf ' %s%s%s' "$DIM" "$4" "$RST"; echo; }

# compare REPO_PATH HOME_PATH NAME [json]: sets KIND (ok|drift), ADD (lines only in home), DEL (only in repo).
# Both sides are normalized ($HOME / ~ expanded) and credential lines redacted, staged at
# $TMP/n/{repo,home}/NAME so `diff` can print them with clean headers.
compare() {
  local a="$TMP/n/repo/$3" b="$TMP/n/home/$3" d
  rm -rf "$TMP/n"; mkdir -p "$(dirname "$a")" "$(dirname "$b")"; ADD=0; DEL=0
  if [ "${4:-}" = json ]; then jq -S . "$1" > "$a"; jq -S . "$2" > "$b" 2>/dev/null || : > "$b"
  elif [ -d "$1" ] && [ -d "$2" ]; then norm_tree "$1" "$a"; norm_tree "$2" "$b"
  elif [ -f "$1" ] && [ -f "$2" ]; then norm_file "$1" "$a"; norm_file "$2" "$b"
  else KIND=drift; return; fi
  redact_any "$a" "$CRED_RE"; redact_any "$b" "$CRED_RE"
  if d="$(diff -ru "$a" "$b" 2>&1)"; then KIND=ok; return; fi
  KIND=drift
  read -r ADD DEL < <(printf '%s\n' "$d" | awk '/^\+\+\+ /||/^--- /{next} /^\+/{a++} /^-/{r++} END{print a+0, r+0}')
}

# Print the staged diff for NAME (after compare). Color follows the same switch as the status rows.
show_diff() {
  local c=never; [ -n "$GRN" ] && c=always
  ( cd "$TMP/n" && git --no-pager diff --no-index --no-prefix --color="$c" "repo/$1" "home/$1" ) || true
}

drift=0; n_ok=0; n_drift=0; n_missing=0
while read -r layer repo_path home_path flag; do
  case "$layer" in ''|\#*) continue ;; esac
  [ "$layer" = common ] || [ "$layer" = "$PROFILE" ] || continue
  layer_present "$layer" || continue
  dst="${home_path/#\~/$HOME}"
  name="$layer/$repo_path"
  case "$name" in *"$FILTER"*) ;; *) continue ;; esac
  [ -e "$dst" ] || { row "$RED" "missing-home" "$name" "$dst"; drift=1; n_missing=$((n_missing+1)); continue; }
  if [ "${flag:-}" = merge ]; then
    src="$(merged_json "$repo_path")"
    compare "$src" "$dst" "$name" json
    if [ "$KIND" = ok ]; then row "$GRN" ok "$name" "(merged)"; n_ok=$((n_ok+1)); continue; fi
    drift=1; n_drift=$((n_drift+1))
    row "$YEL" drift "$name" "+$ADD -$DEL (merged with $PROFILE overlay)"
    [ "$CMD" != diff ] || show_diff "$name"
    if [ "$CMD" = pull ]; then
      echo "  merged files are not pulled automatically; edit the layer files by hand."
      echo "  top-level keys only in home: $(jq -rn --slurpfile h "$dst" --slurpfile m "$src" '(($h[0]|keys)-($m[0]|keys))|join(",")')"
    fi
    continue
  fi
  src="$ROOT/$layer/$repo_path"
  [ -e "$src" ] || { row "$RED" "missing-repo" "$name"; drift=1; n_missing=$((n_missing+1)); continue; }
  compare "$src" "$dst" "$name"
  if [ "$KIND" = ok ]; then row "$GRN" ok "$name"; n_ok=$((n_ok+1)); continue; fi
  drift=1; n_drift=$((n_drift+1))
  if [ "$CMD" = check ] || [ "$CMD" = diff ]; then
    row "$YEL" drift "$name" "+$ADD -$DEL"
    [ "$CMD" != diff ] || show_diff "$name"
  elif grep -rEIq "$(pattern_for "$layer")" "$dst"; then
    echo "REFUSED (secret/machine pattern) at: $(grep -rEIn "$(pattern_for "$layer")" "$dst" | cut -d: -f1,2 | head -5 | tr '\n' ' ')" >&2
    echo "  fix the home file or move the value to ~/.secrets, then re-run" >&2
  else
    if [ -d "$dst" ]; then mkdir -p "$src"; rsync -a --delete "$dst/" "$src/"; else cp "$dst" "$src"; fi
    echo "pulled: $dst -> $name"
  fi
done < "$MANIFEST"

if [ "$CMD" = check ] || [ "$CMD" = diff ]; then
  echo "$n_ok ok, $n_drift drift, $n_missing missing"
  [ "$drift" = 0 ] || echo "${DIM}+ = only in home, - = only in repo (both sides normalized: \$HOME and ~ expanded)${RST}"
fi
if [ "$CMD" = pull ]; then
  git -C "$ROOT" status --short
  layer_present work && git -C "$ROOT/work" status --short || true
fi
{ [ "$CMD" = check ] || [ "$CMD" = diff ]; } && [ "$drift" = 1 ] && exit 1
exit 0
