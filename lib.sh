# Shared helpers for install.sh and sync.sh. Sourced, not executed.
# Expects ROOT and PROFILE to be set by the caller.

# The work layer is a private submodule; it is absent until `git submodule update --init work`.
layer_present() { [ "$1" != work ] || [ -e "$ROOT/work/.git" ]; }

# Manifest rows flagged `merge` are JSON files built from common/<path> deep-merged with the
# profile overlay <profile>/<path with .json -> .<profile>.json>. Objects merge; arrays replace.
# Prints the path of the merged result (in $TMP).
merged_json() {
  local base="$ROOT/common/$1" overlay="$ROOT/$PROFILE/${1%.json}.$PROFILE.json" out="$TMP/merged.json"
  command -v jq >/dev/null || { echo "jq is required for merged files" >&2; exit 1; }
  if layer_present "$PROFILE" && [ -f "$overlay" ]; then
    jq -s '.[0] * .[1]' "$base" "$overlay" > "$out" || return 1
  else
    jq . "$base" > "$out" || return 1
  fi
  echo "$out"
}

# True when a merged JSON file and the installed file are equivalent (key order ignored).
json_same() { [ -e "$2" ] && [ "$(jq -S . "$1")" = "$(jq -S . "$2" 2>/dev/null)" ]; }

# Expand $HOME, ${HOME} and ~/ to the literal home path so templated repo files compare equal to
# expanded home files. Binary files are copied untouched. Usage: norm_file IN OUT
norm_file() {
  local h; h="$(printf '%s' "$HOME" | sed 's/[#&\\]/\\&/g')"
  if [ -s "$1" ] && ! grep -qI . "$1" 2>/dev/null; then cp "$1" "$2"; return; fi
  sed -e 's#\${HOME}#'"$h"'#g' -e 's#\$HOME#'"$h"'#g' -e 's#~/#'"$h"'/#g' "$1" > "$2"
}

# Same for a directory tree. Usage: norm_tree IN_DIR OUT_DIR
norm_tree() {
  cp -R "$1" "$2"
  find "$2" -type f ! -name .DS_Store | while IFS= read -r f; do norm_file "$f" "$f.norm" && mv "$f.norm" "$f"; done
}
