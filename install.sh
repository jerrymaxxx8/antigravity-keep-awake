#!/bin/sh
# Install the keep-awake hook for Antigravity.
# Copies prevent-idle-sleep.sh into the Antigravity config folder and adds a
# "prevent-idle-sleep" entry to hooks.json, leaving every other hook as it is.
# Running it again updates the script; files it changes are backed up first.
set -eu

CONFIG_DIR="${AGY_CONFIG_DIR:-$HOME/.gemini/config}"
SRC="$(cd "$(dirname "$0")" && pwd)/prevent-idle-sleep.sh"
DEST="$CONFIG_DIR/scripts/prevent-idle-sleep.sh"
HOOKS="$CONFIG_DIR/hooks.json"
STAMP=$(date +%Y%m%d-%H%M%S)-$$

[ -x /usr/bin/jq ] || { echo "error: /usr/bin/jq not found (it ships with recent macOS)" >&2; exit 1; }
[ -f "$SRC" ] || { echo "error: $SRC not found" >&2; exit 1; }
if [ -f "$HOOKS" ] && ! /usr/bin/jq -e 'type == "object"' "$HOOKS" >/dev/null 2>&1; then
  echo "error: $HOOKS is not a JSON object; fix it first, nothing was changed" >&2
  exit 1
fi

mkdir -p "$CONFIG_DIR/scripts"
if [ -f "$DEST" ] && cmp -s "$SRC" "$DEST"; then
  echo "script:     already up to date ($DEST)"
else
  if [ -f "$DEST" ]; then
    cp -p "$DEST" "$DEST.bak-$STAMP"
    echo "backup:     $DEST.bak-$STAMP"
  fi
  cp "$SRC" "$DEST"
  chmod 755 "$DEST"
  echo "script:     installed $DEST"
fi

# Quote the path only if it needs it, so the command stays readable.
case "$DEST" in
  *[!A-Za-z0-9/._-]*) CMD_PATH="'$DEST'" ;;
  *) CMD_PATH="$DEST" ;;
esac

ENTRY=$(/usr/bin/jq -n --arg p "$CMD_PATH" '{
  PreInvocation: [{type: "command", command: ("exec " + $p + " pre"), timeout: 5}],
  Stop:          [{type: "command", command: ("exec " + $p + " stop"), timeout: 5}]
}')

if [ -f "$HOOKS" ]; then
  CURRENT=$(/usr/bin/jq -c '.["prevent-idle-sleep"] // empty' "$HOOKS")
  if [ "$CURRENT" = "$(printf '%s' "$ENTRY" | /usr/bin/jq -c .)" ]; then
    echo "hooks.json: already configured ($HOOKS)"
    exit 0
  fi
  cp -p "$HOOKS" "$HOOKS.bak-$STAMP"
  echo "backup:     $HOOKS.bak-$STAMP"
  TMP="$HOOKS.tmp-$$"
  /usr/bin/jq --argjson e "$ENTRY" '.["prevent-idle-sleep"] = $e' "$HOOKS" > "$TMP"
  mv "$TMP" "$HOOKS"
else
  printf '%s' "$ENTRY" | /usr/bin/jq '{"prevent-idle-sleep": .}' > "$HOOKS"
fi
echo "hooks.json: added the prevent-idle-sleep hook ($HOOKS)"
echo "Done. New Antigravity conversations use it; restart Antigravity if a session is already open."
