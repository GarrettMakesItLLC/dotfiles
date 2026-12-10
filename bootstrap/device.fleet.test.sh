#!/usr/bin/env bash
# device.sh against a fixture workspace: a moved floating tag still fetches, and
# a checkout the manifest does not name fails the run. Hermetic: fake HOME, stub
# toolchain, local remotes.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fail=0
pass() { printf '  ok    %s\n' "$1"; }
failed() { printf '  FAIL  %s\n' "$1"; fail=1; }

T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
export HOME="$T/home" WORKSPACE="$T/ws" NVM_DIR="$T/nvm" GIT_CONFIG_NOSYSTEM=1
unset GIT_CONFIG_GLOBAL XDG_CONFIG_HOME
mkdir -p "$HOME/dotclaude/.git" "$WORKSPACE/Tools" "$NVM_DIR" "$T/bin"
touch "$HOME/.bashrc"
git config --global user.name t
git config --global user.email t@t
git config --global init.defaultBranch main
git config --global fetch.prune true
git config --global fetch.pruneTags true

echo ':' >"$NVM_DIR/nvm.sh"
printf '#!/bin/sh\necho v24.0.0\n' >"$T/bin/node"
printf '#!/bin/sh\n[ "$1" = prefix ] && { echo %s; exit; }\necho 10.8.2\n' "$T" >"$T/bin/npm"
printf '#!/bin/sh\necho "gh version 2.0.0"\n' >"$T/bin/gh"
chmod +x "$T/bin"/*
export PATH="$T/bin:$PATH"

# Every manifest repo already "checked out", so nothing is cloned.
while IFS=$'\t' read -r slug role _; do
  case "${slug:-}" in ''|\#*) continue ;; esac
  name="${slug##*/}"
  case "$role:$name" in
    product:*|*:dotfiles|retired:*) git init -q "$WORKSPACE/$name" ;;
    *:ci) ;;
    *) git init -q "$WORKSPACE/Tools/$name" ;;
  esac
done <"$HERE/repos.tsv"

up="$T/up"
git init -q "$up"
git -C "$up" commit -q --allow-empty -m 1
git -C "$up" tag v1
git clone -q "$up" "$WORKSPACE/Tools/ci"
move_tag() { git -C "$up" commit -q --allow-empty -m more && git -C "$up" tag -f v1 >/dev/null; }

move_tag
git -C "$WORKSPACE/Tools/ci" fetch -q origin 2>/dev/null \
  && failed "precondition: a moved tag is rejected" || pass "precondition: a moved tag is rejected"

out="$(bash "$HERE/device.sh" --no-install 2>&1)"
rc=$?
[ "$rc" -eq 0 ] && pass "listed and retired checkouts only -> exit 0" \
  || failed "listed and retired checkouts only -> exit 0 (rc=$rc): $out"

move_tag
git -C "$WORKSPACE/Tools/ci" fetch -q origin && pass "moved tag fetches" || failed "moved tag fetches"
[ "$(git -C "$WORKSPACE/Tools/ci" rev-parse v1)" = "$(git -C "$up" rev-parse v1)" ] \
  && pass "v1 follows upstream" || failed "v1 follows upstream"

bash "$HERE/device.sh" --no-install >/dev/null 2>&1
n="$(git -C "$WORKSPACE/Tools/ci" config --get-all remote.origin.fetch | grep -c 'refs/tags')"
[ "$n" -eq 1 ] && pass "refspec added once" || failed "refspec added once (got $n)"

git init -q "$WORKSPACE/stray"
git init -q "$WORKSPACE/Tools/stray-tool"
out="$(bash "$HERE/device.sh" --no-install 2>&1)"
rc=$?
[ "$rc" -ne 0 ] && pass "unlisted checkout -> non-zero" || failed "unlisted checkout -> non-zero"
case "$out" in *"$WORKSPACE/stray "*"$WORKSPACE/Tools/stray-tool "*) pass "both strays named" ;;
  *) failed "both strays named: $out" ;;
esac

bash "$HERE/device.sh" --no-install --only dotfiles >/dev/null 2>&1 \
  && pass "--only skips the fleet gate" || failed "--only skips the fleet gate"

[ "$fail" -eq 0 ] && echo PASS || echo FAIL
exit "$fail"
