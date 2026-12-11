#!/bin/sh
# Remove the keep-awake hook: drop its hooks.json entry (backed up first),
# release any caffeinate it started, and delete the installed script.
set -eu

CONFIG_DIR="${AGY_CONFIG_DIR:-$HOME/.gemini/config}"
DEST="$CONFIG_DIR/scripts/prevent-idle-sleep.sh"
HOOKS="$CONFIG_DIR/hooks.json"
STATE_DIR="/tmp/agy-prevent-idle-sleep-$(id -u)"
STAMP=$(date +%Y%m%d-%H%M%S)-$$

[ -x /usr/bin/jq ] || { echo "error: /usr/bin/jq not found" >&2; exit 1; }

if [ -f "$HOOKS" ] && /usr/bin/jq -e 'has("prevent-idle-sleep")' "$HOOKS" >/dev/null 2>&1; then
  cp -p "$HOOKS" "$HOOKS.bak-$STAMP"
  TMP="$HOOKS.tmp-$$"
  /usr/bin/jq 'del(.["prevent-idle-sleep"])' "$HOOKS" > "$TMP"
  mv "$TMP" "$HOOKS"
  echo "hooks.json: removed the prevent-idle-sleep hook (backup: $HOOKS.bak-$STAMP)"
else
  echo "hooks.json: no prevent-idle-sleep hook found"
fi

# Stop only the caffeinate processes this hook recorded.
for f in "$STATE_DIR"/host-*/caffeinate.state; do
  [ -r "$f" ] || continue
  read -r pid _ < "$f" || continue
  case "$pid" in ""|*[!0-9]*) continue ;; esac
  case "$(/bin/ps -p "$pid" -o comm= 2>/dev/null)" in
    *caffeinate*) kill "$pid" 2>/dev/null && echo "caffeinate: stopped pid $pid" ;;
  esac
done
rm -rf "$STATE_DIR"

if [ -f "$DEST" ]; then
  rm -f "$DEST"
  echo "script:     removed $DEST"
fi
echo "Done."
