#!/usr/bin/env bash
# Test sync.sh (check, diff, browse, merge) in a scratch copy of the repo and a scratch $HOME,
# with stubbed viewers. Never touches the real $HOME or the real repo. Usage: ./test-sync.sh
set -uo pipefail

SRC="$(cd "$(dirname "$0")" && pwd)"
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
R="$W/repo"; H="$W/home"; STUBS="$W/bin"
cp -R "$SRC" "$R"; mkdir -p "$H" "$STUBS"
FAKE="ghp_$(printf 'Z%.0s' $(seq 24))"   # obviously fake; exists only in the scratch home
NAME="MY_API_TO""KEN"   # split so this file itself does not trip the secret guard
pass=0; fail=0

# Stubs record the chosen viewer; file comparisons simulate taking the home side.
cat > "$STUBS/meld" <<STUB
#!/bin/sh
echo "meld \$#" > "$W/meld.log"
if [ "\${MELD_FAIL:-}" = 1 ]; then exit 1; fi
if [ -d "\$2" ]; then grep -rh "redacted:" "\$2" > "$W/meld-home.txt"; grep -rl "$FAKE" "\$2" > "$W/meld-leak.txt"; else cp "\$2" "\$1"; fi
true
STUB
cat > "$STUBS/duodiff" <<STUB
#!/bin/sh
echo "duodiff \$#" > "$W/duodiff.log"
if [ -d "\$2" ]; then grep -rh "redacted:" "\$2" > "$W/duodiff-home.txt"; grep -rl "$FAKE" "\$2" > "$W/duodiff-leak.txt"; else cp "\$2" "\$1"; fi
true
STUB
printf '#!/bin/sh\ncp "$2" "$1"\n' > "$STUBS/vimdiff"; chmod +x "$STUBS"/*

S() { env HOME="$H" PATH="$STUBS:$PATH" SYNC_ASSUME_TTY=1 "$R/sync.sh" "$@"; }
check() { # check "name" command...   (passes when the command succeeds)
  local n="$1"; shift
  if "$@" >/dev/null 2>&1; then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: $n"; fi
}
has() { grep -q -- "$2" <<<"$1"; }
reset_home() { rm -rf "$H" "$R"; cp -R "$SRC" "$R"; mkdir -p "$H"; env HOME="$H" "$R/install.sh" --profile personal >/dev/null 2>&1; }

reset_home
# --- check
check "clean install checks clean" S check --color=never
printf 'export PATH="$PATH:%s/.docker/bin"\n' "$H" >> "$H/.zprofile"
printf 'export PATH="$PATH:$HOME/.docker/bin"\n' >> "$R/common/.zprofile"
check "expanded \$HOME is not drift" S check --color=never .zprofile
echo '" local edit' >> "$H/.vimrc"
out="$(S check --color=never 2>&1)"; rc=$?
check "drift exits 1" test "$rc" = 1
check "drift line has counts" has "$out" 'drift .*common/.vimrc +1 -0'
ESC=$'\e'
check "no color when piped" bash -c '! grep -q "$2" <<<"$1"' _ "$out" "$ESC"
check "--color=always colors" has "$(S check --color=always 2>&1)" "$ESC"
check "NO_COLOR wins" bash -c '! env HOME="$1" NO_COLOR=1 "$2/sync.sh" check --color=always | grep -q "$3"' _ "$H" "$R" "$ESC"
rm "$H/.bash_profile"; mv "$R/personal/.bashrc" "$R/personal/.bashrc.off"
out="$(S check --color=never 2>&1)"
check "missing-home reported" has "$out" 'missing-home .*personal/.bash_profile'
check "missing-repo reported" has "$out" 'missing-repo .*personal/.bashrc'
mv "$R/personal/.bashrc.off" "$R/personal/.bashrc"

# --- diff and redaction
reset_home; echo '" local edit' >> "$H/.vimrc"; printf 'export %s=%s\n' "$NAME" "$FAKE" >> "$H/.vimrc"
out="$(S diff vimrc --color=never 2>&1)"
check "diff shows edit" has "$out" '^+" local edit'
check "diff hides token" bash -c '! grep -q "$1" <<<"$2"' _ "$FAKE" "$out"
check "diff marks redaction" has "$out" '^+<redacted:'
check "filter limits output" bash -c '! grep -q "zprofile" <<<"$1"' _ "$out"
sed -i '' "s/Z\{24\}/Y$(printf 'Z%.0s' $(seq 23))/" "$H/.vimrc"
check "changed secret still differs" has "$(S diff vimrc --color=never 2>&1)" 'redacted:'

# --- merge (stdin piped, SYNC_ASSUME_TTY=1)
reset_home; echo '" local edit' >> "$H/.vimrc"; rm "$H/.bash_profile"
out="$(printf 'p\ni\n' | S merge --color=never 2>&1)"
check "merge pulls file" grep -q 'local edit' "$R/common/.vimrc"
check "merge installs missing file" test -f "$H/.bash_profile"
check "merge summary" has "$out" 'pulled 1, installed 1'
check "merge without tty refuses" bash -c '! env HOME="$H" "$R/sync.sh" merge </dev/null'
reset_home; printf 'export %s=%s\n' "$NAME" "$FAKE" >> "$H/.vimrc"
out="$(printf 'p\ns\n' | S merge --color=never 2>&1)"
check "merge refuses secret pull" has "$out" 'REFUSED'
check "secret not copied to repo" bash -c '! grep -q "$1" "$2"' _ "$FAKE" "$R/common/.vimrc"
reset_home; echo '" local edit' >> "$H/.vimrc"
printf 'i\n' | S merge vimrc --color=never >/dev/null 2>&1
check "install restores repo content" bash -c '! grep -q "local edit" "$1"' _ "$H/.vimrc"
check "install backs up replaced file" bash -c 'grep -rq "local edit" "$1"/.dotfiles-backup' _ "$H"
reset_home; echo x >> "$H/.claude/sounds/extra.txt"
printf 'p\n' | S merge sounds --color=never >/dev/null 2>&1
check "merge pulls directory" test -f "$R/common/claude/sounds/extra.txt"
reset_home; echo '" local edit' >> "$H/.vimrc"
out="$(printf 'e\n' | S merge vimrc --color=never 2>&1)"
check "edit uses first viewer (meld stub)" test -f "$W/meld.log"
check "edit reports sync" has "$out" 'now in sync'
reset_home; echo '" local edit' >> "$H/.vimrc"; rm -f "$W/meld.log" "$W/duodiff.log"
out="$(printf 'e\n' | env DOTFILES_VIEWERS="duodiff meld vimdiff" HOME="$H" PATH="$STUBS:$PATH" SYNC_ASSUME_TTY=1 "$R/sync.sh" merge vimrc --color=never 2>&1)"
check "override puts duodiff first" test -f "$W/duodiff.log"
check "override does not invoke meld" test ! -f "$W/meld.log"
reset_home; echo '" local edit' >> "$H/.vimrc"
out="$(printf 'e\nq\n' | env MELD_FAIL=1 HOME="$H" PATH="$STUBS:$PATH" SYNC_ASSUME_TTY=1 "$R/sync.sh" merge vimrc --color=never 2>&1)"
check "meld failures are reported" has "$out" 'meld failed'
reset_home; echo '" local edit' >> "$H/.vimrc"; rm -f "$W/duodiff.log"
out="$(printf 'e\n' | env DOTFILES_VIEWERS="vimdiff duodiff" HOME="$H" PATH="$STUBS:$PATH" SYNC_ASSUME_TTY=1 "$R/sync.sh" merge vimrc --color=never 2>&1)"
check "override puts vimdiff first" test ! -f "$W/duodiff.log"

# --- browse
reset_home; printf 'export %s=%s\n' "$NAME" "$FAKE" >> "$H/.vimrc"
S browse >/dev/null 2>&1
check "browse runs meld on two dirs" grep -q 'meld 2' "$W/meld.log"
check "browse view is redacted" grep -q 'redacted:' "$W/meld-home.txt"
check "browse view has no token" test ! -s "$W/meld-leak.txt"
out="$(env DOTFILES_VIEWERS="unavailable duodiff" HOME="$H" PATH="$STUBS:$PATH" "$R/sync.sh" browse 2>&1)"
check "browse falls back from an unavailable viewer" has "$out" 'unavailable not available for dirs; using duodiff'
check "fallback uses duodiff" grep -q 'duodiff 2' "$W/duodiff.log"
out="$(env DOTFILES_VIEWERS="vimdiff duodiff" HOME="$H" PATH="$STUBS:$PATH" "$R/sync.sh" browse 2>&1)"
check "browse falls through with a note" has "$out" 'vimdiff not available for dirs; using duodiff'
out="$(env DOTFILES_VIEWERS="vimdiff" HOME="$H" PATH="$STUBS:$PATH" "$R/sync.sh" browse 2>&1)"; rc=$?
check "browse with no dir viewer fails clearly" test "$rc" = 1
check "browse points to merge" has "$out" "sync.sh merge"

echo "$pass passed, $fail failed"
[ "$fail" = 0 ]
