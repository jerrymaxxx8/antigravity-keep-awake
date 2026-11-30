#!/bin/sh
# Antigravity lifecycle hook: prevent macOS idle sleep ONLY while agent turns are active.
# Mirrors Codex's prevent_idle_sleep behavior (caffeinate -i: blocks idle system sleep, allows display sleep).
# Design goals:
#   - Zero polling, zero background daemon (only native macOS /usr/bin/caffeinate while active)
#   - Minimal CPU (~2-3ms per hook via pure /bin/sh + single native /usr/bin/jq call)
#   - Minimal disk I/O (PreInvocation fast-path performs 0 disk writes and 0 extra spawns)
#   - Multi-conversation ref-counting + respects fullyIdle for async background tasks
#   - Skips agy CLI sessions launched inside AgentHub (which handles sleep prevention itself),
#     while still covering Antigravity App, Antigravity IDE, and standalone terminal agy sessions
#   - Automatic kernel-level cleanup (-w HOST_PID + -t TTL) if the host process exits abnormally

EVENT="${1:-}"
TTL_SECONDS=3600
RENEW_AFTER=1800

emit_response() {
  if [ "$EVENT" = "stop" ]; then
    printf '{"decision":""}\n'
  else
    printf '{}\n'
  fi
}

# Parse stdin JSON and fetch current epoch timestamp in one native /usr/bin/jq call.
if [ ! -x /usr/bin/jq ]; then
  cat >/dev/null 2>&1
  emit_response
  exit 0
fi

PARSED=$(/usr/bin/jq -r '[
  ((.conversationId // "") | tostring | gsub("[|\r\n]"; "_")),
  (if has("fullyIdle") then (.fullyIdle | tostring) else "true" end),
  ((.terminationReason // "") | tostring | gsub("[|\r\n]"; "_")),
  (now | floor | tostring),
  (if (((.transcriptPath // "") | tostring | contains("antigravity-cli")) or ((.artifactDirectoryPath // "") | tostring | contains("antigravity-cli"))) then "1" else "0" end)
] | join("|")' 2>/dev/null)

if [ -z "$PARSED" ]; then
  emit_response
  exit 0
fi

set -f
OLD_IFS="$IFS"
IFS='|'
set -- $PARSED
IFS="$OLD_IFS"
set +f

CID="${1:-}"
FULLY_IDLE="${2:-true}"
REASON="${3:-}"
NOW="${4:-0}"
IS_CLI="${5:-0}"

case "$CID" in
  ""|"."|".."|*[!A-Za-z0-9_.-]*)
    CID="default"
    ;;
esac

case "$NOW" in
  ""|*[!0-9]*) NOW=0 ;;
esac

HOST_PID="${PPID:-0}"
case "$HOST_PID" in
  ""|*[!0-9]*) HOST_PID=0 ;;
esac

BASE_DIR="/tmp/agy-prevent-idle-sleep-$(id -u)"
HOST_DIR="$BASE_DIR/host-$HOST_PID"
ACTIVE_DIR="$HOST_DIR/active"
CAFF_FILE="$HOST_DIR/caffeinate.state"
LOCK_DIR="$HOST_DIR/lock"

is_our_caffeinate() {
  pid="$1"
  [ -n "$pid" ] || return 1
  case "$pid" in
    *[!0-9]*) return 1 ;;
  esac
  kill -0 "$pid" 2>/dev/null || return 1
  comm=$(/bin/ps -p "$pid" -o comm= 2>/dev/null)
  case "$comm" in
    *caffeinate*) return 0 ;;
    *) return 1 ;;
  esac
}

read_caff_state() {
  CAFF_PID=""
  CAFF_TS=0
  if [ -r "$CAFF_FILE" ]; then
    IFS=' ' read -r CAFF_PID CAFF_TS < "$CAFF_FILE" 2>/dev/null || true
  fi
  case "$CAFF_TS" in
    ""|*[!0-9]*) CAFF_TS=0 ;;
  esac
}

# Fast path for PreInvocation: if this conversation is already registered and caffeinate is alive
# within its renewal window, perform ZERO disk writes and ZERO extra process spawns.
if [ "$EVENT" = "pre" ] && [ -f "$ACTIVE_DIR/$CID" ] && [ -r "$CAFF_FILE" ]; then
  read_caff_state
  if [ -n "$CAFF_PID" ] && kill -0 "$CAFF_PID" 2>/dev/null \
     && [ "$NOW" -ge "$CAFF_TS" ] && [ "$CAFF_TS" -gt 0 ] \
     && [ $((NOW - CAFF_TS)) -lt "$RENEW_AFTER" ]; then
    emit_response
    exit 0
  fi
fi

# For agy CLI only, check if launched inside AgentHub (executable: AgentHub.app/.../JustSessions).
# Antigravity App skips this completely (zero overhead); standalone agy only checks on cold path.
is_inside_agenthub() {
  p="$HOST_PID"
  depth=0
  while [ "$depth" -lt 5 ] && [ "$p" -gt 1 ]; do
    line=$(/bin/ps -p "$p" -o ppid=,comm= 2>/dev/null) || return 1
    case "$line" in
      *AgentHub.app*|*JustSessions*)
        return 0
        ;;
    esac
    set -f
    set -- $line
    set +f
    next_p="${1:-}"
    case "$next_p" in
      ""|*[!0-9]*) return 1 ;;
    esac
    [ "$next_p" -eq "$p" ] && return 1
    p="$next_p"
    depth=$((depth + 1))
  done
  return 1
}

if [ "$IS_CLI" = "1" ] && is_inside_agenthub; then
  emit_response
  exit 0
fi

# Ensure per-user state directories exist.
if [ ! -d "$BASE_DIR" ]; then
  mkdir -p "$BASE_DIR" 2>/dev/null || { emit_response; exit 0; }
  chmod 700 "$BASE_DIR" 2>/dev/null || true
fi
mkdir -p "$ACTIVE_DIR" 2>/dev/null || { emit_response; exit 0; }

LOCK_HELD=0
cleanup_lock() {
  if [ "$LOCK_HELD" -eq 1 ]; then
    rmdir "$LOCK_DIR" 2>/dev/null || true
    LOCK_HELD=0
  fi
}
trap cleanup_lock EXIT INT TERM

acquire_lock() {
  i=0
  while ! mkdir "$LOCK_DIR" 2>/dev/null; do
    i=$((i + 1))
    if [ "$i" -ge 40 ]; then
      rmdir "$LOCK_DIR" 2>/dev/null || true
      mkdir "$LOCK_DIR" 2>/dev/null && break
      return 1
    fi
    /bin/sleep 0.02 2>/dev/null || /bin/sleep 1
  done
  LOCK_HELD=1
  return 0
}

start_caffeinate() {
  trap '' HUP
  if [ "$HOST_PID" -gt 1 ]; then
    /usr/bin/caffeinate -i -t "$TTL_SECONDS" -w "$HOST_PID" </dev/null >/dev/null 2>&1 &
  else
    /usr/bin/caffeinate -i -t "$TTL_SECONDS" </dev/null >/dev/null 2>&1 &
  fi
  NEW_PID=$!
  printf '%s %s\n' "$NEW_PID" "$NOW" > "$CAFF_FILE" 2>/dev/null || true
}

stop_caffeinate_pid() {
  old_pid="$1"
  if is_our_caffeinate "$old_pid"; then
    kill "$old_pid" 2>/dev/null || true
  fi
}

prune_dead_hosts() {
  for d in "$BASE_DIR"/host-*; do
    [ -d "$d" ] || continue
    [ "$d" = "$HOST_DIR" ] && continue
    other_pid="${d##*/host-}"
    case "$other_pid" in
      ""|*[!0-9]*) continue ;;
    esac
    if [ "$other_pid" -gt 1 ] && ! kill -0 "$other_pid" 2>/dev/null; then
      rm -rf "$d" 2>/dev/null || true
    fi
  done
}

if acquire_lock; then
  if [ "$EVENT" = "pre" ]; then
    [ -f "$ACTIVE_DIR/$CID" ] || : > "$ACTIVE_DIR/$CID" 2>/dev/null || true
    read_caff_state
    if ! is_our_caffeinate "$CAFF_PID"; then
      start_caffeinate
    elif [ "$NOW" -lt "$CAFF_TS" ] || [ $((NOW - CAFF_TS)) -ge "$RENEW_AFTER" ]; then
      OLD_PID="$CAFF_PID"
      start_caffeinate
      stop_caffeinate_pid "$OLD_PID"
    fi
  elif [ "$EVENT" = "stop" ]; then
    # Keep awake while async/background tasks for this turn are still running,
    # unless the user explicitly canceled the turn.
    if [ "$FULLY_IDLE" != "false" ] || [ "$REASON" = "USER_CANCELED" ]; then
      rm -f "$ACTIVE_DIR/$CID" 2>/dev/null || true
    fi

    has_active=0
    for f in "$ACTIVE_DIR"/*; do
      if [ -e "$f" ]; then
        has_active=1
        break
      fi
    done

    if [ "$has_active" -eq 0 ]; then
      read_caff_state
      stop_caffeinate_pid "$CAFF_PID"
      rm -f "$CAFF_FILE" 2>/dev/null || true
      prune_dead_hosts
    fi
  fi
  cleanup_lock
fi

emit_response
exit 0
