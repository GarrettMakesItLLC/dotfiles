# shellcheck shell=bash
# Node toolchain PATH.
# Sourced by shell/index.sh — not meant to be run directly.

# nvm, loaded lazily. Sourcing nvm.sh costs ~0.4 s of every shell start, so the
# default node's bin directory goes on PATH directly (non-interactive tooling that
# shells out to `node` still resolves it) and `nvm` itself loads on first use.
export NVM_DIR="${NVM_DIR:-$HOME/.nvm}"
if [ -s "$NVM_DIR/nvm.sh" ]; then
  _nvm_default="$(cat "$NVM_DIR/alias/default" 2>/dev/null)"
  _nvm_bin=""
  if [ -n "$_nvm_default" ]; then
    # Highest installed version matching the alias ("24" -> v24.x.y; "v24.1.0"
    # exact). Version sort, because a glob puts v24.9.0 after v24.18.0.
    _nvm_want="$NVM_DIR/versions/node/v${_nvm_default#v}"
    _nvm_bin="$(for _nvm_dir in "$_nvm_want"/bin "$_nvm_want".*/bin; do
      if [ -x "$_nvm_dir/node" ]; then printf '%s\n' "$_nvm_dir"; fi
    done | sort -V | tail -n 1)"
  fi
  if [ -n "$_nvm_bin" ]; then
    case ":$PATH:" in
      *":$_nvm_bin:"*) : ;;
      *) PATH="$_nvm_bin:$PATH" ;;
    esac
    export PATH
    nvm() {
      unset -f nvm
      # shellcheck disable=SC1091
      . "$NVM_DIR/nvm.sh"
      nvm "$@"
    }
  else
    # No resolvable default alias: fall back to the eager load.
    # shellcheck disable=SC1091
    . "$NVM_DIR/nvm.sh"
  fi
  unset _nvm_default _nvm_bin _nvm_want _nvm_dir
fi

# Put npm's global bin on PATH.
#
# Without this, `npm i -g <tool>` installs successfully into a directory nothing
# searches, so the binary exists and the command does not — which reads as a
# failed install. On this setup only `node` and `npm` were symlinked into
# ~/.local/bin by hand, leaving pnpm, corepack, shellcheck and vercel installed
# but unreachable.
#
# Derived from `npm prefix -g` rather than hardcoded: pinning the path would
# silently stop resolving the moment node's version changes.
if command -v npm >/dev/null 2>&1; then
  _npm_global_bin="$(npm prefix -g 2>/dev/null)/bin"
  if [ -d "$_npm_global_bin" ]; then
    case ":$PATH:" in
      *":$_npm_global_bin:"*) : ;;
      *) PATH="$_npm_global_bin:$PATH" ;;
    esac
    export PATH
  fi
  unset _npm_global_bin
fi
