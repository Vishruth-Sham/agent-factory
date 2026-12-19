#!/bin/sh
# A fake agent-factory team in tmux, for testing the app's terminal, previews and pane discovery
# without Claude Code or Codex. Same layout as agentops/bin/agent: session `agents`, window 0
# `dashboard`, then one window per agent named after it, each pane tagged with @name/@ticket/@status,
# remain-on-exit on.
#
#   scripts/fake-team.sh [socket] [session]          create (default socket afcheck, session agents)
#   scripts/fake-team.sh [socket] [session] --kill   tear it down
#
# A separate socket keeps your real team untouched. The demo repo from make-fixtures.py --keep uses
# session agents-shop-web; run the app on it with AFAPP_TMUX_SOCKET=<socket> AFAPP_REPO=<repo>.
#
# Each agent pane echoes what it is sent, so a test can tell whether a keystroke reached it.
set -eu
SOCK="${1:-afcheck}"
S="${2:-agents}"
T="tmux -L $SOCK"
if [ "${3:-}" = "--kill" ] || [ "${2:-}" = "--kill" ]; then $T kill-server 2>/dev/null || true; exit 0; fi
$T kill-server 2>/dev/null || true

agent_cmd() { # name ticket
  printf '%s' "printf '\\033[1m%s\\033[0m · %s · fake agent\\n' '$1' '$2'; printf 'Press keys; I echo them.\\n> '; exec cat -u"
}

$T new-session -d -s $S -n dashboard -x 240 -y 60 "printf 'dashboard\\n'; exec sleep 100000"
$T set -w -t "$S:dashboard" remain-on-exit on
$T set -t $S mouse on
$T set -p -t $S:dashboard @name dashboard

add() { # name ticket status [command]
  cmd="${4:-$(agent_cmd "$1" "$2")}"
  pane=$($T new-window -d -t $S -n "$1" -P -F '#{pane_id}' "$cmd")
  $T set -p -t "$pane" @name "$1"
  $T set -p -t "$pane" @ticket "$2"
  $T set -p -t "$pane" @status "$3"
  $T set -w -t "$pane" automatic-rename off
  $T set -w -t "$pane" remain-on-exit on
}
add lead-web WEB-002 "waiting for you" "printf 'lead-web · reviewing WEB-002\\n\\nBash(agentops/bin/land WEB-002)\\n\\nDo you want to proceed?\\n  1. Yes\\n  2. No, and tell Claude what to do differently\\n> '; exec cat -u"
add eng-cart WEB-002 working
add eng-search WEB-003 idle
for extra in ${FAKE_EXTRA:-}; do add "$extra" "" idle; done
add qa "" working "printf 'qa: running suite\\n'; sleep 2; exit 3"
echo "fake team on tmux socket '$SOCK': $($T list-windows -t $S -F '#{window_name}' | tr '\n' ' ')"
