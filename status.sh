#!/usr/bin/env bash
# Report installed dotfiles against the manifest, without modifying either copy.
# Usage: status.sh [--profile personal|work] [--diff]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
PROFILE=""
SHOW_DIFF=0

while [ $# -gt 0 ]; do
  case "$1" in
    --profile)
      # The profile option was supplied without a value; no comparison was performed.
      [ $# -ge 2 ] || { echo "missing value for --profile" >&2; exit 2; }
      PROFILE="$2"; shift 2 ;;
    # Show content differences in addition to the status report.
    --diff) SHOW_DIFF=1; shift ;;
    # Print the script description and usage without checking files.
    -h|--help) sed -n '2,3p' "$0"; exit 0 ;;
    # An unrecognized argument prevents the report from running.
    *) echo "unknown arg: $1" >&2; exit 2 ;;
  esac
done

if [ -z "$PROFILE" ] && [ -f "$HOME/.dotfiles-profile" ]; then
  PROFILE="$(cat "$HOME/.dotfiles-profile")"
fi
case "$PROFILE" in
  personal|work) ;;
  # A valid profile must be supplied or saved before files can be selected.
  *) echo "profile required: --profile personal|work (or ~/.dotfiles-profile)" >&2; exit 2 ;;
esac

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
# shellcheck source=lib.sh
. "$ROOT/lib.sh"

# Color only interactive terminal output, unless NO_COLOR is set or TERM is dumb.
GREEN="" YELLOW="" RED="" CYAN="" RESET=""
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ] && [ "${TERM:-}" != dumb ]; then
  GREEN=$'\033[32m' YELLOW=$'\033[33m' RED=$'\033[31m'
  CYAN=$'\033[36m' RESET=$'\033[0m'
fi

ok=0
issues=0
errors=0
# Each status line shows the result, repository source, and home destination.
report() {
  local color=""
  case "$1" in
    OK) color="$GREEN" ;;
    DIFFERENT|UNAVAILABLE|MISSING*) color="$YELLOW" ;;
    ERROR) color="$RED" ;;
  esac
  printf '%s%-13s%s %s -> %s\n' "$color" "$1" "$RESET" "$2" "$3"
}

# Identify the profile used to select manifest entries.
printf '%sDotfiles status (profile: %s)%s\n' "$CYAN" "$PROFILE" "$RESET"
while read -r layer repo_path home_path flag; do
  case "$layer" in ''|\#*) continue ;; esac
  [ "$layer" = common ] || [ "$layer" = "$PROFILE" ] || continue
  dst="${home_path/#\~/$HOME}"
  label="$layer/$repo_path"

  if ! layer_present "$layer"; then
    # UNAVAILABLE: the private layer is not checked out, so it cannot be compared.
    report "UNAVAILABLE" "$label" "$dst"
    issues=$((issues + 1))
    continue
  fi
  # A work overlay may change a merged file even if the common file is present.
  if [ "${flag:-}" = merge ] && ! layer_present "$PROFILE"; then
    # UNAVAILABLE: the expected merged content cannot be determined without the overlay.
    report "UNAVAILABLE" "$label (work overlay)" "$dst"
    issues=$((issues + 1))
    continue
  fi

  src="$ROOT/$layer/$repo_path"
  if [ ! -e "$src" ]; then
    # MISSING REPO: the manifest source does not exist in the selected layer.
    report "MISSING REPO" "$label" "$dst"
    issues=$((issues + 1))
    continue
  fi
  if [ ! -e "$dst" ]; then
    # MISSING HOME: the source exists, but its destination has not been installed.
    report "MISSING HOME" "$label" "$dst"
    issues=$((issues + 1))
    continue
  fi

  if { [ -d "$src" ] && [ ! -d "$dst" ]; } ||
     { [ ! -d "$src" ] && [ -d "$dst" ]; }; then
    # DIFFERENT: one side is a directory and the other is a file.
    report "DIFFERENT" "$label (file/directory mismatch)" "$dst"
    issues=$((issues + 1))
    continue
  fi

  if [ "${flag:-}" = merge ]; then
    if ! src="$(merged_json "$repo_path")" || ! jq -S . "$src" > "$TMP/source.json" ||
       ! jq -S . "$dst" > "$TMP/home.json"; then
      # ERROR: the merged configuration could not be built or parsed for comparison.
      report "ERROR" "$label (invalid JSON or merge failed)" "$dst"
      errors=$((errors + 1))
      continue
    fi
    src="$TMP/source.json"
    compare_dst="$TMP/home.json"
  else
    compare_dst="$dst"
  fi

  if details="$(diff -rq "$src" "$compare_dst" 2>&1)"; then
    # OK: contents match, including JSON values after normalizing key order.
    report "OK" "$label" "$dst"
    ok=$((ok + 1))
  else
    rc=$?
    if [ "$rc" -eq 1 ]; then
      # DIFFERENT: both sides exist, but their contents differ.
      report "DIFFERENT" "$label" "$dst"
      if [ "$SHOW_DIFF" = 1 ]; then
        # Unified diffs show repository content as removals and home content as additions.
        diff_rc=0
        if [ -d "$src" ]; then
          diff -ru "$src" "$compare_dst" > "$TMP/diff" || diff_rc=$?
        else
          diff -u -L "$label (repo)" -L "$dst (home)" "$src" "$compare_dst" > "$TMP/diff" || diff_rc=$?
        fi
        if [ -n "$RESET" ]; then
          # Color diff headers, removed lines, added lines, and hunk markers.
          awk -v red="$RED" -v green="$GREEN" -v cyan="$CYAN" -v reset="$RESET" '
            /^--- / || /^\+\+\+ / || /^@@/ { print cyan $0 reset; next }
            /^-/ { print red $0 reset; next }
            /^\+/ { print green $0 reset; next }
            { print }
          ' "$TMP/diff"
        else
          cat "$TMP/diff"
        fi
        if [ "$diff_rc" -gt 1 ]; then
          # ERROR: the detailed comparison failed after drift was detected.
          report "ERROR" "$label (diff failed)" "$dst"
          errors=$((errors + 1))
        fi
      # Without --diff, show only the names of differing directory entries.
      elif [ -d "$src" ] && [ -d "$compare_dst" ]; then
        printf '%s\n' "$details" | sed 's/^/  /'
      fi
      issues=$((issues + 1))
    else
      # ERROR: diff could not complete; its diagnostic follows on standard error.
      report "ERROR" "$label" "$dst"
      printf '%s\n' "$details" >&2
      errors=$((errors + 1))
    fi
  fi
done < "$ROOT/manifest.txt"

# Summarize matching entries, entries needing attention, and comparison failures.
printf '\n%d up to date, %d different/missing/unavailable, %d error(s)\n' "$ok" "$issues" "$errors"
if [ "$PROFILE" = work ] && ! layer_present work; then
  # Show how to make the private layer available for a complete report.
  echo "Initialize the private layer: git submodule update --init --checkout work"
fi
# Exit 2 for errors, 1 for differences or missing entries, and 0 when all match.
[ "$errors" -eq 0 ] || exit 2
[ "$issues" -eq 0 ] || exit 1
