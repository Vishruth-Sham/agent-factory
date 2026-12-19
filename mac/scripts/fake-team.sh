#!/bin/sh
# A fake agent-factory team in tmux, for testing the app's terminal, previews and pane discovery
# without Claude Code or Codex. Same layout as agentops/bin/agent: session `agents`, window 0
# `dashboard`, then one window per agent named after it, each pane tagged with @name/@ticket/@status,
# remain-on-exit on.
#
#   scripts/fake-team.sh [socket]        create (default socket: afcheck, so your real team is untouched)
#   scripts/fake-team.sh [socket] --kill tear it down
#
# Each agent pane echoes what it is sent, so a test can tell whether a keystroke reached it.
set -eu
SOCK="${1:-afcheck}"
T="tmux -L $SOCK"
if [ "${2:-}" = "--kill" ]; then $T kill-server 2>/dev/null || true; exit 0; fi
$T kill-server 2>/dev/null || true

agent_cmd() { # name ticket
  printf '%s' "printf '\\033[1m%s\\033[0m · %s · fake agent\\n' '$1' '$2'; printf 'Press keys; I echo them.\\n> '; exec cat -u"
}

$T new-session -d -s agents -n dashboard -x 240 -y 60 "printf 'dashboard\\n'; exec sleep 100000"
$T set -t agents remain-on-exit on
$T set -t agents mouse on
$T set -p -t agents:dashboard @name dashboard

add() { # name ticket status [command]
  cmd="${4:-$(agent_cmd "$1" "$2")}"
  pane=$($T new-window -d -t agents -n "$1" -P -F '#{pane_id}' "$cmd")
  $T set -p -t "$pane" @name "$1"
  $T set -p -t "$pane" @ticket "$2"
  $T set -p -t "$pane" @status "$3"
  $T set -w -t "$pane" automatic-rename off
}
add lead-web WEB-012 "waiting for you"
add eng-cart WEB-012 working
add eng-search WEB-015 idle
add qa "" working "printf 'qa: running suite\\n'; sleep 1; exit 3"
echo "fake team on tmux socket '$SOCK': $($T list-windows -t agents -F '#{window_name}' | tr '\n' ' ')"
