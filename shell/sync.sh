# shellcheck shell=bash
# Keeps dotclaude, dotfiles, the repo fleet and the Obsidian vault current
# without anyone remembering to. The work is dotclaude's bin/dot-sync-auto.sh;
# this file only decides WHEN it runs. Sourced by shell/index.sh.
#
#   interactive shell open  ->  `dot-sync-auto.sh background` (detached, throttled
#                               to once per 6h, never blocks the prompt)
#   `claude` launch         ->  `dot-sync-auto.sh pre-claude` first (foreground,
#                               hourly, seconds), so the session starts on current
#                               settings, hooks and skills — no restart afterward
#
# Neither runs inside a Claude Code process (CLAUDECODE), where every Bash tool
# call initializes a shell. Disable with DOT_SYNC_AUTO_OFF=1.

_DOT_SYNC_AUTO="$HOME/.claude/bin/dot-sync-auto.sh"

# claude — sync first, clear the scrollback, then run the real binary. A function
# replaces the old `clear && claude` alias so the sync can run in between.
claude() {
  [ -x "$_DOT_SYNC_AUTO" ] && "$_DOT_SYNC_AUTO" pre-claude
  clear
  command claude "$@"
}

# One notice at shell open when the last background run needs a human, then the
# run for this shell. Interactive, non-Claude shells only.
case $- in
  *i*)
    if [ -z "${CLAUDECODE:-}" ] && [ -x "$_DOT_SYNC_AUTO" ]; then
      "$_DOT_SYNC_AUTO" status | grep -F "needs a human" || true
      "$_DOT_SYNC_AUTO" background
    fi
    ;;
esac
