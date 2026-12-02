#!/usr/bin/env bash
# ==============================================================================
# linux-live-bench.sh — Non-destructive 10-stage Linux Live USB benchmark suite
# Version : 1.1.0
# Author  : in4mat (Concept, Design, UX, Hardware Testing)
# License : MIT (see LICENSE)
# Repo    : https://github.com/in4mat/linux-live-bench
# ==============================================================================
# Safety guarantee:
#   - Never mounts, partitions, formats, or writes to internal laptop drives.
#   - Internal SSDs are benchmarked strictly read-only (dd iflag=direct -> /dev/null).
#   - Live terminal gets dark theme (OSC 11/10) and in-place widgets (/dev/tty).
#   - Saved result files go into results/<hardware-slug>/ as clean plain ASCII.
#
# Helper modes:
#   --help | --version | --preview | --demo | --demo-audio | --selftest
#   --allow-local | --no-poweroff | [profile-name]
# ==============================================================================

export PATH="$PATH:/usr/sbin:/sbin"
shopt -s extglob

VERSION="1.1.0"
AUTHOR="in4mat"

# ─── Parse CLI flags before systemd-inhibit ───
MODE="run"
ALLOW_LOCAL=0
NO_POWEROFF=0
PROFILE_ARG=""
ORIG_ARGS=("$@")

while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help)        MODE="help"; shift ;;
    -V|--version)     MODE="version"; shift ;;
    --preview)        MODE="preview"; shift ;;
    --demo)           MODE="demo"; shift ;;
    --demo-audio)     MODE="demo-audio"; shift ;;
    --selftest)       MODE="selftest"; shift ;;
    --allow-local)    ALLOW_LOCAL=1; shift ;;
    --no-poweroff)    NO_POWEROFF=1; shift ;;
    --)               shift; [ $# -gt 0 ] && PROFILE_ARG="$1"; break ;;
    -*)
      printf 'ERROR: Unknown option: %s (try --help)\n' "$1" >&2
      exit 2
      ;;
    *)
      if [ -z "$PROFILE_ARG" ]; then
        PROFILE_ARG="$1"
      else
        printf 'ERROR: Unexpected argument: %s (try --help)\n' "$1" >&2
        exit 2
      fi
      shift
      ;;
  esac
done

if [ "$MODE" = "version" ]; then
  printf 'linux-live-bench %s (by %s)\n' "$VERSION" "$AUTHOR"
  exit 0
fi

if [ "$MODE" = "help" ]; then
  cat << EOF
linux-live-bench v${VERSION} — Non-destructive Linux Live USB benchmark suite
Created, designed & hardware-tested by ${AUTHOR}

Usage:
  bash linux-live-bench.sh [options] [profile-name]

Options:
  --preview       Print static 70-column TUI frames and exit
  --demo          Run an 8-second live in-place widget animation preview
  --demo-audio    Same as --demo, plus test the generated audio chimes
  --selftest      Run built-in unit tests (layout, UTF-8, audio, sensors)
  --allow-local   Allow running on a non-USB filesystem (e.g. installed OS)
  --no-poweroff   Skip automatic system poweroff after the final prompt
  -V, --version   Show version and author
  -h, --help      Show this help message

Environment overrides:
  BENCH_VAAPI_DRIVER   Force VA-API driver (e.g. i965, iHD, radeonsi)
  BENCH_URL_1          Primary 100 MB test URL (default: OVH Europe)
  BENCH_URL_2          Secondary 200 MB test URL (default: Arch geo-mirror)
  BENCH_USB_MATCH      Extended regex to highlight a specific USB dongle
EOF
  exit 0
fi

# Prevent sleep/screen blanking during real benchmark runs
if [ "$MODE" = "run" ] && [ -z "${LLB_INHIBIT:-}" ] && command -v systemd-inhibit >/dev/null 2>&1; then
  export LLB_INHIBIT=1
  exec systemd-inhibit --what=idle:sleep:handle-lid-switch --who=linux-live-bench \
    --why="linux-live-bench active run, preventing display sleep" --mode=block bash "$0" "${ORIG_ARGS[@]}"
fi

# Ensure UTF-8 character width and dot decimal separator (awk/curl/upower)
if locale -a 2>/dev/null | grep -qiE '^C\.(utf8|utf-8)$'; then export LC_ALL=C.UTF-8
elif locale -a 2>/dev/null | grep -qiE '^en_US\.(utf8|utf-8)$'; then export LC_ALL=en_US.UTF-8
fi

# ─── Palette & geometry (total width = 70 columns, fits 80x24 terminals) ───
BOX_W=66
W_OUTER=$((BOX_W - 2))    # 64 visible chars between "║ " and " ║"
W_LINE=$((BOX_W - 6))     # 60 dashes inside inner box "┌───┐"
W_INNER=$((BOX_W - 8))    # 58 visible chars between "│ " and " │"

# WHITE and MUTED use terminal default foreground (bold/normal), so text is
# never invisible white-on-white even on terminals ignoring OSC 11.
R=$'\e[0m'
BOLD=$'\e[1m'
DIM=$'\e[2m'
CYN=$'\e[1;36m'
BLU=$'\e[1;34m'
GRN=$'\e[1;32m'
YLW=$'\e[1;33m'
RED=$'\e[1;31m'
WHT=$'\e[1m'
GRY=$'\e[0m'

EQ=$(printf '═%.0s' $(seq 1 "$BOX_W"))
LN=$(printf '─%.0s' $(seq 1 "$W_LINE"))
LIVE_LN=$(printf '─%.0s' $(seq 1 64))
SPINNER_FRAMES=('▀' '▐' '▄' '▌')

# Interactive /dev/tty detection for zero-scroll in-place widgets
TTY_LIVE=0
if [ -t 1 ] && [ -w /dev/tty ]; then
  TTY_LIVE=1
fi
CURSOR_HIDDEN=0
THEME_ACTIVE=0
KEEPALIVE_PID=""
ACTIVE_PID=""

# Enforce Obsidian dark terminal palette (#0b0f17 / #e2e8f0) via OSC 11/10.
# Written strictly to /dev/tty — never enters the log file.
dark_theme_on() {
  if [ "$TTY_LIVE" = 1 ] && [ "$THEME_ACTIVE" = 0 ]; then
    printf '\e]11;#0b0f17\a\e]10;#e2e8f0\a\e[2J\e[H' > /dev/tty 2>/dev/null || true
    THEME_ACTIVE=1
  fi
}

dark_theme_restore() {
  if [ "$THEME_ACTIVE" = 1 ]; then
    printf '\e]111\a\e]110\a' > /dev/tty 2>/dev/null || true
    THEME_ACTIVE=0
  fi
}

cursor_hide() {
  if [ "$TTY_LIVE" = 1 ] && [ "$CURSOR_HIDDEN" = 0 ]; then
    printf '\e[?25l' > /dev/tty 2>/dev/null || true
    CURSOR_HIDDEN=1
  fi
}

cursor_show() {
  if [ "$CURSOR_HIDDEN" = 1 ]; then
    printf '\e[?25h' > /dev/tty 2>/dev/null || true
    CURSOR_HIDDEN=0
  fi
}

cleanup() {
  cursor_show
  dark_theme_restore
  [ -n "${ACTIVE_PID:-}" ] && kill "$ACTIVE_PID" 2>/dev/null || true
  [ -n "${KEEPALIVE_PID:-}" ] && kill "$KEEPALIVE_PID" 2>/dev/null || true
}
trap cleanup EXIT INT TERM

# ─── ANSI- & UTF-8-aware ASCII frame engine (zero forks) ───
vis_len() {
  local clean=${1//$'\e'\[*([0-9;?])[a-zA-Z]/}
  REPLY=${#clean}
}

fit() {
  local want=$1 text=$2 clean n
  clean=${text//$'\e'\[*([0-9;?])[a-zA-Z]/}
  n=${#clean}
  if [ "$n" -gt "$want" ]; then
    if [ "$want" -gt 1 ]; then
      printf '%s…' "${clean:0:$((want - 1))}"
    else
      printf '%s' "${clean:0:$want}"
    fi
    return 0
  fi
  printf '%s' "$text"
  [ "$want" -gt "$n" ] && printf '%*s' $((want - n)) ''
}

box_top() { local c=$1; printf '%s\n' "  ${c}╔${EQ}╗${R}"; }
box_mid() { local c=$1; printf '%s\n' "  ${c}╠${EQ}╣${R}"; }
box_bot() { local c=$1; printf '%s\n' "  ${c}╚${EQ}╝${R}"; }
box_row() {
  local c=$1 text=$2
  printf '  %s║%s ' "$c" "$R"
  fit "$W_OUTER" "$text"
  printf ' %s║%s\n' "$c" "$R"
}

inner_top() {
  local c=$1 title=$2 core pad_len
  core="─ ${title} "
  pad_len=$((W_LINE - ${#core}))
  [ "$pad_len" -lt 0 ] && pad_len=0
  if [ "$pad_len" -gt 0 ]; then
    core="${core}$(printf '─%.0s' $(seq 1 "$pad_len"))"
  fi
  box_row "$c" " ${c}┌${core}┐${R} "
}
inner_sep() { local c=$1; box_row "$c" " ${c}├${LN}┤${R} "; }
inner_bot() { local c=$1; box_row "$c" " ${c}└${LN}┘${R} "; }
inner_row() {
  local c=$1 text=$2 s
  s=$(fit "$W_INNER" "$text")
  box_row "$c" " ${c}│${R} ${s} ${c}│${R} "
}
inner_kv() {
  local c=$1 key=$2 val=$3 kpad
  kpad=$(fit 17 "$key")
  inner_row "$c" "${GRY}${kpad}${R} ${DIM}:${R} ${val}"
}

stage_bar() {
  local idx=$1 total=${2:-10} i s=""
  for ((i = 1; i <= total; i++)); do
    if [ "$i" -lt "$idx" ]; then s+="${GRN}█${R}"
    elif [ "$i" -eq "$idx" ]; then s+="${YLW}▓${R}"
    else s+="${DIM}░${R}"
    fi
  done
  printf '%s' "${GRY}[${R}${s}${GRY}]${R}"
}

with_timeout() {
  local sec=$1
  shift
  if command -v timeout >/dev/null 2>&1; then
    timeout "$sec" "$@"
  else
    "$@"
  fi
}

stage_header() {
  local num=$1 title=$2 now
  now=$(date +%H:%M:%S)
  echo
  if [[ "$num" =~ ^[0-9]+$ ]] && [ "$num" -ge 1 ] && [ "$num" -le 10 ]; then
    local num_pad title_pad
    num_pad=$(printf '%2d/10' "$num")
    title_pad=$(fit 34 "$title")
    box_top "$BLU"
    box_row "$BLU" "$(stage_bar "$num" 10) ${CYN}${num_pad}${R} ${DIM}│${R} ${WHT}${title_pad}${R} ${DIM}${now}${R}"
    box_bot "$BLU"
  else
    local head_pad
    head_pad=$(fit 54 "  ${num}  ${title}")
    box_top "$CYN"
    box_row "$CYN" "${WHT}${head_pad}${R}  ${DIM}${now}${R}"
    box_bot "$CYN"
  fi
  echo
}

log_info() { printf '  %s\n' "$*"; }
log_ok()   { printf '  %s[OK]%s  %s\n' "$GRN" "$R" "$*"; }
log_warn() { printf '  %s[!!]%s  %s\n' "$YLW" "$R" "$*"; }
log_err()  { printf '  %s[XX]%s  %s\n' "$RED" "$R" "$*"; }

# ─── Hardware model auto-detection from DMI ───
detect_hardware_model() {
  local pv="" pn="" ven="" out=""
  [ -r /sys/class/dmi/id/product_version ] && pv=$(tr -s ' ' < /sys/class/dmi/id/product_version 2>/dev/null | sed 's/^ //; s/ $//')
  [ -r /sys/class/dmi/id/product_name ]    && pn=$(tr -s ' ' < /sys/class/dmi/id/product_name 2>/dev/null | sed 's/^ //; s/ $//')
  [ -r /sys/class/dmi/id/sys_vendor ]      && ven=$(tr -s ' ' < /sys/class/dmi/id/sys_vendor 2>/dev/null | sed 's/^ //; s/ $//')

  # ThinkPads put the human name (e.g. "ThinkPad W540") in product_version
  case "$pv" in
    ""|"None"|"none"|"Not Specified"|"System Version"|"To be filled by O.E.M."|"1.0"|"0.1"|"Default string") pv="" ;;
  esac
  case "$pn" in
    ""|"None"|"none"|"Not Specified"|"System Product Name"|"To be filled by O.E.M."|"Default string") pn="" ;;
  esac

  if [ -n "$pv" ] && printf '%s' "$pv" | grep -qiE 'thinkpad|ideapad|yoga|thinkbook|legion'; then
    out="$pv"
  elif [ -n "$pn" ]; then
    out="$pn"
  elif [ -n "$pv" ]; then
    out="$pv"
  elif [ -n "$ven" ]; then
    out="$ven"
  else
    out="Linux $(uname -m)"
  fi
  printf '%s' "$out"
}

# Convert hardware model string into a safe directory slug (e.g. "ThinkPad W540" -> "thinkpad-w540")
hardware_slug() {
  local raw=${1:-linux}
  local s
  s=$(printf '%s' "$raw" | tr '[:upper:]' '[:lower:]' | sed 's/[^a-z0-9._-]/-/g; s/--*/-/g; s/^-//; s/-$//')
  printf '%s' "${s:-unknown-host}"
}

# ─── Opening demoscene ASCII banner (256-color gradient, exact 70 cols) ───
banner_start() {
  local profile=$1 date_s=$2 kernel=$3 session=$4 media=$5 out_file=$6 hw_model=$7 anim=${8:-0}
  local short_file=${out_file##*/}
  local hw_short
  hw_short=$(fit 20 "$hw_model")
  local g1=$'\e[1;38;5;51m'
  local g2=$'\e[1;38;5;45m'
  local g3=$'\e[1;38;5;39m'
  local g4=$'\e[1;38;5;33m'
  local g5=$'\e[1;38;5;69m'
  local g6=$'\e[1;38;5;99m'
  local pause=0
  [ "$anim" = 1 ] && [ "$TTY_LIVE" = 1 ] && pause=1

  echo
  box_top "$CYN"
  box_row "$CYN" "${g1}  ██╗     ██╗███╗   ██╗██╗   ██╗██╗  ██╗${R}  ${WHT}LIVE BENCH v${VERSION}${R}"
  [ "$pause" = 1 ] && sleep 0.05
  box_row "$CYN" "${g2}  ██║     ██║████╗  ██║██║   ██║╚██╗██╔╝${R}  ${DIM}────────────────────${R}"
  [ "$pause" = 1 ] && sleep 0.05
  box_row "$CYN" "${g3}  ██║     ██║██╔██╗ ██║██║   ██║ ╚███╔╝ ${R}  ${YLW}by ${AUTHOR}${R}"
  [ "$pause" = 1 ] && sleep 0.05
  box_row "$CYN" "${g4}  ██║     ██║██║╚██╗██║██║   ██║ ██╔██╗ ${R}  ${GRY}10-Stage Live USB${R}"
  [ "$pause" = 1 ] && sleep 0.05
  box_row "$CYN" "${g5}  ███████╗██║██║ ╚████║╚██████╔╝██╔╝ ██╗${R}  ${GRY}Hardware Suite${R}"
  [ "$pause" = 1 ] && sleep 0.05
  box_row "$CYN" "${g6}  ╚══════╝╚═╝╚═╝  ╚═══╝ ╚═════╝ ╚═╝  ╚═╝${R}  ${CYN}${hw_short}${R}"
  [ "$pause" = 1 ] && sleep 0.05
  box_mid "$CYN"
  inner_top "$BLU" "SYSTEM & RUN METADATA"
  inner_kv "$BLU" "Profile"   "${WHT}${profile}${R}"
  inner_kv "$BLU" "Hardware"  "${hw_model}"
  inner_kv "$BLU" "Date"      "${date_s}"
  inner_kv "$BLU" "Kernel"    "${kernel}"
  inner_kv "$BLU" "Session"   "${session}"
  inner_kv "$BLU" "Media"     "${media}"
  inner_kv "$BLU" "Log file"  "${GRN}${short_file}${R}"
  inner_bot "$BLU"
  box_bot "$CYN"
  echo
}

# ─── Progress bar, comet scanner & sparkline ───
progress_bar() {
  local pct=$1 width=${2:-24} i fill s=""
  [ "$pct" -lt 0 ] && pct=0
  [ "$pct" -gt 100 ] && pct=100
  fill=$((pct * width / 100))
  for ((i = 0; i < fill; i++)); do s+="█"; done
  if [ "$fill" -lt "$width" ] && [ "$pct" -gt 0 ]; then
    s+="▓"
    fill=$((fill + 1))
  fi
  for ((i = fill; i < width; i++)); do s+="░"; done
  printf '%s' "$s"
}

scanner() {
  local tick=$1 width=${2:-20} span pos i dist s=""
  span=$((width - 1))
  [ "$span" -lt 1 ] && span=1
  pos=$((tick % (span * 2)))
  [ "$pos" -gt "$span" ] && pos=$((span * 2 - pos))
  for ((i = 0; i < width; i++)); do
    dist=$((i - pos))
    [ "$dist" -lt 0 ] && dist=$((-dist))
    if [ "$dist" -eq 0 ]; then s+="${CYN}█${R}"
    elif [ "$dist" -eq 1 ]; then s+="${BLU}▓${R}"
    elif [ "$dist" -eq 2 ]; then s+="${BLU}▒${R}"
    else s+="${DIM}░${R}"
    fi
  done
  printf '%s' "$s"
}

format_mb() {
  local b=${1:-0}
  [ "$b" -lt 0 ] && b=0
  local whole=$((b / 1000000))
  local dec=$(((b % 1000000) / 100000))
  printf '%d.%d MB' "$whole" "$dec"
}

sparkline() {
  local limit=$1
  shift
  local vals=("$@")
  local n=${#vals[@]}
  local out=""
  if [ "$n" -gt 0 ]; then
    out=$(printf '%s\n' "${vals[@]}" | awk '
      {
        v[NR] = $1 + 0
        if (NR == 1 || v[NR] < mn) mn = v[NR]
        if (NR == 1 || v[NR] > mx) mx = v[NR]
      }
      END {
        split("▁ ▂ ▃ ▄ ▅ ▆ ▇ █", b, " ")
        span = mx - mn
        for (i = 1; i <= NR; i++) {
          if (span < 0.05) idx = 4
          else {
            idx = int(((v[i] - mn) / span) * 7 + 0.5) + 1
            if (idx < 1) idx = 1
            if (idx > 8) idx = 8
          }
          printf "%s", b[idx]
        }
      }')
  fi
  local rem=$((limit - n)) i
  for ((i = 0; i < rem; i++)); do out+="·"; done
  printf '%s' "$out"
}

tty_clear_lines() {
  local n=$1 i
  [ "$TTY_LIVE" = 1 ] || return 0
  for ((i = 0; i < n; i++)); do
    printf '\e[1A\r\e[2K' > /dev/tty 2>/dev/null || true
  done
}

tty_sync() {
  [ "$TTY_LIVE" = 1 ] && sleep 0.05
}

# Live widget border (exact 68 columns, zero seq forks per frame)
live_top() {
  local c=$1 title=$2 pad
  pad=$((61 - ${#title}))
  [ "$pad" -lt 1 ] && pad=1
  printf '  %s┌─ %s %s┐%s\n' "$c" "$title" "${LIVE_LN:0:$pad}" "$R"
}
live_row() {
  local c=$1 text=$2
  printf '  %s│%s ' "$c" "$R"
  fit 62 "$text"
  printf ' %s│%s\n' "$c" "$R"
}
live_bot() {
  local c=$1
  printf '  %s└%s┘%s\n' "$c" "$LIVE_LN" "$R"
}

# ─── Audio cues (clean 392–880 Hz laptop-safe chimes, 50% volume, single mixer) ───
# IMPORTANT: Only invoke ONE active mixer (wpctl OR pactl OR ALSA Master).
# Chaining amixer after PipeWire multiplies attenuations in series (0.5^3 = 12%).
set_audio_volume() {
  if command -v wpctl >/dev/null 2>&1 && wpctl get-volume @DEFAULT_AUDIO_SINK@ >/dev/null 2>&1; then
    wpctl set-mute @DEFAULT_AUDIO_SINK@ 0 >/dev/null 2>&1 || true
    wpctl set-volume @DEFAULT_AUDIO_SINK@ 0.50 >/dev/null 2>&1 || true
    return 0
  fi
  if command -v pactl >/dev/null 2>&1 && pactl info >/dev/null 2>&1; then
    pactl list short sinks 2>/dev/null | awk '{print $1}' | while read -r id; do
      [ -n "$id" ] || continue
      pactl set-sink-mute "$id" 0 >/dev/null 2>&1 || true
      pactl set-sink-volume "$id" 50% >/dev/null 2>&1 || true
    done
    return 0
  fi
  if command -v amixer >/dev/null 2>&1; then
    local card ctl
    for card in /proc/asound/card[0-9]*; do
      [ -e "$card" ] || continue
      card=${card##*card}
      amixer -c "$card" scontrols 2>/dev/null | sed -n "s/^Simple mixer control '\\([^']*\\)'.*/\\1/p" | while read -r ctl; do
        case $ctl in
          Master)
            amixer -c "$card" -q sset "$ctl" 50% unmute >/dev/null 2>&1 || true
            ;;
          Speaker|PCM|Headphone|Headphones|"Bass Speaker"|Front|Surround|Playback)
            amixer -c "$card" -q sset "$ctl" 100% unmute >/dev/null 2>&1 || true
            ;;
        esac
      done
    done
  fi
}

generate_chimes() {
  if [ -f /tmp/llb-start.wav ] && [ -f /tmp/llb-ready.wav ] && \
     [ -f /tmp/llb-alert.wav ] && [ -f /tmp/llb-unplug.wav ] && \
     [ -f /tmp/llb-plug.wav ]; then
    return 0
  fi
  command -v python3 >/dev/null 2>&1 || return 0
  python3 - << 'PY'
import math, struct, wave

SR = 22050

def write_wav(path, notes):
    """notes: list of tuples (freq_hz, dur_s, gap_s, vol)."""
    with wave.open(path, "w") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(SR)
        frames = bytearray()
        for freq, dur, gap, vol in notes:
            n = int(SR * dur)
            attack = max(1, int(SR * 0.008))
            release = max(1, int(SR * 0.025))
            for i in range(n):
                t = i / SR
                env = min(1.0, i / attack, (n - i) / release)
                decay = 0.72 + 0.28 * math.exp(-4.5 * t)
                s = (0.90 * math.sin(2 * math.pi * freq * t)
                     + 0.10 * math.sin(4 * math.pi * freq * t))
                sample = max(-1.0, min(1.0, vol * env * decay * s))
                frames += struct.pack("<h", int(sample * 32767))
            if gap > 0:
                frames += b"\x00\x00" * int(SR * gap)
        w.writeframes(frames)

# Clean laptop speaker band (392-880 Hz), zero low-frequency buzz:
write_wav("/tmp/llb-start.wav",  [(523, 0.10, 0.04, 0.90), (784, 0.15, 0.0, 0.90)])
write_wav("/tmp/llb-ready.wav",  [(659, 0.09, 0.04, 0.90), (880, 0.14, 0.0, 0.90)])
write_wav("/tmp/llb-alert.wav",  [(659, 0.11, 0.07, 0.90), (659, 0.11, 0.0, 0.90)])
write_wav("/tmp/llb-unplug.wav", [(587, 0.19, 0.05, 0.95), (494, 0.19, 0.05, 0.95), (392, 0.24, 0.0, 0.95)])
write_wav("/tmp/llb-plug.wav",   [(392, 0.15, 0.04, 0.95), (494, 0.15, 0.04, 0.95), (587, 0.15, 0.04, 0.95), (784, 0.28, 0.0, 0.95)])
PY
}

play_chime() {
  local file=$1
  generate_chimes
  if [ -f "$file" ]; then
    command -v paplay >/dev/null 2>&1 && with_timeout 5 paplay --volume=65536 "$file" >/dev/null 2>&1 && return 0
    command -v pw-play >/dev/null 2>&1 && with_timeout 5 pw-play "$file" >/dev/null 2>&1 && return 0
    command -v aplay >/dev/null 2>&1 && with_timeout 5 aplay -q "$file" >/dev/null 2>&1 && return 0
    command -v mpv >/dev/null 2>&1 && with_timeout 5 mpv --no-video --volume=100 --really-quiet "$file" >/dev/null 2>&1 && return 0
  fi
  printf '\a\a' > /dev/tty 2>/dev/null || printf '\a\a'
}

# ─── AC adapter state detection (online / offline / unknown) ───
ac_state() {
  local ps typ on
  for ps in /sys/class/power_supply/*; do
    [ -r "$ps/type" ] || continue
    read -r typ < "$ps/type" 2>/dev/null || continue
    if [ "$typ" = "Mains" ] && [ -r "$ps/online" ]; then
      read -r on < "$ps/online" 2>/dev/null || continue
      if [ "$on" = "1" ]; then printf 'online'; return 0; fi
      if [ "$on" = "0" ]; then printf 'offline'; return 0; fi
    fi
  done
  for ps in /sys/class/power_supply/BAT*; do
    [ -r "$ps/status" ] || continue
    read -r typ < "$ps/status" 2>/dev/null || continue
    case "$typ" in
      Discharging) printf 'offline'; return 0 ;;
      Charging|Full) printf 'online'; return 0 ;;
    esac
  done
  printf 'unknown'
}

# ─── Flashing AC beacon (in-place, live AC guard, stale Enter buffer drain) ───
BEACON_H=12
beacon_draw() {
  local phase=$1 mode=$2 warn_msg=${3:-} ac col headline sub bar enter_col ac_line
  ac=$(ac_state)
  if [ "$mode" = "UNPLUG" ]; then
    col=$YLW
    headline="UNPLUG AC POWER ADAPTER"
    sub="Keep unplugged through both idle and video battery tests!"
    if [ "$ac" = "offline" ]; then
      ac_line="${GRN}AC Power: UNPLUGGED [OK] — press ENTER to continue${R}"
    elif [ "$ac" = "online" ]; then
      ac_line="${RED}AC Power: STILL PLUGGED IN — remove the power cord!${R}"
    else
      ac_line="${GRY}AC Power: confirm power cord is removed, then ENTER${R}"
    fi
  else
    col=$GRN
    headline="RECONNECT AC POWER ADAPTER"
    sub="Benchmark complete and saved. Safe to plug power back in."
    if [ "$ac" = "online" ]; then
      ac_line="${GRN}AC Power: CONNECTED [OK] — press ENTER to finish${R}"
    elif [ "$ac" = "offline" ]; then
      ac_line="${YLW}AC Power: UNPLUGGED — reconnect charger now${R}"
    else
      ac_line="${GRY}AC Power: reconnect charger, then press ENTER${R}"
    fi
  fi

  if [ "$phase" = 0 ]; then
    bar="${col}▓▓▓▓░░░░▓▓▓▓░░░░▓▓▓▓░░░░▓▓▓▓░░░░▓▓▓▓░░░░▓▓▓▓░░░░▓▓▓▓░░░░▓▓▓▓░░░░${R}"
    enter_col=$'\e[1;31;40m'
  else
    bar="${col}░░░░▓▓▓▓░░░░▓▓▓▓░░░░▓▓▓▓░░░░▓▓▓▓░░░░▓▓▓▓░░░░▓▓▓▓░░░░▓▓▓▓░░░░▓▓▓▓${R}"
    enter_col=$'\e[1;30;41m'
  fi

  box_top "$col"
  box_row "$col" "$bar"
  box_row "$col" ""
  box_row "$col" "  ${col}>>>  ${WHT}${headline}${col}  <<<${R}"
  box_row "$col" "  ${GRY}${sub}${R}"
  box_row "$col" ""
  box_row "$col" "  ${ac_line}"
  if [ -n "$warn_msg" ]; then
    box_row "$col" "  ${RED}${warn_msg}${R}"
  else
    box_row "$col" ""
  fi
  box_row "$col" "  ${enter_col}   >>>    PRESS ENTER    <<<   ${R}"
  box_row "$col" ""
  box_row "$col" "$bar"
  box_bot "$col"
}

prompt_ac_action() {
  local mode=$1
  local phase=0 first=1 warn_msg="" forced=0 ac flushed=0 t0=$SECONDS waited_s=0
  local wav=/tmp/llb-unplug.wav
  [ "$mode" = "RECONNECT" ] && wav=/tmp/llb-plug.wav

  log_warn "[$(date +%H:%M:%S)] PROMPT: ${mode} AC adapter. Waiting for Enter."
  set_audio_volume
  tty_sync
  # Drain any accidental buffered keystrokes/Enters so the prompt never auto-skips
  if [ -r /dev/tty ]; then
    while read -r -t 0.05 -n 1000 _ < /dev/tty 2>/dev/null; do
      flushed=$((flushed + 1))
    done
  fi
  if [ "$flushed" -gt 0 ]; then
    log_info "Flushed ${flushed} stale keyboard input(s) from /dev/tty buffer."
    tty_sync
  fi
  cursor_hide

  while true; do
    if [ "$TTY_LIVE" = 1 ]; then
      if [ "$first" = 0 ]; then
        printf '\e[%dA' "$BEACON_H" > /dev/tty 2>/dev/null || true
      fi
      beacon_draw "$phase" "$mode" "$warn_msg" > /dev/tty 2>/dev/null || true
      first=0
    fi

    ac=$(ac_state)
    if { [ "$mode" = "UNPLUG" ] && [ "$ac" = "offline" ]; } || \
       { [ "$mode" = "RECONNECT" ] && [ "$ac" = "online" ]; }; then
      [ "$phase" = 0 ] && play_chime /tmp/llb-ready.wav
    else
      play_chime "$wav"
    fi

    phase=$((1 - phase))
    if read -r -t 1 _ < /dev/tty; then
      ac=$(ac_state)
      if [ "$mode" = "UNPLUG" ] && [ "$ac" = "online" ] && [ "$forced" = 0 ]; then
        forced=1
        warn_msg="STOP! AC still connected! Unplug (or press Enter again)."
        play_chime /tmp/llb-alert.wav
        continue
      fi
      if [ "$mode" = "RECONNECT" ] && [ "$ac" = "offline" ] && [ "$forced" = 0 ]; then
        forced=1
        warn_msg="NOTE: AC still unplugged! Plug in (or press Enter again)."
        play_chime /tmp/llb-alert.wav
        continue
      fi
      if [ -r /dev/tty ]; then
        while read -r -t 0.05 -n 1000 _ < /dev/tty 2>/dev/null; do :; done
      fi
      waited_s=$((SECONDS - t0))
      tty_clear_lines "$BEACON_H"
      cursor_show
      log_ok "[$(date +%H:%M:%S)] Confirmed (${mode}, waited ${waited_s} s, AC: ${ac})."
      echo
      break
    fi
  done
}

# ─── Widget 1: In-place countdown (zero scroll, zero log noise) ───
countdown() {
  local total=$1 msg=$2 step=${3:-1}
  local elapsed=0 tick=0 m s tm ts pct sp drawn=0
  tm=$((total / 60)); ts=$((total % 60))

  tty_sync
  cursor_hide

  while [ "$elapsed" -lt "$total" ]; do
    local s_step=$step
    [ $((total - elapsed)) -lt "$s_step" ] && s_step=$((total - elapsed))

    if [ "$TTY_LIVE" = 1 ]; then
      m=$((elapsed / 60)); s=$((elapsed % 60))
      pct=$((elapsed * 100 / total))
      sp=${SPINNER_FRAMES[$((tick % 4))]}
      [ "$drawn" = 1 ] && printf '\e[4A' > /dev/tty 2>/dev/null || true
      {
        live_top "$BLU" "COUNTDOWN"
        live_row "$BLU" "${CYN}[${sp}]${R}  ${WHT}$(printf '%02d:%02d' "$m" "$s")${R} ${DIM}/${R} $(printf '%02d:%02d' "$tm" "$ts")  ${DIM}│${R}  ${BLU}$(progress_bar "$pct" 26)${R} ${WHT}$(printf '%3d%%' "$pct")${R}"
        live_row "$BLU" "     ${GRY}${msg}${R}"
        live_bot "$BLU"
      } > /dev/tty 2>/dev/null || true
      drawn=1
    fi

    sleep "$s_step"
    elapsed=$((elapsed + s_step))
    tick=$((tick + 1))

    if [ $((elapsed % 30)) -lt "$s_step" ]; then
      xset s reset >/dev/null 2>&1 || true
      xset -dpms >/dev/null 2>&1 || true
    fi
  done

  [ "$drawn" = 1 ] && tty_clear_lines 4
  cursor_show
  printf '  %s[OK]%s  %02d:%02d / %02d:%02d  │  %s%s%s 100%%  │  %s\n\n' \
    "$GRN" "$R" "$tm" "$ts" "$tm" "$ts" "$GRN" "$(progress_bar 100 22)" "$R" "$msg"
}

# ─── Widget 2: Comet scanner for indeterminate commands (pkg mgr / ping / bench) ───
run_with_scanner() {
  local title=$1 desc=$2 out_file=$3
  shift 3
  local start sec m s tick=0 drawn=0 sp rc=0
  start=$SECONDS

  tty_sync
  cursor_hide

  "$@" > "$out_file" 2>&1 &
  ACTIVE_PID=$!

  while kill -0 "$ACTIVE_PID" 2>/dev/null; do
    if [ "$TTY_LIVE" = 1 ]; then
      sec=$((SECONDS - start))
      m=$((sec / 60)); s=$((sec % 60))
      sp=${SPINNER_FRAMES[$((tick % 4))]}
      [ "$drawn" = 1 ] && printf '\e[4A' > /dev/tty 2>/dev/null || true
      {
        live_top "$CYN" "$title"
        live_row "$CYN" "${CYN}[${sp}]${R}  ${WHT}$(printf '%02d:%02d' "$m" "$s")${R}  ${DIM}│${R}  [$(scanner "$tick" 22)]  ${DIM}│${R}  ${YLW}running...${R}"
        live_row "$CYN" "     ${GRY}${desc}${R}"
        live_bot "$CYN"
      } > /dev/tty 2>/dev/null || true
      drawn=1
    fi
    sleep 0.25
    tick=$((tick + 1))
  done

  wait "$ACTIVE_PID" || rc=$?
  ACTIVE_PID=""
  [ "$drawn" = 1 ] && tty_clear_lines 4
  cursor_show
  LAST_CMD_SECS=$((SECONDS - start))
  return "$rc"
}

# ─── Networking helpers (gateway, DNS, sysfs RX counters, Wi-Fi telemetry) ───
default_gateway() {
  ip route show default 2>/dev/null | awk '/default/{print $3; exit}'
}

dns_alive() {
  with_timeout 5 getent hosts proof.ovh.net >/dev/null 2>&1
}

wait_for_network() {
  local max=${1:-180} start=$SECONDS elapsed=0 gw="" tick=0 drawn=0 sp status_txt
  gw=$(default_gateway)
  if [ -n "$gw" ] && dns_alive; then
    log_ok "Network ready immediately. Gateway: ${WHT}${gw}${R}."
    echo
    return 0
  fi

  log_warn "Waiting for network (max ${max} s). Connect your Wi-Fi (5 GHz preferred) or Ethernet."
  play_chime /tmp/llb-alert.wav
  tty_sync
  cursor_hide

  while true; do
    elapsed=$((SECONDS - start))
    if [ $((tick % 3)) -eq 0 ]; then
      gw=$(default_gateway)
      if [ -n "$gw" ] && dns_alive; then
        [ "$drawn" = 1 ] && tty_clear_lines 4
        cursor_show
        log_ok "Network online after ${elapsed} s. Gateway: ${WHT}${gw}${R}."
        echo
        return 0
      fi
    fi

    if [ "$elapsed" -ge "$max" ]; then
      [ "$drawn" = 1 ] && tty_clear_lines 4
      cursor_show
      log_err "NETWORK TIMED OUT after ${max} s. Skipping ping and download tests."
      echo
      return 1
    fi

    if [ "$TTY_LIVE" = 1 ]; then
      sp=${SPINNER_FRAMES[$((tick % 4))]}
      if [ -n "$gw" ]; then
        status_txt="${YLW}gateway ${gw} up, waiting for DNS resolution...${R}"
      else
        status_txt="${YLW}no default route — connect Wi-Fi or Ethernet now${R}"
      fi
      [ "$drawn" = 1 ] && printf '\e[4A' > /dev/tty 2>/dev/null || true
      {
        live_top "$YLW" "WAITING FOR NETWORK"
        live_row "$YLW" "${YLW}[${sp}]${R}  ${WHT}$(printf '%02d:%02d' $((elapsed / 60)) $((elapsed % 60)))${R} ${DIM}/${R} $(printf '%02d:%02d' $((max / 60)) $((max % 60)))  ${DIM}│${R}  [$(scanner "$tick" 22)]"
        live_row "$YLW" "     ${status_txt}"
        live_bot "$YLW"
      } > /dev/tty 2>/dev/null || true
      drawn=1
    fi

    sleep 1
    tick=$((tick + 1))
  done
}

active_net_iface() {
  local d=""
  d=$(ip route show default 2>/dev/null | awk '/default/{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}')
  if [ -z "$d" ] && command -v iw >/dev/null 2>&1; then
    d=$(iw dev 2>/dev/null | awk '/Interface/{print $2; exit}')
  fi
  if [ -z "$d" ]; then
    d=$(awk -F'[: ]+' 'NR>2 && $2 ~ /^(wl|wlp|en|eth)/ {print $2; exit}' /proc/net/dev)
  fi
  printf '%s' "$d"
}

wifi_iface() {
  local d=""
  if command -v iw >/dev/null 2>&1; then
    d=$(iw dev 2>/dev/null | awk '/Interface/{print $2; exit}')
  fi
  if [ -z "$d" ]; then
    d=$(awk -F'[: ]+' 'NR>2 && $2 ~ /^(wl|wlp)/ {print $2; exit}' /proc/net/dev)
  fi
  printf '%s' "$d"
}

detect_wifi_chip() {
  local w=""
  if command -v lspci >/dev/null 2>&1; then
    w=$(lspci 2>/dev/null | grep -iE 'network controller|wireless' | head -1 | sed 's/^[^ ]* [^:]*: //; s/Corporation //; s/\[.*\]//g' | tr -s ' ' | sed 's/^ //; s/ $//' || true)
  fi
  [ "${#w}" -gt 28 ] && w="${w:0:28}"
  printf '%s' "${w:-Built-in Network}"
}

rx_bytes_dev() {
  local dev=$1 val=""
  if [ -n "$dev" ] && [ -r "/sys/class/net/${dev}/statistics/rx_bytes" ]; then
    read -r val < "/sys/class/net/${dev}/statistics/rx_bytes" 2>/dev/null || val=""
  elif [ -n "$dev" ]; then
    val=$(awk -F'[: ]+' -v d="$dev" 'NR>2 && $2==d {print $3; exit}' /proc/net/dev)
  fi
  printf '%s' "${val:-0}"
}

wifi_telemetry_card() {
  local dev="" drv="" fw="" ssid="" chan="" sig="" rxbit="" txbit="" ps_iw="" ps_mod="" ps_mvm="" uapsd="" btcoex="" daemons="" nm_ps="" r4="" r6="" ip_br=""
  dev=$(wifi_iface)
  if [ -n "$dev" ] && [ -L "/sys/class/net/${dev}/device/driver" ]; then
    drv=$(basename "$(readlink -f "/sys/class/net/${dev}/device/driver")")
  fi
  if command -v iw >/dev/null 2>&1 && [ -n "$dev" ]; then
    ssid=$(iw dev "$dev" info 2>/dev/null | awk '/ssid/{$1=""; sub(/^ /,""); print; exit}')
    chan=$(iw dev "$dev" info 2>/dev/null | awk '/channel/{$1=""; sub(/^ /,""); print; exit}')
    ps_iw=$(iw dev "$dev" get power_save 2>/dev/null | awk '{print $NF; exit}')
    sig=$(iw dev "$dev" station dump 2>/dev/null | awk '/signal:/{$1=""; sub(/^[ \t]+/,""); print; exit}')
    rxbit=$(iw dev "$dev" station dump 2>/dev/null | awk '/rx bitrate:/{$1=$2=""; sub(/^[ \t]+/,""); print; exit}')
    txbit=$(iw dev "$dev" station dump 2>/dev/null | awk '/tx bitrate:/{$1=$2=""; sub(/^[ \t]+/,""); print; exit}')
  fi
  if [ -r /sys/module/iwlwifi/parameters/power_save ]; then
    ps_mod="$(cat /sys/module/iwlwifi/parameters/power_save) (N/0=off, Y/1=on)"
  else
    ps_mod="n/a"
  fi
  [ -r /sys/module/iwlmvm/parameters/power_scheme ] && ps_mvm=$(cat /sys/module/iwlmvm/parameters/power_scheme)
  [ -r /sys/module/iwlwifi/parameters/uapsd_disable ] && uapsd=$(cat /sys/module/iwlwifi/parameters/uapsd_disable)
  [ -r /sys/module/iwlwifi/parameters/bt_coex_active ] && btcoex=$(cat /sys/module/iwlwifi/parameters/bt_coex_active)
  for dmn in NetworkManager iwd wpa_supplicant; do
    pgrep -x "$dmn" >/dev/null 2>&1 && daemons="${daemons:+$daemons, }$dmn"
  done
  nm_ps=$(grep -rhi 'wifi\.powersave' /etc/NetworkManager/ /usr/lib/NetworkManager/ 2>/dev/null | head -2 | tr '\n' ' ' || true)

  fw=$( (sudo -n dmesg 2>/dev/null || dmesg 2>/dev/null) | grep -m1 -iE '(iwlwifi|ath[0-9]|rtw|mt79|brcm).*firmware' | sed 's/^\[[^]]*\] *//' || true )
  [ -z "$fw" ] && fw="dmesg unavailable"
  r4=$(ip -4 route show default 2>/dev/null | head -1)
  r6=$(ip -6 route show default 2>/dev/null | head -1)
  ip_br=$(ip -brief addr show 2>/dev/null | grep -E 'wlp|wlan|en|eth' | head -1)

  SUM_WIFI_SSID="${ssid:-wired/none}"
  local ch_num ch_w
  ch_num=$(printf '%s' "$chan" | awk '{print $1}')
  ch_w=$(printf '%s' "$chan" | sed -n 's/.*width: \([0-9]* MHz\).*/\1/p')
  if [ -n "$ch_num" ] && [ -n "$ch_w" ]; then
    SUM_WIFI_CHAN="ch.${ch_num} (${ch_w})"
  else
    SUM_WIFI_CHAN="${chan:-n/a}"
  fi

  box_top "$BLU"
  inner_top "$BLU" "WI-FI ADAPTER TELEMETRY (STOCK SETTINGS)"
  inner_kv "$BLU" "Interface / drv" "${WHT}${dev:-none}${R} (${drv:-?})"
  inner_kv "$BLU" "Network (SSID)"  "${WHT}${ssid:-n/a}${R}"
  inner_kv "$BLU" "Channel"         "${chan:-n/a}"
  inner_kv "$BLU" "Signal"          "${sig:-n/a}"
  inner_kv "$BLU" "RX bitrate"      "${rxbit:-n/a}"
  inner_kv "$BLU" "TX bitrate"      "${txbit:-n/a}"
  inner_kv "$BLU" "iw power_save"   "${ps_iw:-n/a}"
  inner_kv "$BLU" "iwlwifi ps"      "${ps_mod}"
  inner_kv "$BLU" "mvm/uapsd/bt"    "scheme=${ps_mvm:-?} uapsd_dis=${uapsd:-?} bt=${btcoex:-?}"
  inner_kv "$BLU" "Wi-Fi daemons"   "${daemons:-none}"
  inner_kv "$BLU" "IPv4 route"      "${r4:-none}"
  inner_kv "$BLU" "IPv6 route"      "${r6:-none}"
  inner_bot "$BLU"
  box_bot "$BLU"
  echo
  log_info "Firmware: ${fw}"
  [ -n "$nm_ps" ] && log_info "NM powersave config: ${nm_ps}"
  [ -n "$ip_br" ] && log_info "Interface addr: ${ip_br}"
  echo
}

# ─── Universal Linux distribution & desktop detection ───
detect_distro_slug() {
  local id="linux" pretty="" de="" desk="${XDG_CURRENT_DESKTOP:-} ${XDG_SESSION_DESKTOP:-} ${DESKTOP_SESSION:-}"
  if [ -r /etc/os-release ]; then
    id=$(. /etc/os-release && printf '%s' "${ID:-linux}")
    pretty=$(. /etc/os-release && printf '%s' "${PRETTY_NAME:-}")
  fi
  if printf '%s' "$pretty $desk $id" | grep -qi omarchy || [ -d /usr/share/omarchy ] || [ -f /etc/omarchy ]; then
    id="omarchy"
  fi

  if printf '%s' "$desk" | grep -qiE 'kde|plasma'; then de="kde"
  elif printf '%s' "$desk" | grep -qi 'gnome'; then de="gnome"
  elif printf '%s' "$desk" | grep -qi 'hyprland'; then de="hyprland"
  elif printf '%s' "$desk" | grep -qi 'xfce'; then de="xfce"
  elif printf '%s' "$desk" | grep -qi 'mate'; then de="mate"
  elif printf '%s' "$desk" | grep -qi 'lxqt'; then de="lxqt"
  elif printf '%s' "$desk" | grep -qi 'cinnamon'; then de="cinnamon"
  elif printf '%s' "$desk" | grep -qi 'sway'; then de="sway"
  elif printf '%s' "$desk" | grep -qi 'cosmic'; then de="cosmic"
  elif pgrep -x plasmashell >/dev/null 2>&1; then de="kde"
  elif pgrep -x gnome-shell >/dev/null 2>&1; then de="gnome"
  elif pgrep -x Hyprland >/dev/null 2>&1; then de="hyprland"
  elif pgrep -x xfce4-session >/dev/null 2>&1; then de="xfce"
  elif pgrep -x mate-session >/dev/null 2>&1; then de="mate"
  elif pgrep -x lxqt-session >/dev/null 2>&1; then de="lxqt"
  elif pgrep -x cinnamon >/dev/null 2>&1; then de="cinnamon"
  fi

  local slug="$id"
  [ -n "$de" ] && slug="${id}-${de}"
  printf '%s' "$slug" | tr '[:upper:]' '[:lower:]' | sed 's/[^a-z0-9._-]/-/g; s/--*/-/g; s/^-//; s/-$//'
}

# ─── Hardware & thermal telemetry (strictly read-only) ───
cpu_temp() {
  local hw lbl inp raw
  for hw in /sys/class/hwmon/hwmon*; do
    [ -r "$hw/name" ] || continue
    case "$(cat "$hw/name" 2>/dev/null)" in
      coretemp|k10temp|zenpower|thinkpad|dell_smm)
        for inp in "$hw"/temp*_input; do
          [ -r "$inp" ] || continue
          lbl="${inp%_input}_label"
          if [ -r "$lbl" ] && grep -qiE 'package|tctl|tdie|cpu' "$lbl" 2>/dev/null; then
            read -r raw < "$inp" 2>/dev/null || continue
            printf '%d°C' $((raw / 1000))
            return 0
          fi
        done
        ;;
    esac
  done
  for inp in /sys/class/thermal/thermal_zone*/temp; do
    [ -r "$inp" ] || continue
    read -r raw < "$inp" 2>/dev/null || continue
    if [ "${raw:-0}" -gt 10000 ]; then
      printf '%d°C' $((raw / 1000))
      return 0
    fi
  done
  printf 'n/a'
}

# Filter out bogus Embedded Controller readings (e.g. ThinkPad 0xFFFF = 65535 RPM glitch)
sanitize_fan_rpm() {
  local raw=${1:-}
  if [[ "$raw" =~ ^[0-9]+$ ]] && [ "$raw" -ge 0 ] && [ "$raw" -lt 20000 ]; then
    printf '%s RPM' "$raw"
  else
    printf 'n/a'
  fi
}

fan_rpm() {
  local rpm="" f
  if [ -r /proc/acpi/ibm/fan ]; then
    rpm=$(awk '/^speed:/{print $2; exit}' /proc/acpi/ibm/fan 2>/dev/null || true)
  fi
  if [ -z "$rpm" ] || ! [[ "$rpm" =~ ^[0-9]+$ ]] || [ "$rpm" -ge 20000 ]; then
    rpm=""
    for f in /sys/class/hwmon/hwmon*/fan1_input; do
      [ -r "$f" ] || continue
      read -r rpm < "$f" 2>/dev/null || true
      if [[ "$rpm" =~ ^[0-9]+$ ]] && [ "$rpm" -lt 20000 ]; then
        break
      fi
      rpm=""
    done
  fi
  sanitize_fan_rpm "$rpm"
}

cpu_profile() {
  local drv="?" gov="?" epp="" turbo="" n
  n=$(nproc 2>/dev/null || echo "?")
  [ -r /sys/devices/system/cpu/cpu0/cpufreq/scaling_driver ] && drv=$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_driver 2>/dev/null)
  [ -r /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor ] && gov=$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor 2>/dev/null)
  [ -r /sys/devices/system/cpu/cpu0/cpufreq/energy_performance_preference ] && epp=$(cat /sys/devices/system/cpu/cpu0/cpufreq/energy_performance_preference 2>/dev/null)
  if [ -r /sys/devices/system/cpu/intel_pstate/no_turbo ]; then
    if [ "$(cat /sys/devices/system/cpu/intel_pstate/no_turbo 2>/dev/null)" = "0" ]; then turbo="turbo"; else turbo="no-turbo"; fi
  fi
  printf '%s (%s, %sT%s%s)' "$gov" "$drv" "$n" "${turbo:+, $turbo}" "${epp:+, $epp}"
}

audio_stack() {
  if pgrep -x pipewire >/dev/null 2>&1; then printf 'PipeWire'
  elif pgrep -x pulseaudio >/dev/null 2>&1; then printf 'PulseAudio'
  else printf 'ALSA/other'
  fi
}

boot_time() {
  local b=""
  if command -v systemd-analyze >/dev/null 2>&1; then
    b=$(with_timeout 5 systemd-analyze 2>/dev/null | head -1 | sed 's/^Startup finished in //; s/ (firmware)//; s/ (loader)//; s/ (kernel)//; s/ (userspace)//' || true)
    if [ "${#b}" -gt 38 ] && [[ "$b" == *"="* ]]; then
      b="total ${b##*= }"
    fi
  fi
  printf '%s' "${b:-unavailable}"
}

# Read-only /sys/block & /sys/class/scsi_host inspection (never mounts internal drives)
storage_sysfs_card() {
  local dev rem mod sch rot trm alpm swp procs
  alpm=$(cat /sys/class/scsi_host/host*/link_power_management_policy 2>/dev/null | sort -u | tr '\n' ' ' | sed 's/ $//' || true)
  swp=$(swapon --show=NAME,TYPE,SIZE --noheadings 2>/dev/null | head -2 | tr '\n' '; ' | sed 's/; $//' || true)
  procs=$(ps -e --no-headers 2>/dev/null | wc -l | tr -d ' ')

  box_top "$BLU"
  inner_top "$BLU" "STORAGE SUBSYSTEM & KERNEL (SYSFS READ-ONLY)"
  for dev in /sys/block/sd* /sys/block/nvme*; do
    [ -d "$dev" ] || continue
    rem=$(cat "$dev/removable" 2>/dev/null || echo 1)
    [ "$rem" = "0" ] || continue
    local b=${dev##*/}
    mod=$(cat "$dev/device/model" 2>/dev/null | tr -s ' ' | sed 's/^ //; s/ $//' || echo "?")
    [ "${#mod}" -gt 13 ] && mod="${mod:0:13}"
    sch=$(sed -n 's/.*\[\([^]]*\)\].*/\1/p' "$dev/queue/scheduler" 2>/dev/null || echo "?")
    rot=$(cat "$dev/queue/rotational" 2>/dev/null || echo "?")
    trm=$(cat "$dev/queue/discard_max_bytes" 2>/dev/null || echo 0)
    local kind="SSD"; [ "$rot" = "1" ] && kind="HDD"
    local trim_s="no TRIM"; [ "${trm:-0}" -gt 0 ] && trim_s="TRIM"
    inner_kv "$BLU" "Disk ${b}" "${mod} (${kind}, ${sch}, ${trim_s})"
  done
  inner_kv "$BLU" "AHCI ALPM"      "${alpm:-n/a}"
  inner_kv "$BLU" "Swap / ZRAM"    "${swp:-none}"
  inner_kv "$BLU" "Processes"      "${procs} running"
  inner_kv "$BLU" "CPU profile"    "$(cpu_profile)"
  inner_bot "$BLU"
  box_bot "$BLU"
  echo
}

# Inspect all GPUs (iGPU + discrete GPU) and PCI runtime power state (suspended vs active)
gpu_status() {
  local pci_id line drv pwr desc short_desc gpu_cnt=0
  GPU_DGPU_STATE="iGPU only"
  GPU_REPORT=()
  if ! command -v lspci >/dev/null 2>&1; then
    GPU_REPORT+=("lspci: tool not installed")
    return 0
  fi
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    gpu_cnt=$((gpu_cnt + 1))
    pci_id=${line%% *}
    desc=${line#* }
    drv=""
    [ -L "/sys/bus/pci/devices/0000:${pci_id}/driver" ] && drv=$(basename "$(readlink -f "/sys/bus/pci/devices/0000:${pci_id}/driver")")
    pwr="?"
    [ -r "/sys/bus/pci/devices/0000:${pci_id}/power/runtime_status" ] && read -r pwr < "/sys/bus/pci/devices/0000:${pci_id}/power/runtime_status"
    short_desc=$(printf '%s' "$desc" | sed 's/VGA compatible controller: //; s/3D controller: //; s/Display controller: //; s/Corporation //; s/\[.*\]//g' | tr -s ' ' | sed 's/ $//')
    [ "${#short_desc}" -gt 24 ] && short_desc="${short_desc:0:24}"
    GPU_REPORT+=("${short_desc} (drv=${drv:-none}, pwr=${pwr})")
    if printf '%s' "$desc" | grep -qiE 'nvidia|quadro|geforce' || { [ "$gpu_cnt" -gt 1 ] && printf '%s' "$desc" | grep -qiE 'amd|radeon|ati'; }; then
      GPU_DGPU_STATE="dGPU: ${drv:-none} / ${pwr}"
    fi
  done < <(lspci -D 2>/dev/null | sed 's/^0000://' | grep -iE 'VGA compatible controller|3D controller|Display controller' || true)
}

# Voice-to-Text readiness check (AVX2/FMA SIMD, active mic source, text injection tools)
voice_readiness() {
  STT_AVX="none"
  if grep -qm1 ' avx2 ' /proc/cpuinfo 2>/dev/null; then
    if grep -qm1 ' fma ' /proc/cpuinfo 2>/dev/null; then STT_AVX="AVX2 + FMA (Whisper OK)"
    else STT_AVX="AVX2 (Whisper OK)"
    fi
  elif grep -qm1 ' avx ' /proc/cpuinfo 2>/dev/null; then
    STT_AVX="AVX only"
  fi

  STT_MIC="not detected"
  if command -v wpctl >/dev/null 2>&1 && wpctl get-volume @DEFAULT_AUDIO_SOURCE@ >/dev/null 2>&1; then
    local mv
    mv=$(wpctl get-volume @DEFAULT_AUDIO_SOURCE@ 2>/dev/null | tr '\n' ' ' | sed 's/ $//')
    STT_MIC="OK PipeWire (${mv})"
  elif command -v pactl >/dev/null 2>&1 && pactl info >/dev/null 2>&1; then
    local src
    src=$(pactl get-default-source 2>/dev/null || true)
    [ -n "$src" ] && STT_MIC="OK Pulse (${src:0:22})"
  elif command -v arecord >/dev/null 2>&1 && arecord -l 2>/dev/null | grep -q '^card '; then
    STT_MIC="OK ALSA ($(arecord -l 2>/dev/null | grep -c '^card ') dev)"
  fi

  local tools=""
  for t in wl-copy ydotool dotool wtype xdotool; do
    command -v "$t" >/dev/null 2>&1 && tools="${tools:+$tools, }$t"
  done
  STT_INJECT="${tools:-none (install post-setup)}"
}

# Auto-detect best working VA-API driver (respects BENCH_VAAPI_DRIVER override)
detect_vaapi_driver() {
  VA_DRIVER=""
  VA_OUT=""
  if ! command -v vainfo >/dev/null 2>&1; then
    return 1
  fi
  local candidates=()
  if [ -n "${BENCH_VAAPI_DRIVER:-}" ]; then
    candidates=("$BENCH_VAAPI_DRIVER")
  else
    candidates=("" "i965" "iHD" "radeonsi")
  fi
  local cand out
  for cand in "${candidates[@]}"; do
    if [ -n "$cand" ]; then
      out=$(LIBVA_DRIVER_NAME="$cand" with_timeout 10 vainfo 2>&1 | grep -i -E 'driver version|VAProfileH264|VAProfileHEVC|VAProfileVP9|error|fail' || true)
    else
      out=$(with_timeout 10 vainfo 2>&1 | grep -i -E 'driver version|VAProfileH264|VAProfileHEVC|VAProfileVP9|error|fail' || true)
    fi
    if printf '%s' "$out" | grep -qi 'VAProfileH264'; then
      VA_DRIVER="$cand"
      VA_OUT="$out"
      return 0
    fi
    if [ -z "$VA_OUT" ] && [ -n "$out" ]; then
      VA_DRIVER="$cand"
      VA_OUT="$out"
    fi
  done
  [ -n "$VA_OUT" ]
}

# Convert power draw (W) and battery capacity (Wh) into human-readable "~Xh YYmin"
watts_to_runtime() {
  local w=${1:-0} wh=${2:-0}
  awk -v w="$w" -v wh="$wh" 'BEGIN{
    if (w+0 <= 0.1 || wh+0 <= 1) { print ""; exit }
    mins = int((wh / w) * 60 + 0.5)
    h = int(mins / 60); m = mins % 60
    printf "~%dh %02dmin", h, m
  }'
}

# ─── Final ASCII Scorecard ───
summary_scorecard() {
  box_top "$GRN"
  inner_top "$GRN" "BENCHMARK SCORECARD — ${PROFILE}"
  inner_kv "$GRN" "Hardware"       "${HW_MODEL:-?}"
  inner_kv "$GRN" "Kernel / UI"    "${SUM_KERNEL:-?} (${SUM_SESSION:-?})"
  inner_kv "$GRN" "CPU / thermals" "${SUM_CPU:-n/a}"
  inner_kv "$GRN" "Jitter (p99)"   "${SUM_JITTER:-n/a}"
  inner_kv "$GRN" "SSD (read)"     "${SUM_SSD:-n/a}"
  inner_kv "$GRN" "GPU / dGPU"     "${SUM_GPU:-n/a}"
  inner_kv "$GRN" "Voice-to-Text"  "${SUM_STT:-n/a}"
  inner_kv "$GRN" "VA-API"         "${SUM_VAAPI:-n/a}"
  inner_kv "$GRN" "USB extras"     "${SUM_USB_EXT:-none}"
  inner_kv "$GRN" "Wi-Fi"          "${SUM_WIFI_SSID:-?} / ${SUM_WIFI_CHAN:-?}"
  inner_kv "$GRN" "Ping (100x)"    "${SUM_PING:-skipped}"
  inner_kv "$GRN" "Download"       "${SUM_CURL:-skipped}"
  inner_kv "$GRN" "RAM (5m idle)"  "${SUM_RAM:-n/a}"
  inner_kv "$GRN" "Video VAAPI"    "${SUM_VID_VAAPI:-n/a}"
  inner_kv "$GRN" "Video SW (no)"  "${SUM_VID_SW:-n/a}"
  inner_kv "$GRN" "Battery idle"   "${SUM_BAT_IDLE:-n/a}"
  inner_kv "$GRN" "Battery video"  "${SUM_BAT_VID:-n/a}"
  inner_bot "$GRN"
  box_bot "$GRN"
  echo
}

# ─── Mode: --preview (static 70-col frame check) ───
if [ "$MODE" = "preview" ]; then
  PROFILE="cachyos-kde"
  HW_MODEL="ThinkPad W540"
  banner_start "$PROFILE" "2026-12-01 04:32:00" "7.3.5-2-cachyos" "wayland / KDE" "USB: BENCH (/dev/sdc3)" "/media/BENCH/results-cachyos-kde.txt" "$HW_MODEL"
  stage_header 6 "Network & Wi-Fi Throughput"
  SUM_KERNEL="7.3.5-2-cachyos"
  SUM_SESSION="wayland / KDE"
  SUM_CPU="1T 346 / MT 1331 MB/s (54°C)"
  SUM_JITTER="med 0.05 ms, p99 1.02 ms"
  SUM_SSD="sda:48/sdb:22 MB/s"
  SUM_GPU="dGPU: nouveau / suspended"
  SUM_STT="AVX2+FMA, 4649.2 kops/s"
  SUM_VAAPI="i965 2.4.5 (H.264 OK)"
  SUM_USB_EXT="1 adapter detected"
  SUM_WIFI_SSID="Lab-5GHz"
  SUM_WIFI_CHAN="ch.36 (80 MHz)"
  SUM_PING="0% loss, avg 1.72 ms"
  SUM_CURL="M1 21.5 / M2 24.6 MB/s"
  SUM_RAM="4348 / 19885 MiB"
  SUM_VID_VAAPI="CPU 6.0%, drop: 0"
  SUM_VID_SW="CPU 24.0%, drop: 0"
  SUM_BAT_IDLE="~3h 26min (16.6 W, AC: off)"
  SUM_BAT_VID="~2h 56min (19.4 W, AC: off)"
  summary_scorecard
  beacon_draw 0 "UNPLUG" ""
  echo
  beacon_draw 1 "RECONNECT" ""
  exit 0
fi

# ─── Mode: --demo / --demo-audio (8-second live animation preview) ───
if [ "$MODE" = "demo" ] || [ "$MODE" = "demo-audio" ]; then
  DEMO_AUDIO=0
  [ "$MODE" = "demo-audio" ] && DEMO_AUDIO=1
  PROFILE=$(detect_distro_slug)
  HW_MODEL=$(detect_hardware_model)
  dark_theme_on
  banner_start "$PROFILE" "$(date '+%F %T')" "$(uname -r)" "demo / preview" "preview mode (no USB required)" "demo-preview.txt" "$HW_MODEL" 1
  [ "$DEMO_AUDIO" = 1 ] && play_chime /tmp/llb-start.wav

  stage_header 3 "Comet Scanner (Indeterminate Task)"
  run_with_scanner "RAM PACKAGES" "Simulating package installation into RAM (2 s)..." /tmp/llb-demo.log sleep 2
  log_ok "Packages installed (${LAST_CMD_SECS} s)."
  [ "$DEMO_AUDIO" = 1 ] && play_chime /tmp/llb-ready.wav

  stage_header 6 "Live Download Telemetry (Zero Scroll)"
  if [ "$TTY_LIVE" = 1 ]; then
    cursor_hide
    for t in 1 2 3 4 5 6; do
      [ "$t" -gt 1 ] && printf '\e[5A' > /dev/tty
      sp=${SPINNER_FRAMES[$((t % 4))]}
      mb=$((t * 32))
      {
        live_top "$CYN" "MIRROR 1: 100 MB (wlan0)"
        live_row "$CYN" "${CYN}[${sp}]${R}  Time: ${WHT}00:0${t}${R}   Recv: ${GRN}${mb}.4 MB${R}   Now: ${WHT}21.8 MB/s${R}"
        live_row "$CYN" "     Avg: ${CYN}20.4 MB/s${R}   Link: [$(scanner "$t" 22)]"
        live_row "$CYN" "     ${DIM}Official speed is recorded from curl upon completion.${R}"
        live_bot "$CYN"
      } > /dev/tty
      sleep 0.35
    done
    tty_clear_lines 5
    cursor_show
  fi
  log_ok "Mirror 1: 21.46 MB/s (IPv4, HTTP 200)"

  stage_header 7 "In-Place Countdown Widget"
  countdown 3 "simulating idle RAM settle window (3 s)" 1

  stage_header 10 "Live Battery Sparkline Widget"
  if [ "$TTY_LIVE" = 1 ]; then
    cursor_hide
    demo_vals=()
    for v in 16.8 16.5 16.7 16.3 16.6 16.4; do
      demo_vals+=("$v")
      n_v=${#demo_vals[@]}
      [ "$n_v" -gt 1 ] && printf '\e[5A' > /dev/tty
      prc=$((n_v * 100 / 6))
      {
        live_top "$BLU" "$(printf 'BATTERY: IDLE (%02d/06)' "$n_v")"
        live_row "$BLU" "Now: ${WHT}${v} W${R}   Median: ${CYN}16.5 W${R}   AC: ${GRN}UNPLUGGED${R}"
        live_row "$BLU" "Progress: ${BLU}$(progress_bar "$prc" 24)${R} ${WHT}$(printf '%3d%%' "$prc")${R}"
        live_row "$BLU" "Sparkline: ${GRN}$(sparkline 18 "${demo_vals[@]}")${R}   (demo 6/18)"
        live_bot "$BLU"
      } > /dev/tty
      sleep 0.35
    done
    tty_clear_lines 5
    cursor_show
  fi
  log_ok "Idle median: 16.5 W (~3h 28min on 57.1 Wh)  │  $(sparkline 6 16.8 16.5 16.7 16.3 16.6 16.4)"
  echo
  log_ok "Demo preview finished."
  exit 0
fi

# ─── Mode: --selftest (automated unit & layout verification) ───
if [ "$MODE" = "selftest" ]; then
  fail=0
  check() {
    local name=$1 ok=$2 detail=${3:-}
    if [ "$ok" = 1 ]; then
      printf '  %s[PASS]%s %s\n' "$GRN" "$R" "$name"
    else
      printf '  %s[FAIL]%s %s %s\n' "$RED" "$R" "$name" "$detail"
      fail=$((fail + 1))
    fi
  }

  # 1. vis_len with UTF-8 symbols & ANSI colors
  vis_len "${GRN}Bench${R} ${YLW}54°C${R}"
  check "vis_len UTF-8 + ANSI (expected 10)" "$([ "$REPLY" = 10 ] && echo 1 || echo 0)" "got=$REPLY"

  # 2. fit padding and safe truncation
  out=$(fit 10 "${GRN}Cachy${R}")
  vis_len "$out"
  check "fit padding with ANSI (expected 10)" "$([ "$REPLY" = 10 ] && echo 1 || echo 0)" "got=$REPLY"

  out=$(fit 6 "${GRN}ThinkPad W540${R}")
  vis_len "$out"
  check "fit safe truncation (expected 6)" "$([ "$REPLY" = 6 ] && echo 1 || echo 0)" "got=$REPLY"

  # 3. Every frame line in --preview has exactly 70 visible chars and zero CR
  bad_lines=0
  has_cr=0
  while IFS= read -r line; do
    [[ "$line" == *$'\r'* ]] && has_cr=1
    clean=${line//$'\e'\[*([0-9;?])[a-zA-Z]/}
    [ -z "$clean" ] && continue
    if [ "${#clean}" -ne 70 ]; then
      bad_lines=$((bad_lines + 1))
      printf '    bad width (%d != 70): %s\n' "${#clean}" "$clean"
    fi
  done < <(bash "$0" --preview)
  check "All --preview frame lines = exact 70 cols" "$([ "$bad_lines" = 0 ] && echo 1 || echo 0)" "bad=$bad_lines"
  check "Zero carriage returns (\\r) in output" "$([ "$has_cr" = 0 ] && echo 1 || echo 0)"

  # 4. format_mb and sparkline
  fm=$(format_mb 725106348)
  check "format_mb(725106348) = '725.1 MB'" "$([ "$fm" = "725.1 MB" ] && echo 1 || echo 0)" "got='$fm'"
  sp_out=$(sparkline 5 10.0 15.0 20.0)
  check "sparkline(5, 10, 15, 20) len = 5" "$([ "${#sp_out}" = 5 ] && echo 1 || echo 0)" "got='$sp_out' (${#sp_out})"

  # 5. 5 WAV audio chimes generation (valid RIFF header)
  rm -f /tmp/llb-start.wav /tmp/llb-ready.wav /tmp/llb-alert.wav /tmp/llb-unplug.wav /tmp/llb-plug.wav
  generate_chimes
  wav_ok=1
  for wf in start ready alert unplug plug; do
    p="/tmp/llb-${wf}.wav"
    if [ ! -s "$p" ] || [ "$(head -c 4 "$p")" != "RIFF" ]; then
      wav_ok=0
    fi
  done
  check "Generate 5 WAV chimes (RIFF, non-empty)" "$wav_ok"

  # 6. ac_state returns one of 3 valid values
  ac_st=$(ac_state)
  case "$ac_st" in
    online|offline|unknown) ac_ok=1 ;;
    *) ac_ok=0 ;;
  esac
  check "ac_state() = '${ac_st}'" "$ac_ok"

  # 7. ANSI stripping pipeline
  stripped=$(printf '%s\n' "${CYN}╔═╗${R} ${GRN}OK${R}" | sed -u $'s/\x1b\\[[0-9;?]*[[:alpha:]]//g; s/\r//g')
  check "ANSI log stripping" "$([ "$stripped" = "╔═╗ OK" ] && echo 1 || echo 0)" "got='$stripped'"

  # 8. ThinkPad EC 65535 RPM glitch filter
  f_bad=$(sanitize_fan_rpm 65535)
  f_good=$(sanitize_fan_rpm 2850)
  check "sanitize_fan_rpm filters 65535 glitch & keeps 2850" "$([ "$f_bad" = "n/a" ] && [ "$f_good" = "2850 RPM" ] && echo 1 || echo 0)" "bad='$f_bad' good='$f_good'"

  # 9. watts_to_runtime calculation
  rt=$(watts_to_runtime 19.448 57.1)
  check "watts_to_runtime(19.448, 57.1) = '~2h 56min'" "$([ "$rt" = "~2h 56min" ] && echo 1 || echo 0)" "got='$rt'"

  # 10. detect_distro_slug produces a safe non-empty slug
  slug=$(detect_distro_slug)
  [[ "$slug" =~ ^[a-z0-9][a-z0-9._-]*$ ]] && slug_ok=1 || slug_ok=0
  check "detect_distro_slug() = '${slug}'" "$slug_ok"

  # 11. hardware_slug sanitizes laptop model for results/<hardware>/ subfolder
  hw_s=$(hardware_slug "ThinkPad W540")
  check "hardware_slug('ThinkPad W540') = 'thinkpad-w540'" "$([ "$hw_s" = "thinkpad-w540" ] && echo 1 || echo 0)" "got='$hw_s'"

  echo
  if [ "$fail" = 0 ]; then
    log_ok "All internal self-tests passed (0 failures)."
    exit 0
  else
    log_err "Self-test failures: ${fail}"
    exit 1
  fi
fi

# ─── Main Benchmark Run ───
PROFILE="${PROFILE_ARG:-}"
if [ -z "$PROFILE" ]; then
  PROFILE=$(detect_distro_slug)
fi
if [ -z "$PROFILE" ]; then
  stage_header "PROFILE NAME" ""
  log_info "Could not auto-detect distribution name. Enter a short profile slug (e.g. cachyos-kde):"
  read -r -p "  profile: " PROFILE < /dev/tty
  echo
fi
if ! [[ "$PROFILE" =~ ^[a-zA-Z0-9._-]+$ ]]; then
  echo "STOP: Invalid profile name '${PROFILE}'. Use letters, digits, dots, underscores, or hyphens."
  exit 1
fi

HW_MODEL=$(detect_hardware_model)
HW_SLUG=$(hardware_slug "$HW_MODEL")
WIFI_CHIP=$(detect_wifi_chip)
SCRIPT_DIR=$(dirname "$(readlink -f "$0")")
if [ -f "$SCRIPT_DIR/media/big_buck_bunny_1080p_h264.mov" ]; then
  VIDEO_FILE="$SCRIPT_DIR/media/big_buck_bunny_1080p_h264.mov"
else
  VIDEO_FILE="$SCRIPT_DIR/big_buck_bunny_1080p_h264.mov"
fi

# Safety check: verify we are running from removable USB / Ventoy storage unless --allow-local
SRC=$(findmnt -n -o SOURCE --target "$SCRIPT_DIR" 2>/dev/null || true)
LABEL=$(lsblk -no LABEL "$SRC" 2>/dev/null | head -1 | sed 's/[[:space:]]*$//')
PKNAME=$(lsblk -no PKNAME "$SRC" 2>/dev/null | head -1)
TRAN=$(lsblk -no TRAN "/dev/${PKNAME}" 2>/dev/null | head -1)
RM_FLAG=$([ -n "$PKNAME" ] && [ -r "/sys/block/${PKNAME}/removable" ] && cat "/sys/block/${PKNAME}/removable" 2>/dev/null || echo 0)
REAL=$(readlink -f "$SRC" 2>/dev/null || true)
MAP=$(readlink -f /dev/mapper/VentoyPart 2>/dev/null || true)

if [ -n "$MAP" ] && [ "$REAL" = "$MAP" ]; then
  MEDIA_DESC="USB: VentoyPart (${SRC})"
elif [ "$LABEL" = "Ventoy" ] || [ "$LABEL" = "BENCH" ] || [ "$LABEL" = "LIVEBENCH" ]; then
  MEDIA_DESC="USB: ${LABEL} (${SRC})"
elif [ "$TRAN" = "usb" ] || [ "$RM_FLAG" = "1" ]; then
  MEDIA_DESC="USB: ${LABEL:-removable} (${SRC})"
elif [ "$ALLOW_LOCAL" = 1 ]; then
  MEDIA_DESC="Local (--allow-local, ${SRC:-unknown})"
else
  echo "STOP: ${SCRIPT_DIR} is on ${SRC:-unknown}, which does not look like removable USB media."
  echo "      To intentionally run on an installed OS, pass --allow-local."
  exit 1
fi

# Authenticate sudo once up front so unattended stages never stall on a password prompt
if command -v sudo >/dev/null 2>&1 && ! sudo -n true 2>/dev/null; then
  log_warn "sudo password required once up front (on Debian Live the default is: live)."
  sudo -v < /dev/tty || true
  echo
fi

if ! { touch "$SCRIPT_DIR/.llb_rw_test" && rm -f "$SCRIPT_DIR/.llb_rw_test"; } 2>/dev/null; then
  sudo mount -o remount,rw "$SCRIPT_DIR" 2>/dev/null || true
fi
if { touch "$SCRIPT_DIR/.llb_rw_test" && rm -f "$SCRIPT_DIR/.llb_rw_test"; } 2>/dev/null; then
  OUT_DIR="$SCRIPT_DIR/results/${HW_SLUG}"
  mkdir -p "$OUT_DIR" 2>/dev/null || OUT_DIR="$SCRIPT_DIR"
else
  OUT_DIR="/tmp/llb-results/${HW_SLUG}"
  mkdir -p "$OUT_DIR"
fi
OUT_LOG="$OUT_DIR/results-${PROFILE}-$(date +%Y%m%d-%H%M).txt"

# Colored output on terminal; stripped plain ASCII in the saved log file
exec > >(tee >(sed -u $'s/\x1b\\[[0-9;?]*[[:alpha:]]//g; s/\r//g' > "$OUT_LOG")) 2>&1

# ─── Disable screen blanking / sleep across X11, Xfce, MATE, KDE, LXQt, Hyprland ───
if [ -n "${DISPLAY:-}" ] && command -v xset >/dev/null 2>&1; then
  xset s off 2>/dev/null || true
  xset s noblank 2>/dev/null || true
  xset -dpms 2>/dev/null || true
fi
if command -v xfconf-query >/dev/null 2>&1; then
  xfconf-query -c xfce4-power-manager -p /xfce4-power-manager/blank-on-ac -n -t int -s 0 2>/dev/null || true
  xfconf-query -c xfce4-power-manager -p /xfce4-power-manager/dpms-enabled -n -t bool -s false 2>/dev/null || true
  xfconf-query -c xfce4-power-manager -p /xfce4-power-manager/lock-screen-suspend-hibernate -n -t bool -s false 2>/dev/null || true
fi
if command -v gsettings >/dev/null 2>&1; then
  gsettings set org.mate.screensaver idle-activation-enabled false 2>/dev/null || true
  gsettings set org.mate.power-manager sleep-display-ac 0 2>/dev/null || true
  gsettings set org.mate.power-manager sleep-display-battery 0 2>/dev/null || true
  gsettings set org.gnome.desktop.session idle-delay 0 2>/dev/null || true
  gsettings set org.gnome.desktop.screensaver lock-enabled false 2>/dev/null || true
fi
if command -v xscreensaver-command >/dev/null 2>&1; then
  xscreensaver-command -exit >/dev/null 2>&1 || true
fi
if command -v hyprctl >/dev/null 2>&1; then
  systemctl --user stop hypridle.service >/dev/null 2>&1 || true
  hyprctl dispatch dpms on >/dev/null 2>&1 || true
  pkill -x hypridle >/dev/null 2>&1 || true
fi
( while true; do
    xset s reset >/dev/null 2>&1 || true
    xset -dpms >/dev/null 2>&1 || true
    hyprctl dispatch dpms on >/dev/null 2>&1 || true
    mate-screensaver-command -p >/dev/null 2>&1 || true
    xscreensaver-command -deactivate >/dev/null 2>&1 || true
    xdg-screensaver reset >/dev/null 2>&1 || true
    dbus-send --session --dest=org.freedesktop.ScreenSaver --type=method_call \
      /org/freedesktop/ScreenSaver org.freedesktop.ScreenSaver.SimulateUserActivity >/dev/null 2>&1 || true
    sudo -n -v >/dev/null 2>&1 || true
    sleep 45
  done ) &
KEEPALIVE_PID=$!

# Scorecard summary defaults
SUM_KERNEL=$(uname -r)
SUM_SESSION="${XDG_SESSION_TYPE:-?} / ${XDG_CURRENT_DESKTOP:-?}"
SUM_CPU="n/a"
SUM_JITTER="n/a"
SUM_SSD="n/a"
SUM_GPU="n/a"
SUM_STT="n/a"
SUM_VAAPI="n/a"
SUM_USB_EXT="none"
SUM_WIFI_SSID="?"
SUM_WIFI_CHAN="?"
SUM_PING="skipped"
SUM_CURL="skipped"
SUM_RAM="n/a"
SUM_VID_VAAPI="n/a"
SUM_VID_SW="n/a"
SUM_BAT_IDLE="n/a"
SUM_BAT_VID="n/a"

# ─── Opening Banner ───
dark_theme_on
banner_start "$PROFILE" "$(date '+%F %T')" "$SUM_KERNEL" "$SUM_SESSION" "$MEDIA_DESC" "$OUT_LOG" "$HW_MODEL" 1
grep -E '^(PRETTY_NAME|VERSION)=' /etc/os-release 2>/dev/null | sed 's/^/  /'
echo
log_info "Display sleep inhibited for this run (X11/DBus/GNOME/MATE/Xfce/Hyprland)."
[[ "$OUT_DIR" == /tmp/* ]] && log_warn "USB partition currently read-only; buffering log in RAM and copying at exit."
log_info "Zero-write guarantee: internal drives are never mounted or written to."
log_info "Playing short audio check chime — you can step away until the AC unplug prompt."
echo
set_audio_volume
play_chime /tmp/llb-start.wav

if [ ! -f "$VIDEO_FILE" ]; then
  log_warn "big_buck_bunny_1080p_h264.mov not found on USB; downloading to /tmp (~725 MB)."
  if curl -sSL --connect-timeout 30 --speed-time 60 --speed-limit 1024 -o /tmp/llb-bbb.zip \
      https://download.blender.org/peach/bigbuckbunny_movies/big_buck_bunny_1080p_h264.mov.zip; then
    (cd /tmp && unzip -oq llb-bbb.zip) && VIDEO_FILE=/tmp/big_buck_bunny_1080p_h264.mov
  fi
fi

# ─── STAGE 1/10 ───
stage_header 1 "Tools & Initial System State"
box_top "$BLU"
inner_top "$BLU" "PRE-INSTALLED TOOLS & BASELINE PROFILE"
for cmd in vainfo mpv iw upower lsusb curl; do
  sc=$(command -v "$cmd" 2>/dev/null || true)
  if [ -n "$sc" ]; then
    inner_kv "$BLU" "$cmd" "${GRN}OK${R} (${sc})"
  else
    inner_kv "$BLU" "$cmd" "${YLW}MISSING${R}"
  fi
done
inner_sep "$BLU"
inner_kv "$BLU" "CPU profile"   "$(cpu_profile)"
inner_kv "$BLU" "Temp / fan"    "$(cpu_temp) │ $(fan_rpm)"
inner_kv "$BLU" "Audio stack"   "$(audio_stack)"
inner_kv "$BLU" "Boot time"     "$(boot_time)"
inner_bot "$BLU"
box_bot "$BLU"
echo

# ─── STAGE 2/10 ───
stage_header 2 "Out-of-the-Box Video (VA-API)"
log_info "Checking hardware video decode capability before installing extra packages."
echo
if command -v vainfo >/dev/null 2>&1; then
  with_timeout 10 vainfo 2>&1 | grep -i -E 'driver version|VAProfileH264|VAProfileHEVC|VAProfileVP9|error|fail' | sed 's/^/  /'
else
  log_warn "vainfo: not pre-installed"
fi
echo

# ─── STAGE 3/10 ───
stage_header 3 "Install Missing Tools into RAM"
log_info "Installed packages reside in Live RAM and vanish on reboot."
echo
NET_IN_S3=0
if wait_for_network 180; then
  NET_IN_S3=1
  if command -v apt-get >/dev/null 2>&1; then
    if run_with_scanner "APT-GET (RAM)" "Updating indexes and installing benchmark tools into RAM..." /tmp/llb-pkg.log \
       with_timeout 240 bash -c 'DEBIAN_FRONTEND=noninteractive sudo -E apt-get -o Acquire::Retries=2 -o Acquire::http::Timeout=20 update -qq && DEBIAN_FRONTEND=noninteractive sudo -E apt-get -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold" -o Acquire::Retries=2 -o Acquire::http::Timeout=20 install -y -qq mpv vainfo i965-va-driver intel-media-va-driver usbutils iw upower curl alsa-utils python3'; then
      log_ok "Packages installed (${LAST_CMD_SECS} s)."
    else
      log_err "PACKAGE INSTALL FAILED. Last 15 lines:"
      tail -n 15 /tmp/llb-pkg.log | sed 's/^/  /'
    fi
  elif command -v pacman >/dev/null 2>&1; then
    if run_with_scanner "PACMAN (RAM)" "Syncing and installing benchmark tools into RAM..." /tmp/llb-pkg.log \
       with_timeout 240 sudo pacman -Sy --needed --noconfirm libva-utils libva-intel-driver intel-media-driver mpv usbutils iw upower curl alsa-utils python; then
      log_ok "Packages installed (${LAST_CMD_SECS} s)."
      grep -E 'mpv|libva|intel-driver|intel-media' /tmp/llb-pkg.log | head -n 15 | sed 's/^/  /'
    else
      log_err "PACKAGE INSTALL FAILED. Last 15 lines:"
      tail -n 15 /tmp/llb-pkg.log | sed 's/^/  /'
    fi
  elif command -v dnf >/dev/null 2>&1; then
    if run_with_scanner "DNF (RAM)" "Installing benchmark tools into RAM..." /tmp/llb-pkg.log \
       with_timeout 240 sudo dnf install -y -q mpv libva-utils usbutils iw upower curl alsa-utils python3; then
      log_ok "Packages installed (${LAST_CMD_SECS} s)."
    else
      log_err "PACKAGE INSTALL FAILED. Last 15 lines:"
      tail -n 15 /tmp/llb-pkg.log | sed 's/^/  /'
    fi
  elif command -v zypper >/dev/null 2>&1; then
    if run_with_scanner "ZYPPER (RAM)" "Installing benchmark tools into RAM..." /tmp/llb-pkg.log \
       with_timeout 240 sudo zypper --non-interactive install -y mpv libva-utils usbutils iw upower curl alsa-utils python3; then
      log_ok "Packages installed (${LAST_CMD_SECS} s)."
    else
      log_err "PACKAGE INSTALL FAILED. Last 15 lines:"
      tail -n 15 /tmp/llb-pkg.log | sed 's/^/  /'
    fi
  else
    log_warn "No supported package manager (apt-get/pacman/dnf/zypper) detected; continuing with existing tools."
  fi
else
  log_err "Package install skipped because network did not come up."
fi
echo
log_info "Audio tools ready chime (not an AC prompt)."
set_audio_volume
play_chime /tmp/llb-ready.wav
echo

# ─── STAGE 4/10 ───
stage_header 4 "Hardware Video Decode (VA-API)"
VA_DRIVER=""
VA_OUT=""
if detect_vaapi_driver; then
  printf '%s\n' "$VA_OUT" | sed 's/^/  /'
  va_ver=$(printf '%s\n' "$VA_OUT" | grep -i 'driver version' | head -1 | sed -n 's/.*- \([0-9.]*\).*/\1/p')
  va_lbl="${VA_DRIVER:-auto}"
  [ -n "$va_ver" ] && va_lbl="${va_lbl} ${va_ver}"
  if printf '%s\n' "$VA_OUT" | grep -qi 'VAProfileH264'; then
    SUM_VAAPI="${va_lbl} (H.264 OK)"
    log_ok "VA-API H.264 hardware decode ready (${SUM_VAAPI})."
  else
    SUM_VAAPI="${va_lbl} (no H.264)"
    log_warn "VA-API detected (${va_lbl}) but H.264 profile missing."
  fi
else
  log_err "vainfo: no usable VA-API output"
  SUM_VAAPI="unavailable"
fi
echo

# ─── STAGE 5/10 ───
stage_header 5 "USB Peripherals & External Adapters"
log_info "Inspecting plugged-in USB network/dongle peripherals (detection only, no driver install)."
echo
USB_MATCH="${BENCH_USB_MATCH:-368b:8d81|a69c:5721|a69c:8d80|0bda:b8|0bda:c8|0e8d:7961|wireless|wi-fi|802\.11|ethernet|lan}"
USB_OUT=$(lsusb 2>/dev/null | grep -iE "$USB_MATCH" || true)
if [ -n "$USB_OUT" ]; then
  printf '%s\n' "$USB_OUT" | sed 's/^/  /'
  usb_cnt=$(printf '%s\n' "$USB_OUT" | wc -l | tr -d ' ')
  first_id=$(printf '%s\n' "$USB_OUT" | grep -oiE '[0-9a-f]{4}:[0-9a-f]{4}' | head -1)
  SUM_USB_EXT="${usb_cnt} found (${first_id:-usb})"
  log_ok "Detected ${usb_cnt} USB network/dongle device(s)."
else
  log_info "No external USB network dongles detected (built-in devices only)."
  SUM_USB_EXT="none"
fi
echo

# Helper: single HTTP download test with live in-place sysfs RX telemetry
download_test() {
  local title=$1 url=$2
  shift 2
  local rx0 rx_prev rx_now start_dl stall=0 dl_out=/tmp/llb-curl.out dl_err=/tmp/llb-curl.err
  local tick=0 drawn=0 sec dl_tot dl_inst dl_avg sp m s mb_tot mb_inst mb_avg link_line
  local curl_line curl_err_txt c_spd c_ip c_http c_proto c_mb_s

  rx0=$(rx_bytes_dev "$NET_DEV")
  rx_prev=$rx0
  start_dl=$SECONDS
  : > "$dl_out"
  : > "$dl_err"

  tty_sync
  cursor_hide

  curl -sSL --connect-timeout 30 --speed-time 60 --speed-limit 1024 "$@" -o /dev/null \
    -w 'downloaded %{size_download} B in %{time_total} s = %{speed_download} B/s, remote %{remote_ip}, http %{http_code}\n' \
    "$url" > "$dl_out" 2> "$dl_err" &
  ACTIVE_PID=$!

  while kill -0 "$ACTIVE_PID" 2>/dev/null; do
    sleep 1
    tick=$((tick + 1))
    kill -0 "$ACTIVE_PID" 2>/dev/null || break

    sec=$((SECONDS - start_dl))
    [ "$sec" -lt 1 ] && sec=1
    rx_now=$(rx_bytes_dev "$NET_DEV")
    dl_tot=$((rx_now - rx0))
    [ "$dl_tot" -lt 0 ] && dl_tot=0
    dl_inst=$((rx_now - rx_prev))
    [ "$dl_inst" -lt 0 ] && dl_inst=0
    rx_prev=$rx_now
    dl_avg=$((dl_tot / sec))

    if [ "$dl_inst" -lt 4096 ]; then
      stall=$((stall + 1))
    else
      stall=0
    fi

    if [ "$TTY_LIVE" = 1 ]; then
      sp=${SPINNER_FRAMES[$((tick % 4))]}
      m=$((sec / 60)); s=$((sec % 60))
      mb_tot=$(format_mb "$dl_tot")
      mb_inst=$(format_mb "$dl_inst")
      mb_avg=$(format_mb "$dl_avg")
      [ "$drawn" = 1 ] && printf '\e[5A' > /dev/tty 2>/dev/null || true
      if [ "$stall" -ge 15 ]; then
        link_line="${YLW}STALLED (no traffic for ${stall} s)${R}"
      else
        link_line="Link: [$(scanner "$tick" 22)]"
      fi
      {
        live_top "$CYN" "${title} (${NET_DEV:-?})"
        live_row "$CYN" "${CYN}[${sp}]${R}  Time: ${WHT}$(printf '%02d:%02d' "$m" "$s")${R}   Recv: ${GRN}${mb_tot}${R}   Now: ${WHT}${mb_inst}/s${R}"
        live_row "$CYN" "     Avg: ${CYN}${mb_avg}/s${R}   ${link_line}"
        live_row "$CYN" "     ${DIM}Official throughput is captured from curl upon finish.${R}"
        live_bot "$CYN"
      } > /dev/tty 2>/dev/null || true
      drawn=1
    fi
  done

  DL_RES_RC=0
  wait "$ACTIVE_PID" || DL_RES_RC=$?
  ACTIVE_PID=""
  [ "$drawn" = 1 ] && tty_clear_lines 5
  cursor_show

  curl_line=$(cat "$dl_out" 2>/dev/null || true)
  curl_err_txt=$(cat "$dl_err" 2>/dev/null || true)
  [ -n "$curl_line" ] && printf '  %s\n' "$curl_line"
  [ -n "$curl_err_txt" ] && printf '  %s\n' "$curl_err_txt"

  c_spd=$(printf '%s' "$curl_line" | awk '{print $8}')
  c_ip=$(printf '%s' "$curl_line" | sed -n 's/.*remote \([^,]*\),.*/\1/p')
  c_http=$(printf '%s' "$curl_line" | awk '{print $NF}')
  c_proto="IPv4"
  [[ "$c_ip" == *:* ]] && c_proto="IPv6"
  c_mb_s=$(awk -v s="${c_spd:-0}" 'BEGIN{printf "%.2f", s/1000000}')

  DL_RES_MB_S=$c_mb_s
  DL_RES_IP=${c_ip:-?}
  DL_RES_PROTO=$c_proto

  if [ "$DL_RES_RC" = 0 ]; then
    DL_RES_STATUS="OK"
    log_ok "${title}: ${WHT}${c_mb_s} MB/s${R} (${c_proto}: ${DL_RES_IP}, HTTP ${c_http:-?})."
  elif [ "$DL_RES_RC" = 28 ]; then
    DL_RES_STATUS="STALL"
    log_err "${title}: ABORTED after 60 s stall (${c_mb_s} MB/s, ${c_proto}: ${DL_RES_IP})."
  else
    DL_RES_STATUS="ERR ${DL_RES_RC}"
    log_err "${title}: ABORTED rc=${DL_RES_RC} (${c_mb_s} MB/s, ${c_proto}: ${DL_RES_IP})."
  fi
  echo
}

# ─── STAGE 6/10 ───
stage_header 6 "Network & Wi-Fi (${WIFI_CHIP})"
S6_WAIT=180
[ "$NET_IN_S3" = 0 ] && S6_WAIT=15
if ! wait_for_network "$S6_WAIT"; then
  log_warn "Ping and download tests skipped because no network is available."
  echo
fi
wifi_telemetry_card
GW=$(default_gateway)
if [ -z "$GW" ]; then
  log_err "No default gateway. Skipping ping and throughput tests."
  echo
else
  log_info "Gateway: ${WHT}${GW}${R} — sending 100 ICMP pings (~20 s, single run)."
  echo
  run_with_scanner "GATEWAY PING" "Sending 100 ICMP packets to ${GW} (0.2 s interval)..." /tmp/llb-ping.log \
    ping -c 100 -i 0.2 -w 30 "$GW" || true
  PING_TAIL=$(tail -n 2 /tmp/llb-ping.log)
  printf '%s\n' "$PING_TAIL" | sed 's/^/  /'
  echo
  ping_loss=$(printf '%s\n' "$PING_TAIL" | grep -oE '[0-9.]+% packet loss' | head -1)
  ping_avg=$(printf '%s\n' "$PING_TAIL" | awk -F'/' '/rtt|round-trip/{print $5 " ms"}')
  SUM_PING="${ping_loss:-?}, avg ${ping_avg:-?}"

  NET_DEV=$(active_net_iface)
  DEV_WIFI=$(wifi_iface)
  PS_ORIG=$([ -n "$DEV_WIFI" ] && command -v iw >/dev/null 2>&1 && iw dev "$DEV_WIFI" get power_save 2>/dev/null | awk '{print $NF; exit}' || true)

  URL_1="${BENCH_URL_1:-https://proof.ovh.net/files/100Mb.dat}"
  URL_2="${BENCH_URL_2:-https://geo.mirror.pkgbuild.com/iso/latest/archlinux-x86_64.iso}"

  log_info "Testing 2 independent non-Cloudflare mirrors (stock power_save=${PS_ORIG:-n/a}):"
  echo

  download_test "6A: Mirror 1 (100 MB)" "$URL_1"
  M1_SPD=$DL_RES_MB_S; M1_ST=$DL_RES_STATUS

  if [ -z "${BENCH_URL_2:-}" ]; then
    download_test "6B: Mirror 2 (200 MB)" "$URL_2" -r 0-209715199
  else
    download_test "6B: Mirror 2" "$URL_2"
  fi
  M2_SPD=$DL_RES_MB_S; M2_ST=$DL_RES_STATUS

  # 6C: Controlled A/B test with Wi-Fi power_save OFF (only when stock is ON),
  # immediately restoring stock power_save ON before idle RAM and battery stages!
  AB_NOTE=""
  if [ "$PS_ORIG" = "on" ] && [ -n "$DEV_WIFI" ] && command -v iw >/dev/null 2>&1; then
    log_warn "A/B control: temporarily disabling power_save on ${DEV_WIFI} and repeating Mirror 1 (will restore ON)."
    echo
    sudo iw dev "$DEV_WIFI" set power_save off 2>/dev/null || true
    download_test "6C: Mirror 1 (ps=OFF)" "$URL_1"
    AB_SPD=$DL_RES_MB_S; AB_ST=$DL_RES_STATUS
    sudo iw dev "$DEV_WIFI" set power_save on 2>/dev/null || true
    PS_AFTER=$(iw dev "$DEV_WIFI" get power_save 2>/dev/null | awk '{print $NF; exit}' || true)
    log_ok "Restored stock power_save=${PS_AFTER:-?} before RAM and battery stages."
    echo
    AB_NOTE="ps=ON ${M1_SPD} vs ps=OFF ${AB_SPD} MB/s (${AB_ST})"
  fi

  box_top "$BLU"
  inner_top "$BLU" "NETWORK THROUGHPUT SUMMARY (NON-CLOUDFLARE)"
  inner_kv "$BLU" "Mirror 1 (100M)" "${WHT}${M1_SPD} MB/s${R} (${M1_ST})"
  inner_kv "$BLU" "Mirror 2 (200M)" "${WHT}${M2_SPD} MB/s${R} (${M2_ST})"
  [ -n "$AB_NOTE" ] && inner_kv "$BLU" "A/B power_save" "${AB_NOTE}"
  inner_bot "$BLU"
  box_bot "$BLU"
  echo

  SUM_CURL="M1 ${M1_SPD} / M2 ${M2_SPD} MB/s"
fi

# ─── STAGE 7/10 ───
stage_header 7 "Idle RAM Footprint (5 min settle)"
log_info "Do not touch the laptop. Progress updates in-place."
echo
countdown 300 "hands off — settling desktop before RAM snapshot" 1

read -r MEM_TOT MEM_AVL MEM_USED < <(awk '/^MemTotal|^MemAvailable/{v[$1]=$2} END{
  t=int(v["MemTotal:"]/1024); a=int(v["MemAvailable:"]/1024); u=int((v["MemTotal:"]-v["MemAvailable:"])/1024);
  printf "%d %d %d\n", t, a, u
}' /proc/meminfo)
SUM_RAM="${MEM_USED} / ${MEM_TOT} MiB"

box_top "$BLU"
inner_top "$BLU" "RAM FOOTPRINT AFTER 5 MINUTES IDLE"
inner_kv "$BLU" "MemTotal"     "${MEM_TOT} MiB"
inner_kv "$BLU" "MemAvailable" "${MEM_AVL} MiB"
inner_kv "$BLU" "Used"         "${WHT}${MEM_USED} MiB${R} (total - available)"
inner_bot "$BLU"
box_bot "$BLU"
echo

# ─── STAGE 8/10: CPU, scheduler jitter, read-only SSD, GPU & Voice-to-Text ───
stage_header 8 "CPU, Jitter, SSD (RO), GPU & STT"
T_BEFORE=$(cpu_temp)
F_BEFORE=$(fan_rpm)
N_CPU=$(nproc 2>/dev/null || echo 1)

cat << 'PY' > /tmp/llb-bench.py
import math, os, shutil, subprocess, sys, time

video = sys.argv[1]
ncpu = max(1, int(sys.argv[2]))

def run_sha_single(mb=256):
    t0 = time.perf_counter()
    p = subprocess.run(
        f"dd if=/dev/zero bs=1M count={mb} status=none | sha256sum >/dev/null",
        shell=True, check=False
    )
    dt = max(0.001, time.perf_counter() - t0)
    return mb / dt if p.returncode == 0 else 0.0

def run_sha_multi(mb=256, threads=1):
    t0 = time.perf_counter()
    procs = [
        subprocess.Popen(
            f"dd if=/dev/zero bs=1M count={mb} status=none | sha256sum >/dev/null",
            shell=True
        )
        for _ in range(threads)
    ]
    rcs = [p.wait() for p in procs]
    dt = max(0.001, time.perf_counter() - t0)
    return (mb * threads) / dt if all(r == 0 for r in rcs) else 0.0

def run_gzip_real(path, mb=64):
    if not os.path.isfile(path):
        return 0.0
    t0 = time.perf_counter()
    p = subprocess.run(
        ["bash", "-c", f'dd if="$1" bs=1M count={mb} status=none | gzip -1 > /dev/null', "_", path],
        check=False
    )
    dt = max(0.001, time.perf_counter() - t0)
    return mb / dt if p.returncode == 0 else 0.0

def run_tmpfs_rw(mb=256):
    tmp = "/tmp/llb-io-bench.bin"
    try:
        t0 = time.perf_counter()
        p1 = subprocess.run(["dd", "if=/dev/zero", f"of={tmp}", "bs=1M", f"count={mb}", "status=none"], check=False)
        tw = max(0.001, time.perf_counter() - t0)
        t0 = time.perf_counter()
        p2 = subprocess.run(["dd", f"if={tmp}", "of=/dev/null", "bs=1M", f"count={mb}", "status=none"], check=False)
        tr = max(0.001, time.perf_counter() - t0)
        w = mb / tw if p1.returncode == 0 else 0.0
        r = mb / tr if p2.returncode == 0 else 0.0
        return w, r
    finally:
        if os.path.exists(tmp):
            os.remove(tmp)

def run_vfs_small(count=2000):
    d = "/tmp/llb-vfs-bench"
    shutil.rmtree(d, ignore_errors=True)
    os.makedirs(d, exist_ok=True)
    try:
        payload = b"linux-live-bench-vfs-payload-012345" * 4
        t0 = time.perf_counter()
        for i in range(count):
            with open(f"{d}/f{i}", "wb") as f:
                f.write(payload)
        for i in range(count):
            with open(f"{d}/f{i}", "rb") as f:
                _ = f.read()
        for i in range(count):
            os.remove(f"{d}/f{i}")
        dt = max(0.001, time.perf_counter() - t0)
        return (count * 3) / dt
    finally:
        shutil.rmtree(d, ignore_errors=True)

def run_usb_read(path, mb=64):
    if not os.path.isfile(path):
        return 0.0
    t0 = time.perf_counter()
    p = subprocess.run(["dd", f"if={path}", "of=/dev/null", "bs=1M", f"count={mb}", "iflag=direct", "status=none"],
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)
    if p.returncode != 0:
        t0 = time.perf_counter()
        p = subprocess.run(["dd", f"if={path}", "of=/dev/null", "bs=1M", f"count={mb}", "status=none"], check=False)
    dt = max(0.001, time.perf_counter() - t0)
    return mb / dt if p.returncode == 0 else 0.0

def run_ssd_readonly(mb=256):
    """Strict read-only direct I/O from non-removable disks — ZERO writes, ZERO mounts."""
    res = []
    for name in sorted(os.listdir("/sys/block")):
        if not (name.startswith("sd") or name.startswith("nvme")):
            continue
        rem_p = f"/sys/block/{name}/removable"
        try:
            if open(rem_p).read().strip() != "0":
                continue
        except OSError:
            continue
        dev = f"/dev/{name}"
        t0 = time.perf_counter()
        p = subprocess.run(
            ["sudo", "-n", "dd", f"if={dev}", "of=/dev/null", "bs=1M", f"count={mb}", "iflag=direct", "status=none"],
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False
        )
        dt = max(0.001, time.perf_counter() - t0)
        if p.returncode == 0:
            res.append(f"{name}:{mb/dt:.0f}")
    return "/".join(res) if res else "n/a"

def run_scheduler_jitter(threads=4, ticks=220, period=0.01):
    """Measure wake-up latency (ms) under 100% CPU load across all hardware threads."""
    burners = [
        subprocess.Popen(["python3", "-c", "x=1.0001\nwhile True: x=(x*1.00001)%997.0"])
        for _ in range(threads)
    ]
    time.sleep(0.2)
    jitters = []
    try:
        for _ in range(ticks):
            t0 = time.perf_counter()
            time.sleep(period)
            late_ms = max(0.0, (time.perf_counter() - t0 - period) * 1000.0)
            jitters.append(late_ms)
    finally:
        for b in burners:
            b.terminate()
        for b in burners:
            try:
                b.wait(timeout=2)
            except subprocess.TimeoutExpired:
                b.kill()
    jitters.sort()
    med = jitters[len(jitters) // 2]
    p99 = jitters[int(len(jitters) * 0.99)]
    return med, p99

def run_stt_math():
    """Deterministic single-thread FP32/trig loop simulating local STT workload (kops/s)."""
    t0 = time.perf_counter()
    acc = 0.0
    n = 350000
    for i in range(1, n + 1):
        acc += math.sin(i * 0.0013) * math.cos(i * 0.0029)
    dt = max(0.001, time.perf_counter() - t0)
    if acc == 999999999.0:
        print(acc)
    return (n / dt) / 1000.0

s1 = run_sha_single(256)
sm = run_sha_multi(256, ncpu)
gz = run_gzip_real(video, 64)
tfw, tfr = run_tmpfs_rw(256)
vfs = run_vfs_small(2000)
ur = run_usb_read(video, 64)
ssd = run_ssd_readonly(256)
jmed, jp99 = run_scheduler_jitter(ncpu, 220, 0.01)
stt = run_stt_math()
scale = (sm / s1) if s1 > 0 else 0.0
print(f"{s1:.1f} {sm:.1f} {scale:.2f} {gz:.1f} {tfw:.0f} {tfr:.0f} {vfs:.0f} {ur:.1f} {ssd} {jmed:.2f} {jp99:.2f} {stt:.1f}")
PY

run_with_scanner "CPU / JITTER / SSD (RO)" "SHA-256, gzip, RAM/VFS 2000 files, direct SSD read, scheduler jitter..." /tmp/llb-bench.out \
  python3 /tmp/llb-bench.py "$VIDEO_FILE" "$N_CPU" || true
rm -f /tmp/llb-bench.py

T_AFTER=$(cpu_temp)
F_AFTER=$(fan_rpm)
read -r B_SHA1 B_SHAM B_SCALE B_GZIP B_TMPW B_TMPR B_VFS B_USBR B_SSD B_JMED B_JP99 B_STT < /tmp/llb-bench.out 2>/dev/null || true

gpu_status
voice_readiness

box_top "$BLU"
inner_top "$BLU" "CPU, SCHEDULER JITTER & I/O (ZERO SSD WRITES)"
inner_kv "$BLU" "CPU 1-thread"    "${WHT}${B_SHA1:-?} MB/s${R} (SHA-256, 256 MB)"
inner_kv "$BLU" "CPU ${N_CPU}-thread" "${WHT}${B_SHAM:-?} MB/s${R} (scaling ${B_SCALE:-?}x)"
inner_kv "$BLU" "gzip compress"   "${WHT}${B_GZIP:-?} MB/s${R} (64 MB real video)"
inner_kv "$BLU" "Sched. jitter"   "med ${WHT}${B_JMED:-?} ms${R} │ p99 ${WHT}${B_JP99:-?} ms${R} (100% load)"
inner_kv "$BLU" "RAM /tmp R/W"    "write ${B_TMPW:-?} / read ${B_TMPR:-?} MB/s"
inner_kv "$BLU" "VFS small files" "${WHT}${B_VFS:-?} op/s${R} (2000 files in RAM)"
inner_kv "$BLU" "SSD (read-only)" "${WHT}${B_SSD:-n/a}${R} MB/s (iflag=direct)"
inner_kv "$BLU" "USB direct read" "${B_USBR:-?} MB/s (64 MB video file)"
inner_kv "$BLU" "Thermals"        "${T_BEFORE} -> ${WHT}${T_AFTER}${R}  │  ${F_BEFORE} -> ${F_AFTER}"
inner_bot "$BLU"
box_bot "$BLU"
echo

box_top "$BLU"
inner_top "$BLU" "GPU POWER STATES & VOICE-TO-TEXT READINESS"
idx_g=1
for gl in "${GPU_REPORT[@]}"; do
  inner_kv "$BLU" "GPU ${idx_g}" "${gl}"
  idx_g=$((idx_g + 1))
done
inner_sep "$BLU"
inner_kv "$BLU" "STT SIMD"        "${STT_AVX}"
inner_kv "$BLU" "STT FP32 math"   "${WHT}${B_STT:-?} kops/s${R} (1-thread)"
inner_kv "$BLU" "Microphone"      "${STT_MIC}"
inner_kv "$BLU" "Text injection"  "${STT_INJECT}"
inner_bot "$BLU"
box_bot "$BLU"
echo

storage_sysfs_card
SUM_CPU="1T ${B_SHA1:-?} / MT ${B_SHAM:-?} MB/s (${T_AFTER})"
SUM_JITTER="med ${B_JMED:-?} ms, p99 ${B_JP99:-?} ms"
SUM_SSD="${B_SSD:-n/a} MB/s"
SUM_GPU="${GPU_DGPU_STATE}"
SUM_STT="${STT_AVX%% *}, ${B_STT:-?} kops/s"

# ─── STAGE 9/10 ───
run_video_test() {
  local mode=$1 cpu_val hw_info drops drop_sample w_lim=0
  log_info "Playing 1080p H.264 (${WHT}hwdec=${mode}${R}) fullscreen for ~60 s. Hands off."
  echo
  if [ -n "$VA_DRIVER" ]; then
    LIBVA_DRIVER_NAME="$VA_DRIVER" mpv --hwdec="$mode" --fs --length=60 --no-audio --msg-level=vd=v "$VIDEO_FILE" > "/tmp/llb-mpv-$mode.log" 2>&1 &
  else
    mpv --hwdec="$mode" --fs --length=60 --no-audio --msg-level=vd=v "$VIDEO_FILE" > "/tmp/llb-mpv-$mode.log" 2>&1 &
  fi
  ACTIVE_PID=$!
  # Refresh every 5 s so the compositor is not woken up every second during fullscreen video
  countdown 50 "1080p H.264 playback (hwdec=${mode})" 5
  cpu_val=$(ps -o %cpu= -p "$ACTIVE_PID" 2>/dev/null | tr -d ' ' || true)
  [ -z "$cpu_val" ] && cpu_val="finished"
  while kill -0 "$ACTIVE_PID" 2>/dev/null && [ "$w_lim" -lt 30 ]; do
    sleep 1
    w_lim=$((w_lim + 1))
  done
  if kill -0 "$ACTIVE_PID" 2>/dev/null; then
    log_warn "mpv (${mode}) hung past 80 s — terminating."
    kill "$ACTIVE_PID" 2>/dev/null || true
    sleep 1
    kill -9 "$ACTIVE_PID" 2>/dev/null || true
  fi
  wait "$ACTIVE_PID" 2>/dev/null || true
  ACTIVE_PID=""

  hw_info=$(grep -i -E 'Using hardware decoding|hwdec|Using software decoding' "/tmp/llb-mpv-$mode.log" | head -3 || true)
  drops=$(grep -c -i 'drop' "/tmp/llb-mpv-$mode.log" || true)
  drop_sample=$(grep -i 'drop' "/tmp/llb-mpv-$mode.log" | head -2 || true)

  box_top "$BLU"
  inner_top "$BLU" "VIDEO RESULT (hwdec=${mode})"
  inner_kv "$BLU" "mpv CPU"       "${WHT}${cpu_val} %${R} (average)"
  inner_kv "$BLU" "Drop lines"    "${drops}"
  inner_kv "$BLU" "Temp / fan"    "$(cpu_temp) │ $(fan_rpm)"
  inner_bot "$BLU"
  box_bot "$BLU"
  [ -n "$hw_info" ] && printf '%s\n' "$hw_info" | sed 's/^/  /'
  if [ "${drops:-0}" -gt 0 ] && [ -n "$drop_sample" ]; then
    log_info "Sample 'drop' lines (diagnostics):"
    printf '%s\n' "$drop_sample" | sed 's/^/    /'
  fi
  echo

  if [ "$mode" = "vaapi" ]; then
    SUM_VID_VAAPI="CPU ${cpu_val}%, drop: ${drops}"
    SUM_VAAPI_CPU="$cpu_val"
    SUM_VAAPI_DROP="$drops"
  else
    SUM_VID_SW="CPU ${cpu_val}%, drop: ${drops}"
  fi
}

stage_header 9 "1080p H.264 Video (VA-API vs SW)"
run_video_test vaapi
run_video_test no

# ─── STAGE 10/10 ───
stage_header 10 "Battery Power Draw (Direct Sysfs)"
BAT_SYS=$(ls -d /sys/class/power_supply/BAT* 2>/dev/null | head -1 || true)
BAT=$(upower -e 2>/dev/null | grep -m1 BAT || true)

if [ -z "$BAT_SYS" ] && [ -z "$BAT" ]; then
  log_warn "No battery detected (desktop PC or battery removed). Skipping Stage 10."
  echo
  SUM_BAT_IDLE="no battery"
  SUM_BAT_VID="no battery"
else
  prompt_ac_action "UNPLUG"
  log_info "Keep AC unplugged. Waiting 60 s for power rails to settle."
  echo
  countdown 60 "settling power draw after unplugging AC" 1
  gpu_status
  SUM_GPU="${GPU_DGPU_STATE}"
  log_info "On-battery profile: $(cpu_profile)  │  $(cpu_temp) │ $(fan_rpm)  │  GPU: ${GPU_DGPU_STATE}"
  echo

  # Standardize display brightness at 50% for fair cross-distro comparison
  BL_DEV=""
  if [ -d /sys/class/backlight/intel_backlight ]; then
    BL_DEV=/sys/class/backlight/intel_backlight
  elif [ -d /sys/class/backlight/amdgpu_bl0 ]; then
    BL_DEV=/sys/class/backlight/amdgpu_bl0
  else
    BL_DEV=$(ls -d /sys/class/backlight/* 2>/dev/null | head -1 || true)
  fi
  if [ -n "$BL_DEV" ] && [ -r "$BL_DEV/max_brightness" ]; then
    echo $(( $(cat "$BL_DEV/max_brightness") / 2 )) | sudo tee "$BL_DEV/brightness" >/dev/null
    log_ok "Backlight set to 50% (${BL_DEV})."
  else
    log_warn "No backlight interface found in /sys/class/backlight."
  fi
  echo

  BAT_SRC="upower"
  BAT_WH=""
  BAT_DESIGN_WH=""
  BAT_HEALTH=""

  read_battery_wh() {
    local ef="" ed="" cf="" cd="" vn=""
    BAT_WH="" BAT_DESIGN_WH="" BAT_HEALTH=""
    if [ -n "$BAT_SYS" ] && [ -r "$BAT_SYS/energy_full" ]; then
      read -r ef < "$BAT_SYS/energy_full" 2>/dev/null || ef=""
      [ -r "$BAT_SYS/energy_full_design" ] && read -r ed < "$BAT_SYS/energy_full_design" 2>/dev/null || ed=""
      if [[ "$ef" =~ ^[0-9]+$ ]] && [ "$ef" -gt 0 ]; then
        BAT_WH=$(awk -v e="$ef" 'BEGIN{printf "%.1f", e/1000000}')
        if [[ "$ed" =~ ^[0-9]+$ ]] && [ "$ed" -gt 0 ]; then
          BAT_DESIGN_WH=$(awk -v d="$ed" 'BEGIN{printf "%.1f", d/1000000}')
          BAT_HEALTH=$(awk -v e="$ef" -v d="$ed" 'BEGIN{printf "%d%%", (e*100/d)+0.5}')
        fi
        return 0
      fi
    fi
    if [ -n "$BAT_SYS" ] && [ -r "$BAT_SYS/charge_full" ] && [ -r "$BAT_SYS/voltage_now" ]; then
      read -r cf < "$BAT_SYS/charge_full" 2>/dev/null || cf=""
      read -r vn < "$BAT_SYS/voltage_now" 2>/dev/null || vn=""
      [ -r "$BAT_SYS/charge_full_design" ] && read -r cd < "$BAT_SYS/charge_full_design" 2>/dev/null || cd=""
      if [[ "$cf" =~ ^[0-9]+$ ]] && [[ "$vn" =~ ^[0-9]+$ ]] && [ "$cf" -gt 0 ] && [ "$vn" -gt 0 ]; then
        BAT_WH=$(awk -v c="$cf" -v v="$vn" 'BEGIN{printf "%.1f", (c*v)/1000000000000}')
        if [[ "$cd" =~ ^[0-9]+$ ]] && [ "$cd" -gt 0 ]; then
          BAT_DESIGN_WH=$(awk -v d="$cd" -v v="$vn" 'BEGIN{printf "%.1f", (d*v)/1000000000000}')
          BAT_HEALTH=$(awk -v c="$cf" -v d="$cd" 'BEGIN{printf "%d%%", (c*100/d)+0.5}')
        fi
        return 0
      fi
    fi
    if [ -n "$BAT" ]; then
      local up_txt
      up_txt=$(with_timeout 10 upower -i "$BAT" 2>/dev/null || true)
      ef=$(printf '%s\n' "$up_txt" | awk '/energy-full:/{print $2; exit}')
      ed=$(printf '%s\n' "$up_txt" | awk '/energy-full-design:/{print $2; exit}')
      if [ -n "$ef" ]; then
        BAT_WH=$(awk -v e="$ef" 'BEGIN{printf "%.1f", e+0}')
        if [ -n "$ed" ]; then
          BAT_DESIGN_WH=$(awk -v d="$ed" 'BEGIN{printf "%.1f", d+0}')
          BAT_HEALTH=$(awk -v e="$ef" -v d="$ed" 'BEGIN{if(d>0) printf "%d%%", (e*100/d)+0.5}')
        fi
      fi
    fi
  }

  read_battery_wh
  if [ -n "$BAT_WH" ]; then
    log_ok "Battery capacity: ${WHT}${BAT_WH} Wh${R}${BAT_HEALTH:+ (health ${BAT_HEALTH} of ${BAT_DESIGN_WH} Wh)}."
    echo
  fi

  # Direct kernel power readout (bypasses upowerd 30 s polling cache)
  read_power_watts() {
    local raw cur vol
    POWER_W=""
    if [ -n "$BAT_SYS" ] && [ -r "$BAT_SYS/power_now" ]; then
      read -r raw < "$BAT_SYS/power_now" 2>/dev/null || raw=""
      if [[ "$raw" =~ ^-?[0-9]+$ ]] && [ "${raw#-}" -gt 0 ]; then
        BAT_SRC="sysfs power_now (direct)"
        POWER_W=$(awk -v p="${raw#-}" 'BEGIN{printf "%.3f", p/1000000}')
        return 0
      fi
    fi
    if [ -n "$BAT_SYS" ] && [ -r "$BAT_SYS/current_now" ] && [ -r "$BAT_SYS/voltage_now" ]; then
      read -r cur < "$BAT_SYS/current_now" 2>/dev/null || cur=""
      read -r vol < "$BAT_SYS/voltage_now" 2>/dev/null || vol=""
      if [[ "$cur" =~ ^-?[0-9]+$ ]] && [[ "$vol" =~ ^[0-9]+$ ]] && [ "${cur#-}" -gt 0 ] && [ "$vol" -gt 0 ]; then
        BAT_SRC="sysfs current*voltage (direct)"
        POWER_W=$(awk -v c="${cur#-}" -v v="$vol" 'BEGIN{printf "%.3f", (c*v)/1000000000000}')
        return 0
      fi
    fi
    BAT_SRC="upower (fallback)"
    if [ -n "$BAT" ]; then
      POWER_W=$(with_timeout 10 upower -i "$BAT" 2>/dev/null | awk '/energy-rate/{print $2}')
    fi
  }

  sample_battery_power() {
    local label=$1 target_var=$2
    local nums=/tmp/llb-rate.txt
    : > "$nums"
    local vals=()
    local i w ac ac_online_cnt=0 drawn=0 prc med min_w max_w ac_badge

    tty_sync
    cursor_hide

    for i in $(seq 1 18); do
      read_power_watts
      w=$POWER_W
      ac=$(ac_state)
      [ "$ac" = "online" ] && ac_online_cnt=$((ac_online_cnt + 1))

      if [ -n "$w" ]; then
        echo "$w" >> "$nums"
        vals+=("$w")
      fi

      read -r med min_w max_w < <(sort -n "$nums" | awk '{a[NR]=$1} END{
        if (NR>0) printf "%s %s %s\n", a[int((NR+1)/2)], a[1], a[NR];
        else printf "n/a n/a n/a\n";
      }')

      if [ "$TTY_LIVE" = 1 ]; then
        prc=$((i * 100 / 18))
        if [ "$ac" = "offline" ]; then ac_badge="${GRN}UNPLUGGED${R}"
        elif [ "$ac" = "online" ]; then ac_badge="${RED}PLUGGED IN!${R}"
        else ac_badge="${GRY}?${R}"
        fi
        [ "$drawn" = 1 ] && printf '\e[5A' > /dev/tty 2>/dev/null || true
        {
          live_top "$BLU" "$(printf 'BATTERY: %s (%02d/18)' "$label" "$i")"
          live_row "$BLU" "Now: ${WHT}${w:-n/a} W${R}   Median: ${CYN}${med} W${R}   AC: ${ac_badge}"
          live_row "$BLU" "Progress: ${BLU}$(progress_bar "$prc" 24)${R} ${WHT}$(printf '%3d%%' "$prc")${R}  (~$(((18 - i) * 10)) s left)"
          live_row "$BLU" "Sparkline: ${GRN}$(sparkline 18 "${vals[@]}")${R}   min ${min_w} / max ${max_w} W"
          live_bot "$BLU"
        } > /dev/tty 2>/dev/null || true
        drawn=1
      fi

      [ "$i" -lt 18 ] && sleep 10
    done

    [ "$drawn" = 1 ] && tty_clear_lines 5
    cursor_show

    local cnt=${#vals[@]}
    local ac_verdict="${GRN}unplugged for entire measurement${R}"
    local ac_short="AC: off"
    if [ "$ac_online_cnt" -gt 0 ]; then
      ac_verdict="${RED}WARNING: AC plugged in for ${ac_online_cnt}/18 samples!${R}"
      ac_short="AC: ON ${ac_online_cnt}/18!"
    fi

    local r1="" r2="" r3="" idx est_rt=""
    for ((idx = 0; idx < cnt && idx < 6; idx++)); do r1+="${vals[$idx]} "; done
    for ((idx = 6; idx < cnt && idx < 12; idx++)); do r2+="${vals[$idx]} "; done
    for ((idx = 12; idx < cnt; idx++)); do r3+="${vals[$idx]} "; done
    est_rt=$(watts_to_runtime "$med" "$BAT_WH")

    box_top "$BLU"
    inner_top "$BLU" "BATTERY — ${label} (${cnt}/18 samples)"
    inner_kv "$BLU" "Median power"   "${WHT}${med} W${R} (${min_w}-${max_w} W)"
    [ -n "$est_rt" ] && inner_kv "$BLU" "Est. runtime" "${GRN}${est_rt}${R} on this battery (${BAT_WH} Wh)"
    inner_kv "$BLU" "Sparkline"      "${GRN}$(sparkline 18 "${vals[@]}")${R}"
    inner_kv "$BLU" "Sensor"         "${BAT_SRC}"
    inner_kv "$BLU" "AC status"      "${ac_verdict}"
    inner_sep "$BLU"
    inner_row "$BLU" "${GRY}Samples 01-06:${R} ${r1:-n/a}"
    inner_row "$BLU" "${GRY}Samples 07-12:${R} ${r2:-n/a}"
    inner_row "$BLU" "${GRY}Samples 13-18:${R} ${r3:-n/a}"
    inner_bot "$BLU"
    box_bot "$BLU"
    echo
    printf '  median %s W across %d samples%s (%s)\n\n' "$med" "$cnt" "${est_rt:+, est. $est_rt at $BAT_WH Wh}" "$BAT_SRC"

    if [ -n "$est_rt" ]; then
      printf -v "$target_var" '%s (%s W, %s)' "$est_rt" "$med" "$ac_short"
    else
      printf -v "$target_var" 'median %s W (%s)' "$med" "$ac_short"
    fi
    if [ "$target_var" = "SUM_BAT_IDLE" ]; then
      CSV_BAT_IDLE_W="$med"; CSV_BAT_IDLE_T="$est_rt"
    else
      CSV_BAT_VID_W="$med"; CSV_BAT_VID_T="$est_rt"
    fi
  }

  log_info "Idle battery draw: 3 minutes (18 samples x 10 s, direct sysfs). Keep AC unplugged."
  echo
  sample_battery_power "IDLE" SUM_BAT_IDLE

  printf '  %sDO NOT RECONNECT AC YET.%s Hardware video battery test starts now.\n\n' "$RED" "$R"
  log_info "1080p VA-API video on battery (10 s warm-up + 18 samples x 10 s)."
  echo
  if [ -n "$VA_DRIVER" ]; then
    LIBVA_DRIVER_NAME="$VA_DRIVER" mpv --hwdec=vaapi --fs --loop-file=inf --no-audio "$VIDEO_FILE" >/dev/null 2>&1 &
  else
    mpv --hwdec=vaapi --fs --loop-file=inf --no-audio "$VIDEO_FILE" >/dev/null 2>&1 &
  fi
  ACTIVE_PID=$!
  sleep 10
  sample_battery_power "VAAPI VIDEO" SUM_BAT_VID
  kill "$ACTIVE_PID" 2>/dev/null || true
  sleep 1
  kill -9 "$ACTIVE_PID" 2>/dev/null || true
  wait "$ACTIVE_PID" 2>/dev/null || true
  ACTIVE_PID=""
fi

# ─── FINISH ───
stage_header "DONE" "$PROFILE"

DMESG_ERR=$( (sudo -n dmesg 2>/dev/null || dmesg 2>/dev/null) | grep -iE '(iwlwifi|ath[0-9]|rtw|mt79).*\b(err|error|fail|timeout|reset|microcode)\b|(i915|amdgpu|nouveau).*\b(hang|hung|reset|error|gpu crash)\b|thermal.*throttl|oom-killer' | tail -n 5 || true )
if [ -n "$DMESG_ERR" ]; then
  log_warn "Hardware errors detected in dmesg during run (last 5 lines):"
  printf '%s\n' "$DMESG_ERR" | sed 's/^/    /'
  echo
else
  log_ok "dmesg: 0 hardware errors (Wi-Fi / GPU / thermal / OOM)."
  echo
fi

summary_scorecard

CSV_FILE="$OUT_DIR/summary.csv"
if [ ! -f "$CSV_FILE" ]; then
  printf 'timestamp,hardware,profile,kernel,session,cpu_1t_mbs,cpu_mt_mbs,gzip_mbs,jitter_med_ms,jitter_p99_ms,vfs_ops,ssd_read_mbs,stt_kops,gpu_battery,ram_used_mib,mirror1_mbs,mirror2_mbs,wifi_ps,vaapi_cpu,vaapi_drop,bat_wh,bat_idle_w,bat_idle_time,bat_vid_w,bat_vid_time\n' > "$CSV_FILE" 2>/dev/null || true
fi
printf '%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s\n' \
  "$(date '+%F %T')" "${HW_MODEL//,/ }" "$PROFILE" "$SUM_KERNEL" "$SUM_SESSION" \
  "${B_SHA1:-}" "${B_SHAM:-}" "${B_GZIP:-}" "${B_JMED:-}" "${B_JP99:-}" \
  "${B_VFS:-}" "${B_SSD:-}" "${B_STT:-}" "${GPU_DGPU_STATE:-}" "${MEM_USED:-}" \
  "${M1_SPD:-}" "${M2_SPD:-}" "${PS_ORIG:-}" \
  "${SUM_VAAPI_CPU:-}" "${SUM_VAAPI_DROP:-}" "${BAT_WH:-}" \
  "${CSV_BAT_IDLE_W:-}" "${CSV_BAT_IDLE_T:-}" "${CSV_BAT_VID_W:-}" "${CSV_BAT_VID_T:-}" \
  >> "$CSV_FILE" 2>/dev/null || true

sleep 0.2
sync
if [[ "$OUT_DIR" == /tmp/* ]] && [ -f "$OUT_LOG" ]; then
  sudo mount -o remount,rw "$SCRIPT_DIR" 2>/dev/null || true
  USB_RES_DIR="$SCRIPT_DIR/results/${HW_SLUG}"
  if mkdir -p "$USB_RES_DIR" 2>/dev/null && cp "$OUT_LOG" "$USB_RES_DIR/$(basename "$OUT_LOG")" 2>/dev/null; then
    OUT_LOG="$USB_RES_DIR/$(basename "$OUT_LOG")"
    if [ -f "$CSV_FILE" ]; then
      if [ ! -f "$USB_RES_DIR/summary.csv" ]; then
        cp "$CSV_FILE" "$USB_RES_DIR/summary.csv" 2>/dev/null || true
      else
        tail -n +2 "$CSV_FILE" >> "$USB_RES_DIR/summary.csv" 2>/dev/null || true
      fi
    fi
    OUT_DIR="$USB_RES_DIR"
    sync
  fi
fi
if [ -f "$OUT_LOG" ] && [[ "$OUT_DIR" != /tmp/* ]]; then
  log_ok "Log saved: ${WHT}${OUT_LOG}${R}"
  log_ok "Log size: $(wc -c < "$OUT_LOG") bytes. Run complete."
else
  log_err "Log remained in RAM only: ${OUT_LOG}"
  log_warn "Copy or photograph the scorecard before shutting down."
fi
echo

if [ -n "$BAT_SYS" ] || [ -n "$BAT" ]; then
  prompt_ac_action "RECONNECT"
fi

sleep 0.2
sync
if [ "$NO_POWEROFF" = 1 ] || [ "$ALLOW_LOCAL" = 1 ]; then
  log_ok "Skipping poweroff (--no-poweroff / --allow-local). You may inspect ${OUT_LOG}."
  exit 0
fi
log_info "Powering off laptop. Remove USB stick only after power LED turns off."
sudo systemctl poweroff || systemctl poweroff
