#!/usr/bin/env bash
# Lazy nvm: node and npm's global bin are on PATH without sourcing nvm.sh, nvm
# loads on first use, and install.sh disables the installer's eager load.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fail=0
pass() { printf '  ok    %s\n' "$1"; }
failed() { printf '  FAIL  %s\n' "$1"; fail=1; }

T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
export HOME="$T/home" NVM_DIR="$T/nvm" GIT_CONFIG_NOSYSTEM=1
unset GIT_CONFIG_GLOBAL XDG_CONFIG_HOME
mkdir -p "$HOME" "$NVM_DIR/alias" "$T/global/bin"
echo 24 >"$NVM_DIR/alias/default"
for v in v24.9.0 v24.18.0 v240.0.0; do
  mkdir -p "$NVM_DIR/versions/node/$v/bin"
  printf '#!/bin/sh\necho %s\n' "$v" >"$NVM_DIR/versions/node/$v/bin/node"
  printf '#!/bin/sh\necho %s\n' "$T/global" >"$NVM_DIR/versions/node/$v/bin/npm"
  chmod +x "$NVM_DIR/versions/node/$v/bin"/*
done
echo 'NVM_LOADED=1; nvm() { echo "real nvm $*"; }' >"$NVM_DIR/nvm.sh"

out="$(PATH=/usr/bin:/bin bash -c '. "$1"; node; echo "${NVM_LOADED:-0}"; echo "$PATH"; nvm ls' _ "$ROOT/shell/node.sh")"
{ read -r ver; read -r loaded; read -r path; read -r nvmout; } <<<"$out"
[ "$ver" = v24.18.0 ] && pass "highest matching version" || failed "highest matching version (got $ver)"
[ "$loaded" = 0 ] && pass "nvm.sh not sourced at start" || failed "nvm.sh not sourced at start"
case ":$path:" in *":$T/global/bin:"*) pass "npm global bin on PATH" ;; *) failed "npm global bin on PATH: $path" ;; esac
[ "$nvmout" = "real nvm ls" ] && pass "nvm loads on first use" || failed "nvm loads on first use (got $nvmout)"

cat >"$T/bashrc" <<'RC'
export NVM_DIR="$HOME/.nvm"
[ -s "$NVM_DIR/nvm.sh" ] && \. "$NVM_DIR/nvm.sh"  # This loads nvm
[ -s "$NVM_DIR/bash_completion" ] && \. "$NVM_DIR/bash_completion"  # This loads nvm bash_completion
RC
ln -s "$T/bashrc" "$HOME/.bashrc"
bash "$ROOT/install.sh" >/dev/null
bash "$ROOT/install.sh" >/dev/null
[ "$(grep -c '^# disabled, shell/node.sh loads nvm: \[' "$T/bashrc")" = 1 ] \
  && pass "eager load disabled once" || failed "eager load disabled once: $(cat "$T/bashrc")"
grep -q '^\[ -s "$NVM_DIR/bash_completion"' "$T/bashrc" && pass "completion line kept" || failed "completion line kept"
[ -L "$HOME/.bashrc" ] && pass "symlinked bashrc stays a symlink" || failed "symlinked bashrc stays a symlink"

[ "$fail" -eq 0 ] && echo PASS || echo FAIL
exit "$fail"
