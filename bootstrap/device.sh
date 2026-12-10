#!/usr/bin/env bash
# Bring a fresh machine to a working state: toolchain, agent config, the repo
# fleet, and dependencies.
#
#   git clone git@github.com:GarrettMakesItLLC/dotfiles.git ~/dotfiles
#   bash ~/dotfiles/bootstrap/device.sh
#
# Idempotent — re-run it any time. It never overwrites a repo that already
# exists, and every install step is skipped when already satisfied.
#
# Anything needing sudo is REPORTED, never installed. A bootstrap script that
# silently escalates is one nobody can read before running.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORKSPACE="${WORKSPACE:-$HOME/workspace}"
# Only for dotclaude, which is not in the manifest — it is a prerequisite of the
# manifest step rather than a member of the fleet. Every other repo carries its
# own owner in repos.tsv, because they are not all under one org.
DOTCLAUDE_SLUG=GarrettMakesItLLC/dotclaude
MANIFEST="$HERE/repos.tsv"

NODE_MAJOR=24
NPM_VERSION=10.8.2

INCLUDE_ARCHIVES=0
DO_INSTALL=1
ONLY=""

while [ $# -gt 0 ]; do
  case "$1" in
    --all) INCLUDE_ARCHIVES=1 ;;
    --no-install) DO_INSTALL=0 ;;
    --only) ONLY="${2:-}"; shift ;;
    -h|--help)
      cat <<'USAGE'
device.sh — set up this machine

  --all           also clone archived repos
  --no-install    clone and link only; skip dependency installs (fast)
  --only <repo>   act on one repo from the manifest
  -h, --help      this
USAGE
      exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
  shift
done

START_TS=$SECONDS
MISSING=()   # needs a human
NOTES=()     # done, but worth reading

say()  { printf '\n\033[1m%s\033[0m\n' "$*"; }
ok()   { printf '  \033[32mok\033[0m    %s\n' "$*"; }
skip() { printf '  \033[90mskip\033[0m  %s\n' "$*"; }
work() { printf '  \033[36m..\033[0m    %s\n' "$*"; }
bad()  { printf '  \033[31mmiss\033[0m  %s\n' "$*"; }

# Decide the on-disk directory for one manifest repo. Echoes the path on
# success. When BOTH a legacy flat checkout and the Tools/ one exist, that is
# not a legacy machine — it is a repo checked out twice and silently
# drifting, which is exactly how it happened once already (a fallback here
# used to prefer the flat path unconditionally, quietly). Refuse and report
# both paths instead of guessing.
resolve_repo_dir() {
  local role="$1" name="$2"
  if [ "$role" = product ] || [ "$name" = dotfiles ]; then
    echo "$WORKSPACE/$name"
    return 0
  fi
  local flat="$WORKSPACE/$name" tools="$WORKSPACE/Tools/$name"
  if [ -d "$flat/.git" ] && [ -d "$tools/.git" ]; then
    # stderr: callers capture stdout as the path, so a message there is swallowed.
    bad "$name exists at BOTH $flat and $tools — the convention wants $tools; retire the other one before this can proceed" >&2
    return 1
  fi
  if [ -d "$flat/.git" ]; then
    echo "$flat"
  else
    echo "$tools"
  fi
}

# Keep a floating major tag (`v1`) updatable. A release moves it, and fetch
# refuses to move an existing tag ("would clobber existing tag", exit 1) unless a
# refspec forces it. A glob, so a tag deleted upstream never fails the fetch.
track_floating_tags() {
  local dir="$1" spec='+refs/tags/v*:refs/tags/v*'
  [ -d "$dir/.git" ] || return 0
  git -C "$dir" config remote.origin.url >/dev/null || return 0
  git -C "$dir" for-each-ref --format='%(refname:strip=2)' refs/tags \
    | grep -E '^v[0-9]+$' >/dev/null || return 0
  git -C "$dir" config --get-all remote.origin.fetch | grep -xF -- "$spec" >/dev/null \
    || git -C "$dir" config --add remote.origin.fetch "$spec"
}

# Echo every checkout under the workspace root (and Tools/) that the manifest
# does not name. Linked worktrees (`.git` is a file) belong to a listed repo.
unlisted_repo_dirs() {
  local dir slug rest listed=' dotclaude '
  while IFS=$'\t' read -r slug rest; do
    case "${slug:-}" in ''|\#*) continue ;; esac
    listed+="${slug##*/} "
  done < "$MANIFEST"
  for dir in "$WORKSPACE"/* "$WORKSPACE"/Tools/*; do
    [ -d "$dir/.git" ] || continue
    case "$listed" in
      *" ${dir##*/} "*) : ;;
      *) echo "$dir" ;;
    esac
  done
}

# Test harness hook: source this file with DEVICE_SH_TEST_SOURCE=1 to get the
# functions above (ok/bad/resolve_repo_dir/…) without running the real
# toolchain install, repo clones or dependency setup below.
if [ "${DEVICE_SH_TEST_SOURCE:-0}" = 1 ]; then
  return 0 2>/dev/null || exit 0
fi

# --------------------------------------------------------------------------
# 1. Toolchain
# --------------------------------------------------------------------------
say "Toolchain"

for cmd in git curl jq; do
  if command -v "$cmd" >/dev/null 2>&1; then
    ok "$cmd"
  else
    bad "$cmd — install it: sudo apt install $cmd"
    MISSING+=("$cmd (sudo apt install $cmd)")
  fi
done

# nvm + node live in the user's home, so they install without sudo.
export NVM_DIR="${NVM_DIR:-$HOME/.nvm}"
if [ ! -s "$NVM_DIR/nvm.sh" ]; then
  work "installing nvm"
  # PROFILE=/dev/null: the installer otherwise appends an eager `. nvm.sh` to
  # ~/.bashrc, and shell/node.sh already loads nvm.
  curl -fsSL https://raw.githubusercontent.com/nvm-sh/nvm/v0.41.0/install.sh | PROFILE=/dev/null bash >/dev/null 2>&1 \
    && ok "nvm installed" || bad "nvm install failed — see https://github.com/nvm-sh/nvm"
fi
# shellcheck disable=SC1091
[ -s "$NVM_DIR/nvm.sh" ] && . "$NVM_DIR/nvm.sh"

if command -v node >/dev/null 2>&1 && [ "$(node -v | cut -c2- | cut -d. -f1)" = "$NODE_MAJOR" ]; then
  ok "node $(node -v)"
elif command -v nvm >/dev/null 2>&1; then
  work "installing node $NODE_MAJOR"
  nvm install "$NODE_MAJOR" >/dev/null 2>&1 && nvm alias default "$NODE_MAJOR" >/dev/null 2>&1 \
    && ok "node $(node -v)" || bad "node $NODE_MAJOR install failed"
else
  bad "node $NODE_MAJOR — nvm unavailable"
  MISSING+=("node $NODE_MAJOR")
fi

# Put npm's global bin on PATH for the rest of this script.
#
# Without it, `npm i -g <tool>` below "succeeds" and the tool is still not
# invocable, so a verification like `pnpm -v` fails while the install's exit code
# says everything is fine. That is how this script reported `ok pnpm` with an empty
# version. `shell/node.sh` does the same thing for interactive shells; this script
# cannot rely on that having been sourced yet.
if command -v npm >/dev/null 2>&1; then
  _npm_bin="$(npm prefix -g 2>/dev/null)/bin"
  case ":$PATH:" in
    *":$_npm_bin:"*) : ;;
    *) [ -d "$_npm_bin" ] && PATH="$_npm_bin:$PATH" && export PATH ;;
  esac
  unset _npm_bin
fi

# npm is pinned: an npm-11 lockfile passes CI and is then rejected by the deploy.
if command -v npm >/dev/null 2>&1; then
  if [ "$(npm -v)" = "$NPM_VERSION" ]; then
    ok "npm $NPM_VERSION"
  else
    work "pinning npm to $NPM_VERSION (was $(npm -v))"
    npm i -g "npm@$NPM_VERSION" >/dev/null 2>&1 && ok "npm $(npm -v)" \
      || NOTES+=("npm is $(npm -v), not the pinned $NPM_VERSION — lockfiles may be rejected on deploy")
  fi
fi

# Only bother if the manifest actually has a pnpm consumer — installing a package
# manager nothing uses is dead weight, and this fleet has flipped between npm and
# pnpm before, so check the data instead of hardcoding a repo name here.
if grep -qP '^[^#\t]+\t[^\t]+\tpnpm\t' "$MANIFEST" 2>/dev/null; then
  # corepack is not present on every machine — WSL images built from nodesource
  # omit it — so `npm i -g` is the fallback that actually works rather than the
  # tidier one.
  if command -v pnpm >/dev/null 2>&1; then
    ok "pnpm $(pnpm -v)"
  elif command -v corepack >/dev/null 2>&1 && corepack enable pnpm >/dev/null 2>&1; then
    ok "pnpm enabled via corepack"
  elif command -v npm >/dev/null 2>&1; then
    work "installing pnpm"
    # Verify by invoking it, not by trusting the installer's exit code — the two
    # disagree whenever the global bin is not on PATH.
    if npm i -g pnpm >/dev/null 2>&1 && hash -r 2>/dev/null; command -v pnpm >/dev/null 2>&1; then
      ok "pnpm $(pnpm -v)"
    else
      bad "pnpm installed but not on PATH — open a new shell, or check \`npm prefix -g\`/bin"
      MISSING+=("pnpm on PATH (installed to $(npm prefix -g 2>/dev/null)/bin)")
    fi
  else
    bad "pnpm — needed by a repo in the manifest"
    MISSING+=("pnpm (npm i -g pnpm)")
  fi
else
  skip "pnpm (no manifest consumer)"
fi

if command -v gh >/dev/null 2>&1; then
  ok "gh $(gh --version | head -1 | awk '{print $3}')"
  if gh auth status >/dev/null 2>&1; then
    ok "gh authenticated"
  else
    bad "gh not authenticated"
    MISSING+=("gh auth login  — or set GH_TOKEN (see integrations.md)")
  fi
else
  bad "gh — install: https://cli.github.com"
  MISSING+=("gh (https://cli.github.com)")
fi

# --------------------------------------------------------------------------
# 2. Shell + git config
# --------------------------------------------------------------------------
say "Shell and git config"
if [ -x "$HERE/../install.sh" ]; then
  bash "$HERE/../install.sh" 2>&1 | sed 's/^/  /'
else
  bad "dotfiles install.sh not found at $HERE/../install.sh"
fi

# --------------------------------------------------------------------------
# 3. Agent config — delegate to dotclaude, never reimplement its linking
# --------------------------------------------------------------------------
say "Agent config (dotclaude)"
if [ -d "$HOME/dotclaude/.git" ]; then
  ok "dotclaude present"
else
  work "cloning dotclaude"
  git clone -q "git@github.com:$DOTCLAUDE_SLUG.git" "$HOME/dotclaude" \
    && ok "cloned" || bad "clone failed — check SSH access to $DOTCLAUDE_SLUG"
fi
if [ -f "$HOME/dotclaude/bootstrap.sh" ]; then
  bash "$HOME/dotclaude/bootstrap.sh" 2>&1 | tail -20 | sed 's/^/  /'
else
  skip "dotclaude/bootstrap.sh not found"
fi

# --------------------------------------------------------------------------
# 4. The repo fleet
# --------------------------------------------------------------------------
say "Repos"
mkdir -p "$WORKSPACE"

if [ ! -f "$MANIFEST" ]; then
  bad "manifest missing: $MANIFEST"
  exit 1
fi

# Before any fetch, in every checkout of a fleet repo, including a duplicate one.
while IFS=$'\t' read -r slug role pm boot; do
  case "${slug:-}" in ''|\#*) continue ;; esac
  name="${slug##*/}"
  [ -n "$ONLY" ] && [ "$ONLY" != "$name" ] && [ "$ONLY" != "$slug" ] && continue
  track_floating_tags "$WORKSPACE/$name"
  track_floating_tags "$WORKSPACE/Tools/$name"
done < "$MANIFEST"

# Warm every existing checkout's remote refs in parallel before anything walks
# the fleet one repo at a time. Fetch only updates remote-tracking refs, so it is
# safe under any checkout state; the repo sweep's own fetches then find nothing
# left to transfer and the serial pass is local-only.
prefetch_fleet() {
  local slug role pm boot name dir
  while IFS=$'\t' read -r slug role pm boot; do
    case "${slug:-}" in ''|\#*) continue ;; esac
    name="${slug##*/}"
    [ -n "$ONLY" ] && [ "$ONLY" != "$name" ] && [ "$ONLY" != "$slug" ] && continue
    [ "$role" = retired ] && continue
    [ "$role" = archive ] && [ "$INCLUDE_ARCHIVES" -eq 0 ] && continue
    dir="$(resolve_repo_dir "$role" "$name" 2>/dev/null)" || continue
    [ -d "$dir/.git" ] && printf '%s\0' "$dir"
  done < "$MANIFEST" \
    | xargs -0 -r -n1 -P 8 sh -c 'git -C "$1" fetch -q --prune origin >/dev/null 2>&1 || true' _
}
prefetch_fleet

# Field-split on tabs; skip comments and blanks.
while IFS=$'\t' read -r slug role pm boot; do
  case "${slug:-}" in ''|\#*) continue ;; esac
  # The manifest carries owner/repo because not every repo is under one org.
  # The local directory is named after the repo alone.
  name="${slug##*/}"
  [ -n "$ONLY" ] && [ "$ONLY" != "$name" ] && [ "$ONLY" != "$slug" ] && continue
  [ "$role" = retired ] && continue
  [ "$role" = archive ] && [ "$INCLUDE_ARCHIVES" -eq 0 ] && { skip "$name (archive)"; continue; }

  # `product` repos are the daily-work fleet and stay flat at the workspace root;
  # `infra`/`archive` repos group under `Tools/` so the root isn't cluttered with
  # repos nobody opens day to day. dotfiles is the one `infra` exception: this
  # script only runs from an already-cloned dotfiles checkout, so it has to stay
  # flat at $WORKSPACE/dotfiles — same reasoning as dotclaude staying outside the
  # manifest entirely, and it's where "Setup on a new machine" tells you to clone
  # it. An `infra` repo already checked out flat otherwise (a machine bootstrapped
  # before this split existed) is left there rather than re-cloned into Tools/ —
  # that would silently fork the checkout in two places, which is exactly the
  # duplication this distinction exists to avoid.
  dir="$(resolve_repo_dir "$role" "$name")" || continue

  cloned=0
  if [ -d "$dir/.git" ]; then
    ok "$name present"
  else
    mkdir -p "$(dirname "$dir")"
    work "cloning $slug"
    git clone -q "git@github.com:$slug.git" "$dir" \
      && { ok "$name cloned"; cloned=1; track_floating_tags "$dir"; } || { bad "$slug clone failed"; continue; }
  fi

  # Put a FRESHLY CLONED checkout on its default branch. An existing one is
  # left exactly as it is: bringing it current is the repo sweep's job, below,
  # and it has the failure handling this loop never had — it will not switch a
  # branch out from under a feature, pull under active worktrees whose
  # node_modules resolve upward, or reduce a diverged history to one note.
  if [ "$cloned" = 1 ]; then
    def=$(git -C "$dir" symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null | sed 's|^origin/||')
    if [ -n "$def" ]; then
      git -C "$dir" switch -q "$def" 2>/dev/null || git -C "$dir" switch -qc "$def" "origin/$def" 2>/dev/null
    fi
  fi

  [ "$DO_INSTALL" -eq 0 ] && continue
  [ "$pm" = none ] && continue

  # A stamp of everything the install and bootstrap command depend on. When it
  # matches, node_modules is already what `npm ci` would produce, so re-running
  # is pure wall-clock. Lockfile + node major + prisma schema + the bootstrap
  # command itself; any one changing invalidates it.
  lock="$dir/package-lock.json"; [ "$pm" = pnpm ] && lock="$dir/pnpm-lock.yaml"
  stamp="$dir/node_modules/.device-stamp"
  # Every *.prisma the repo tracks, not one hardcoded path — schemas live in
  # different places per repo, and the bootstrap command regenerates from them.
  want="$( { cat "$lock" 2>/dev/null; git -C "$dir" ls-files -z '*.prisma' 2>/dev/null | xargs -0 -r -I{} cat "$dir/{}"; } | cksum)|node$NODE_MAJOR|$boot"
  if [ -f "$lock" ] && [ -f "$stamp" ] && [ "$(cat "$stamp")" = "$want" ]; then
    ok "$name: dependencies current"
    continue
  fi

  # `npm ci` deletes node_modules first. Sibling worktrees resolve it upward from
  # here, so with any linked worktree live that would pull the floor out from
  # under them — the same refusal the repo sweep makes for a pull.
  if [ "$(git -C "$dir" worktree list --porcelain 2>/dev/null | grep -c '^worktree ')" -gt 1 ]; then
    skip "$name: linked worktrees active — install left alone"
    NOTES+=("$name: install skipped, linked worktrees depend on its node_modules; run it when they are gone")
    continue
  fi

  work "$name: installing ($pm)"
  # The shared @gmi/* packages live on GitHub Packages, which requires auth even
  # for a package this org owns — a bare `npm ci` 401s. Every consumer's own
  # CLAUDE.md already documents `NODE_AUTH_TOKEN=$GITHUB_TOKEN npm ci` as the
  # manual workaround; this is that same substitution, made automatic. A no-op
  # for pnpm repos and for anyone who already exports NODE_AUTH_TOKEN.
  # --prefer-offline serves tarballs from the shared npm cache instead of
  # revalidating each one against the registry.
  case "$pm" in
    npm)  ( cd "$dir" && NODE_AUTH_TOKEN="${NODE_AUTH_TOKEN:-$GH_TOKEN}" npm ci --prefer-offline --no-audit --no-fund >/dev/null 2>&1 ) ;;
    pnpm) ( cd "$dir" && pnpm install --frozen-lockfile --prefer-offline >/dev/null 2>&1 ) ;;
  esac
  # shellcheck disable=SC2181
  if [ $? -eq 0 ]; then
    ok "$name: dependencies installed"
    booted=1
    if [ "$boot" != "-" ] && [ -n "$boot" ]; then
      ( cd "$dir" && eval "$boot" >/dev/null 2>&1 ) \
        && ok "$name: $boot" \
        || { booted=0; NOTES+=("$name: '$boot' failed — usually needs env vars, see its CLAUDE.md"); }
    fi
    [ "$booted" = 1 ] && printf '%s' "$want" > "$stamp"
  else
    NOTES+=("$name: dependency install failed — run it by hand to see why")
  fi
done < "$MANIFEST"

# --------------------------------------------------------------------------
# 5. Bring existing checkouts current — delegated to dotclaude's
#    bin/repo-sweep.sh, never a second copy of the logic. It reads each repo's
#    default branch from its own remote, fast-forwards only, and skips with one
#    clear line per reason (dirty, diverged, mid-feature, detached, active
#    worktrees, unreachable remote) instead of aborting the run. The
#    skipped-with-reason rows are the point: they are what says a machine has
#    drifted, and why.
# --------------------------------------------------------------------------
say "Repo sweep"

SWEEP="$HOME/dotclaude/bin/repo-sweep.sh"
if [ ! -x "$SWEEP" ]; then
  skip "dotclaude/bin/repo-sweep.sh not found — existing checkouts left as they are"
  NOTES+=("repo sweep skipped: $SWEEP absent (older dotclaude checkout?)")
else
  # No --deps: the manifest loop above already installs for every repo it
  # touched, on the bootstrap semantic (a fresh machine wants everything
  # installed, moved or not). Passing it here would install twice.
  sweep_args=()
  [ -n "$ONLY" ] && sweep_args+=(--only "${ONLY##*/}")
  [ "$INCLUDE_ARCHIVES" -eq 1 ] && sweep_args+=(--all)
  WORKSPACE="$WORKSPACE" bash "$SWEEP" "${sweep_args[@]+"${sweep_args[@]}"}" 2>&1 | sed 's/^/  /'
fi

# A checkout nobody listed is one no machine will ever clone or sweep on purpose.
if [ -z "$ONLY" ]; then
  while IFS= read -r dir; do
    [ -n "$dir" ] || continue
    bad "$dir is not in the manifest"
    MISSING+=("list $dir in $MANIFEST (role \`retired\` if it is no longer worked on), or remove it")
  done < <(unlisted_repo_dirs)
fi

# --------------------------------------------------------------------------
# 6. What still needs a human
# --------------------------------------------------------------------------
say "Summary"
printf '  done in %ss\n\n' "$((SECONDS - START_TS))"

if [ ${#NOTES[@]} -gt 0 ]; then
  echo "  Worth reading:"
  for n in "${NOTES[@]}"; do echo "    - $n"; done
  echo
fi

if [ ${#MISSING[@]} -gt 0 ]; then
  echo "  Blocking — resolve these, then re-run:"
  for m in "${MISSING[@]}"; do echo "    - $m"; done
  echo
fi

cat <<'HUMAN'
  These cannot be scripted — they are interactive or per-machine:

    1. Secrets. Populate ~/.config/secrets/*.env and any per-app env file
       (e.g. ~/.<app>/agent.env). See dotclaude/integrations.md.
    2. MCP connectors. OAuth ones (Notion, Google, Sentry) authenticate in a
       browser on first use — run `/mcp` in a Claude session.
    3. Deployment env vars. Pull per app rather than copying: `npx vercel env pull`
       for frontends, the Railway MCP for backends.

  Then open a new shell (or `. ~/.bashrc`) and check with:

    bash ~/dotclaude/bootstrap.sh --check
HUMAN

# Blocking gaps are a non-zero exit so a caller can branch on it.
[ ${#MISSING[@]} -gt 0 ] && exit 1
exit 0
