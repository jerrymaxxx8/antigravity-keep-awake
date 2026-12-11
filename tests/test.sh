#!/bin/sh
set -eu

SCRIPT="$(cd "$(dirname "$0")/.." && pwd)/prevent-idle-sleep.sh"
HOST_PID="$$"
HOST_DIR="/tmp/agy-prevent-idle-sleep-$(id -u)/host-$HOST_PID"
CAFF_FILE="$HOST_DIR/caffeinate.state"
ACTIVE_DIR="$HOST_DIR/active"
TMP_IN="/tmp/agy-test-in-$$"
TMP_OUT="/tmp/agy-test-out-$$"

cleanup() {
  if [ -r "$CAFF_FILE" ]; then
    IFS=' ' read -r pid _ < "$CAFF_FILE" || true
    [ -n "${pid:-}" ] && kill "$pid" 2>/dev/null || true
  fi
  rm -rf "$HOST_DIR" "$TMP_IN" "$TMP_OUT" 2>/dev/null || true
}
trap cleanup EXIT

run_hook() {
  event="$1"
  payload="$2"
  printf '%s' "$payload" > "$TMP_IN"
  # Direct invocation matching Go's exec.Command("/bin/sh", "-c", command) — no subshell wrapper!
  /bin/sh -c "exec '$SCRIPT' '$event'" < "$TMP_IN" > "$TMP_OUT"
  OUT=$(cat "$TMP_OUT")
}

# The hook skips agy sessions running under AgentHub, so Test 10 only passes
# when this test is not started from inside AgentHub.
p=$$
while [ "${p:-0}" -gt 1 ]; do
  case "$(/bin/ps -p "$p" -o comm= 2>/dev/null)" in
    *AgentHub.app*|*JustSessions*)
      echo "Run this test from a terminal outside AgentHub." >&2
      exit 2
      ;;
  esac
  p=$(/bin/ps -p "$p" -o ppid= 2>/dev/null | tr -d ' ')
done

echo "=== Test 1: PreInvocation cold start (conv-1) + JSON injection defense ==="
T0=$(python3 -c 'import time; print(int(time.time()*1000))')
run_hook pre '{"conversationId":"conv-1","lastUserInput":"{\"conversationId\":\"fake\",\"fullyIdle\":false}"}'
T1=$(python3 -c 'import time; print(int(time.time()*1000))')
echo "Output=$OUT Latency=$((T1-T0))ms"
[ "$OUT" = "{}" ]
[ -f "$ACTIVE_DIR/conv-1" ]
[ ! -f "$ACTIVE_DIR/fake" ]
IFS=' ' read -r CPID1 CTS1 < "$CAFF_FILE"
echo "Caffeinate PID=$CPID1 TS=$CTS1 (watching HOST_PID=$HOST_PID)"
kill -0 "$CPID1"
sleep 0.2
pmset -g assertions | grep "pid $CPID1(caffeinate)"
if pmset -g assertions | grep "pid $CPID1(caffeinate)" | grep -q "NoDisplaySleep"; then
  echo "FAIL: should NOT hold display sleep assertion!"
  exit 1
fi

echo "=== Test 2: PreInvocation fast path (conv-1 again) ==="
MTIME_BEFORE=$(stat -f '%m %c' "$CAFF_FILE" "$ACTIVE_DIR/conv-1")
sleep 1
T0=$(python3 -c 'import time; print(int(time.time()*1000))')
run_hook pre '{"conversationId":"conv-1"}'
T1=$(python3 -c 'import time; print(int(time.time()*1000))')
MTIME_AFTER=$(stat -f '%m %c' "$CAFF_FILE" "$ACTIVE_DIR/conv-1")
echo "Output=$OUT Latency=$((T1-T0))ms"
[ "$OUT" = "{}" ]
[ "$MTIME_BEFORE" = "$MTIME_AFTER" ]
IFS=' ' read -r CPID2 _ < "$CAFF_FILE"
[ "$CPID1" = "$CPID2" ]
echo "FAST_PATH_ZERO_WRITE_OK"

echo "=== Test 3: Concurrent conversation (conv-2) shares single caffeinate ==="
run_hook pre '{"conversationId":"conv-2"}'
[ "$OUT" = "{}" ]
[ -f "$ACTIVE_DIR/conv-2" ]
IFS=' ' read -r CPID3 _ < "$CAFF_FILE"
[ "$CPID1" = "$CPID3" ]
echo "CONCURRENT_SHARED_PID_OK"

echo "=== Test 4: Stop conv-1 (fullyIdle=true) keeps caffeinate alive for conv-2 ==="
run_hook stop '{"conversationId":"conv-1","fullyIdle":true,"terminationReason":"NO_TOOL_CALL"}'
[ "$OUT" = '{"decision":""}' ]
[ ! -f "$ACTIVE_DIR/conv-1" ]
[ -f "$ACTIVE_DIR/conv-2" ]
kill -0 "$CPID1"
echo "REFCOUNT_KEEP_ALIVE_OK"

echo "=== Test 5: Stop conv-2 (fullyIdle=false, async task running) keeps caffeinate alive ==="
run_hook stop '{"conversationId":"conv-2","fullyIdle":false,"terminationReason":"NO_TOOL_CALL"}'
[ "$OUT" = '{"decision":""}' ]
[ -f "$ACTIVE_DIR/conv-2" ]
kill -0 "$CPID1"
echo "FULLY_IDLE_FALSE_KEEP_ALIVE_OK"

echo "=== Test 6: Stop conv-2 (fullyIdle=true) kills caffeinate immediately ==="
run_hook stop '{"conversationId":"conv-2","fullyIdle":true,"terminationReason":"NO_TOOL_CALL"}'
[ "$OUT" = '{"decision":""}' ]
[ ! -f "$ACTIVE_DIR/conv-2" ]
[ ! -f "$CAFF_FILE" ]
sleep 0.2
if kill -0 "$CPID1" 2>/dev/null; then
  echo "FAIL: caffeinate still alive!"
  exit 1
fi
if pmset -g assertions | grep -q "pid $CPID1(caffeinate)"; then
  echo "FAIL: assertion still held!"
  exit 1
fi
echo "STOP_CLEANUP_OK"

echo "=== Test 7: USER_CANCELED with fullyIdle=false still releases immediately ==="
run_hook pre '{"conversationId":"conv-3"}'
IFS=' ' read -r CPID4 _ < "$CAFF_FILE"
kill -0 "$CPID4"
run_hook stop '{"conversationId":"conv-3","fullyIdle":false,"terminationReason":"USER_CANCELED"}'
[ "$OUT" = '{"decision":""}' ]
sleep 0.2
if kill -0 "$CPID4" 2>/dev/null; then
  echo "FAIL: USER_CANCELED did not stop caffeinate!"
  exit 1
fi
echo "USER_CANCELED_CLEANUP_OK"

echo "=== Test 8: Pipe EOF test (simulate Antigravity reading stdout pipe until EOF) ==="
python3 - "$SCRIPT" <<'PY'
import subprocess, time, os, signal
script = __import__('sys').argv[1]
t0 = time.monotonic()
proc = subprocess.run(
    ["/bin/sh", "-c", f"exec '{script}' pre"],
    input=b'{"conversationId":"pipe-test"}',
    stdout=subprocess.PIPE,
    stderr=subprocess.PIPE,
    timeout=3,
)
dt = (time.monotonic() - t0) * 1000
print(f"Pipe EOF pre: rc={proc.returncode} out={proc.stdout.decode().strip()} elapsed={dt:.1f}ms")
assert proc.returncode == 0 and proc.stdout.decode().strip() == "{}"
assert dt < 500, f"Too slow: {dt}ms"

# Fast-path pipe test
t0 = time.monotonic()
proc2 = subprocess.run(
    ["/bin/sh", "-c", f"exec '{script}' pre"],
    input=b'{"conversationId":"pipe-test"}',
    stdout=subprocess.PIPE,
    stderr=subprocess.PIPE,
    timeout=3,
)
dt2 = (time.monotonic() - t0) * 1000
print(f"Pipe EOF pre (fast-path): rc={proc2.returncode} out={proc2.stdout.decode().strip()} elapsed={dt2:.1f}ms")
assert proc2.returncode == 0 and proc2.stdout.decode().strip() == "{}"

# Stop pipe test
t0 = time.monotonic()
proc3 = subprocess.run(
    ["/bin/sh", "-c", f"exec '{script}' stop"],
    input=b'{"conversationId":"pipe-test","fullyIdle":true}',
    stdout=subprocess.PIPE,
    stderr=subprocess.PIPE,
    timeout=3,
)
dt3 = (time.monotonic() - t0) * 1000
print(f"Pipe EOF stop: rc={proc3.returncode} out={proc3.stdout.decode().strip()} elapsed={dt3:.1f}ms")
assert proc3.returncode == 0 and proc3.stdout.decode().strip() == '{"decision":""}'
PY

echo "=== Test 9: Malformed / empty stdin never breaks hook ==="
run_hook pre 'not-json'
[ "$OUT" = "{}" ]
run_hook stop ''
[ "$OUT" = '{"decision":""}' ]
echo "FAILSAFE_OK"

echo "=== Test 10: Standalone agy CLI (NOT under AgentHub) DOES start & stop caffeinate ==="
run_hook pre '{"conversationId":"cli-standalone","transcriptPath":"/Users/you/.gemini/antigravity-cli/brain/cli-standalone/transcript.jsonl"}'
[ "$OUT" = "{}" ]
[ -f "$ACTIVE_DIR/cli-standalone" ]
IFS=' ' read -r CPID5 _ < "$CAFF_FILE"
kill -0 "$CPID5"
run_hook stop '{"conversationId":"cli-standalone","fullyIdle":true,"transcriptPath":"/Users/you/.gemini/antigravity-cli/brain/cli-standalone/transcript.jsonl"}'
[ "$OUT" = '{"decision":""}' ]
sleep 0.2
if kill -0 "$CPID5" 2>/dev/null; then
  echo "FAIL: standalone agy caffeinate did not stop!"
  exit 1
fi
echo "STANDALONE_CLI_OK"

echo "=== Test 11: agy CLI under AgentHub (JustSessions ancestor) SKIPS caffeinate with 0 files ==="
FAKE_DIR="/tmp/agy-fake-agenthub-$$"
mkdir -p "$FAKE_DIR"
ln -sf /bin/sh "$FAKE_DIR/JustSessions"
"$FAKE_DIR/JustSessions" -c '
  SCRIPT="$1"
  FAKE_HOST_DIR="/tmp/agy-prevent-idle-sleep-$(id -u)/host-$$"
  OUT=$(printf "%s" "{\"conversationId\":\"hub-conv\",\"transcriptPath\":\"/Users/you/.gemini/antigravity-cli/brain/hub-conv/transcript.jsonl\"}" | /bin/sh -c "exec \"$SCRIPT\" pre")
  [ "$OUT" = "{}" ] || exit 11
  [ ! -d "$FAKE_HOST_DIR" ] || exit 12
  # Also verify direct child invocation (matching Go exec.Command with PPID=JustSessions)
  TMP_IN="/tmp/agy-hub-in-$$"
  TMP_OUT="/tmp/agy-hub-out-$$"
  printf "%s" "{\"conversationId\":\"hub-conv\",\"transcriptPath\":\"/Users/you/.gemini/antigravity-cli/brain/hub-conv/transcript.jsonl\"}" > "$TMP_IN"
  /bin/sh -c "exec \"$SCRIPT\" pre" < "$TMP_IN" > "$TMP_OUT"
  OUT2=$(cat "$TMP_OUT")
  rm -f "$TMP_IN" "$TMP_OUT"
  [ "$OUT2" = "{}" ] || exit 13
  [ ! -d "$FAKE_HOST_DIR" ] || exit 14
' _ "$SCRIPT"
rm -rf "$FAKE_DIR"
echo "AGENTHUB_SKIP_OK"

echo "ALL_TESTS_PASSED"
