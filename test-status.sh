#!/usr/bin/env bash
# Exercise status.sh using a disposable repository and HOME.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
R="$T/repo"; H="$T/home"
mkdir -p "$R/common/dir" "$R/personal" "$R/work" "$H/dir"
cp "$ROOT/status.sh" "$ROOT/lib.sh" "$R/"
cat > "$R/manifest.txt" <<'EOF'
common file ~/file
common dir ~/dir
common settings.json ~/settings.json merge
personal personal-file ~/personal-file
work work-file ~/work-file
EOF
printf 'same\n' > "$R/common/file"; cp "$R/common/file" "$H/file"
printf 'same\n' > "$R/common/dir/item"; cp "$R/common/dir/item" "$H/dir/item"
printf '{"a":1,"b":2}\n' > "$R/common/settings.json"
printf '{"b":2,"a":1}\n' > "$H/settings.json"
printf 'personal\n' > "$R/personal/personal-file"; cp "$R/personal/personal-file" "$H/personal-file"
printf 'personal\n' > "$H/.dotfiles-profile"

run() {
  local expected="$1"; shift
  local rc=0
  HOME="$H" bash "$R/status.sh" "$@" > "$T/out" 2>&1 || rc=$?
  if [ "$rc" -ne "$expected" ]; then
    echo "Expected exit $expected, got $rc: $*" >&2
    cat "$T/out" >&2
    exit 1
  fi
}
contains() {
  if ! grep -Fq -- "$1" "$T/out"; then
    echo "Missing output: $1" >&2
    cat "$T/out" >&2
    exit 1
  fi
}
not_contains() {
  if grep -Fq -- "$1" "$T/out"; then
    echo "Unexpected output: $1" >&2
    cat "$T/out" >&2
    exit 1
  fi
}

run 0
contains '4 up to date, 0 different/missing/unavailable, 0 error(s)'
contains 'OK            common/settings.json'
run 0 --diff
contains '4 up to date, 0 different/missing/unavailable, 0 error(s)'

printf 'changed\n' > "$H/file"
printf 'extra\n' > "$H/dir/extra"
run 1
contains 'DIFFERENT     common/file'
contains 'DIFFERENT     common/dir'
contains 'extra'
not_contains '+changed'

printf 'nested change\n' > "$H/dir/item"
run 1 --diff --profile personal
contains '--- common/file (repo)'
contains "+++ $H/file (home)"
contains '-same'
contains '+changed'
contains '+nested change'
contains 'extra'
not_contains $'\033['
printf 'same\n' > "$H/dir/item"

rm "$H/file" "$R/personal/personal-file"
run 1
contains 'MISSING HOME  common/file'
contains 'MISSING REPO  personal/personal-file'

cp "$R/common/file" "$H/file"
cp "$H/personal-file" "$R/personal/personal-file"
rm "$H/dir/extra"
mv "$H/dir" "$H/dir-backup"
printf 'not a directory\n' > "$H/dir"
run 1
contains 'DIFFERENT     common/dir (file/directory mismatch)'
rm "$H/dir"; mv "$H/dir-backup" "$H/dir"
printf '{"a":3}\n' > "$H/settings.json"
run 1
contains 'DIFFERENT     common/settings.json'
run 1 --diff
contains '--- common/settings.json (repo)'
contains '+++ '"$H"'/settings.json (home)'
contains '-  "a": 1,'
contains '+  "a": 3'
printf '{invalid\n' > "$H/settings.json"
run 2
contains 'ERROR         common/settings.json'
printf '{"a":1,"b":2}\n' > "$H/settings.json"
printf '{invalid\n' > "$R/common/settings.json"
run 2
contains 'ERROR         common/settings.json'
printf '{"a":1,"b":2}\n' > "$R/common/settings.json"

run 1 --profile work
contains 'UNAVAILABLE   work/work-file'
contains 'UNAVAILABLE   common/settings.json (work overlay)'
contains 'git submodule update --init --checkout work'

mkdir "$R/work/.git"
printf 'work\n' > "$R/work/work-file"; cp "$R/work/work-file" "$H/work-file"
printf '{"b":3}\n' > "$R/work/settings.work.json"
printf '{"b":3,"a":1}\n' > "$H/settings.json"
run 0 --profile work
contains '4 up to date, 0 different/missing/unavailable, 0 error(s)'
printf '{"a":1,"b":2}\n' > "$H/settings.json"
run 1 --profile work
contains 'DIFFERENT     common/settings.json'
run 1 --diff --profile work
contains '-  "b": 3'
contains '+  "b": 2'

run 2 --profile
contains 'missing value for --profile'
run 2 --profile invalid
contains 'profile required'
rm "$H/.dotfiles-profile"
run 2
contains 'profile required'

echo "All status checks passed."
