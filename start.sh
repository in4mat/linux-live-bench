#!/usr/bin/env bash
# linux-live-bench — Terminal launcher
# Author / Concept / Design / Testing: in4mat
# Launches linux-live-bench.sh inside a real terminal emulator window.
# Works via double-click, Alt+F2 launcher, or directly from a shell.

set -u

D=$(cd "$(dirname "$(readlink -f "$0")")" && pwd)
SELF=$(readlink -f "$0")

if [ ! -t 1 ]; then
  if command -v konsole >/dev/null 2>&1; then
    exec konsole --separate --workdir "$D" -e bash "$SELF" "$@"
  fi
  if command -v mate-terminal >/dev/null 2>&1; then
    exec mate-terminal --working-directory="$D" -x bash "$SELF" "$@"
  fi
  if command -v qterminal >/dev/null 2>&1; then
    exec qterminal -w "$D" -e bash "$SELF" "$@"
  fi
  if command -v xfce4-terminal >/dev/null 2>&1; then
    exec xfce4-terminal --working-directory="$D" --command "bash '$SELF'"
  fi
  if command -v gnome-terminal >/dev/null 2>&1; then
    exec gnome-terminal --working-directory="$D" -- bash "$SELF" "$@"
  fi
  if command -v kitty >/dev/null 2>&1; then
    exec kitty --working-directory "$D" bash "$SELF" "$@"
  fi
  if command -v alacritty >/dev/null 2>&1; then
    exec alacritty --working-directory "$D" -e bash "$SELF" "$@"
  fi
  if command -v foot >/dev/null 2>&1; then
    exec foot --working-directory "$D" bash "$SELF" "$@"
  fi
  if command -v x-terminal-emulator >/dev/null 2>&1; then
    exec x-terminal-emulator -e bash "$SELF" "$@"
  fi
  if command -v xterm >/dev/null 2>&1; then
    exec xterm -e bash "$SELF" "$@"
  fi
  printf 'ERROR: No supported terminal emulator found.\n' >&2
  exit 1
fi

status=0
if [ -f "$D/linux-live-bench.sh" ]; then
  bash "$D/linux-live-bench.sh" "$@" || status=$?
elif [ -f "$D/bench/linux-live-bench.sh" ]; then
  bash "$D/bench/linux-live-bench.sh" "$@" || status=$?
else
  printf 'STOP: linux-live-bench.sh not found next to %s\n' "$D"
  status=1
fi

if [ "$status" != 0 ]; then
  echo
  echo "Benchmark exited with code ${status}. Press Enter to close this window."
  read -r _
fi
exit "$status"
