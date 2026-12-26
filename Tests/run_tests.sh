#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BIN="${VDISPLAY_BIN:-$ROOT_DIR/build/vdisplay}"
CI_MODE=false
if [[ "${1:-}" == "--ci" ]]; then
  CI_MODE=true
fi

if [[ ! -x "$BIN" ]]; then
  echo "FAIL: binary not found or not executable at $BIN (run 'make build' first)" >&2
  exit 1
fi

PASS=0
FAIL=0

pass() {
  PASS=$((PASS + 1))
  echo "PASS: $1"
}

fail() {
  FAIL=$((FAIL + 1))
  echo "FAIL: $1" >&2
}

expect_exit() {
  local expected="$1"
  local desc="$2"
  shift 2
  set +e
  local out
  out="$("$@" 2>&1)"
  local rc=$?
  set -e
  if [[ "$rc" -eq "$expected" ]]; then
    pass "$desc"
  else
    fail "$desc (expected exit $expected, got $rc; output: $out)"
  fi
}

echo "=== Running MacVDisplay regression tests (CI_MODE=$CI_MODE, BIN=$BIN) ==="

# 1. Version & Help
expect_exit 0 "--version exits 0" "$BIN" --version
expect_exit 0 "--help exits 0" "$BIN" --help

# 2. Strict CLI argument validation
expect_exit 2 "reject unknown command" "$BIN" unknown-cmd
expect_exit 2 "reject extra arg on --version" "$BIN" --version extra
expect_exit 2 "reject unknown flag on status" "$BIN" status --bogus
expect_exit 2 "reject extra arg on off" "$BIN" off extra
expect_exit 2 "reject extra arg on wake" "$BIN" wake extra
expect_exit 2 "reject unknown flag on logs" "$BIN" logs --bogus
expect_exit 2 "reject invalid --lines on logs" "$BIN" logs --lines 0
expect_exit 2 "reject --name consuming flag" "$BIN" on --name --hidpi
expect_exit 2 "reject whitespace-only --name" "$BIN" on --name "   "
expect_exit 2 "reject --detached without --foreground" "$BIN" on --detached
expect_exit 2 "reject --foreground on autostart on" "$BIN" autostart on --foreground
expect_exit 2 "reject --restart on autostart on" "$BIN" autostart on --restart
expect_exit 2 "reject --match-builtin with --width" "$BIN" on --match-builtin --width 1920
expect_exit 2 "reject --match-builtin with --height" "$BIN" on --match-builtin --height 1080
expect_exit 2 "reject HiDPI backing exceeding 7680x4320" "$BIN" on --width 7680 --height 4320 --hidpi
expect_exit 2 "reject --width out of bounds" "$BIN" on --width 100
expect_exit 2 "reject --refresh out of bounds" "$BIN" on --refresh 5

# 3. Status JSON schema validity
STATUS_JSON="$("$BIN" status --json)"
if python3 -c "
import json, sys
d = json.loads(sys.stdin.read())
for k in ['running', 'standby', 'screenLocked', 'onlineDisplays', 'activeDisplays', 'autostartEnabled']:
    assert k in d, f'missing key {k}'
" <<< "$STATUS_JSON"; then
  pass "status --json outputs valid schema"
else
  fail "status --json schema invalid"
fi

if [[ "$CI_MODE" == "true" ]]; then
  echo "=== CI mode complete: PASS=$PASS FAIL=$FAIL ==="
  [[ "$FAIL" -eq 0 ]]
  exit $?
fi

# --- Full live macOS GUI / CoreGraphics test suite ---
STATE_FILE="$HOME/.config/MacVDisplay/state.json"

# Save whether autostart was previously enabled so we leave system clean
WAS_AUTOSTART=false
SAVED_PLIST=""
PLIST_PATH="$HOME/Library/LaunchAgents/com.rinceyuan.MacVDisplay.plist"
if [[ -f "$PLIST_PATH" ]]; then
  WAS_AUTOSTART=true
  SAVED_PLIST="$(cat "$PLIST_PATH")"
fi

cleanup() {
  "$BIN" autostart off >/dev/null 2>&1 || true
  "$BIN" off >/dev/null 2>&1 || true
  if [[ "$WAS_AUTOSTART" == "true" && -n "$SAVED_PLIST" ]]; then
    printf '%s\n' "$SAVED_PLIST" > "$PLIST_PATH"
    launchctl bootstrap "gui/$(id -u)" "$PLIST_PATH" >/dev/null 2>&1 || true
  fi
}
trap cleanup EXIT

"$BIN" autostart off >/dev/null 2>&1 || true
"$BIN" off >/dev/null 2>&1 || true

# 4. Basic on / status / wake / logs / off
"$BIN" on --width 1920 --height 1080 >/dev/null
if "$BIN" status --json | python3 -c "import json,sys; d=json.load(sys.stdin); assert d['running'] and d['daemon']['config']['width']==1920"; then
  pass "vdisplay on + status --json"
else
  fail "vdisplay on + status --json"
fi
expect_exit 0 "vdisplay wake" "$BIN" wake
expect_exit 0 "vdisplay logs -n 5" "$BIN" logs -n 5

# 5. SIGHUP survival
PID="$(python3 -c "import json; print(json.load(open('$STATE_FILE'))['pid'])")"
kill -HUP "$PID"
sleep 0.5
if kill -0 "$PID" 2>/dev/null; then
  pass "daemon survives SIGHUP"
else
  fail "daemon died on SIGHUP"
fi

# 6. Duplicate --foreground blocked by daemon.lock
expect_exit 1 "duplicate --foreground blocked by daemon.lock" "$BIN" on --foreground

# 7. vdisplay restart preserves config and accepts overrides
"$BIN" restart --name "Restarted Display" >/dev/null
if "$BIN" status --json | python3 -c "import json,sys; d=json.load(sys.stdin); assert d['running'] and d['daemon']['config']['width']==1920 and d['daemon']['config']['name']=='Restarted Display'"; then
  pass "vdisplay restart preserves width and applies --name override"
else
  fail "vdisplay restart config check"
fi

# 8. HiDPI exact logical + 2x backing pixel verification
"$BIN" restart --width 1440 --height 900 --refresh 30 --hidpi >/dev/null
if "$BIN" status --json | python3 -c "
import json, sys
d = json.load(sys.stdin)
vid = d['daemon']['displayID']
match = [x for x in d['activeDisplays'] if x['id'] == vid]
assert match and match[0]['width'] == 1440 and match[0]['height'] == 900
assert match[0]['pixelWidth'] == 2880 and match[0]['pixelHeight'] == 1800
"; then
  pass "HiDPI 1440x900@30Hz activates 2880x1800 backing pixels"
else
  fail "HiDPI 1440x900@30Hz backing pixel verification"
fi

# 9. --clamshell-only & --match-builtin
"$BIN" on --match-builtin --clamshell-only --no-hidpi --restart >/dev/null
if "$BIN" status --json | python3 -c "
import json, sys
d = json.load(sys.stdin)
assert d['running'] and d['daemon']['config']['clamshellOnly'] is True
assert d['daemon']['config']['width'] >= 320 and d['daemon']['config']['height'] >= 200
"; then
  pass "--match-builtin + --clamshell-only"
else
  fail "--match-builtin + --clamshell-only"
fi
"$BIN" off >/dev/null

# 10. 3x concurrent vdisplay on -> exactly 1 daemon, 0 orphans after off
("$BIN" on >/dev/null & "$BIN" on >/dev/null & "$BIN" on >/dev/null & wait)
COUNT="$(pgrep -x "$(basename "$BIN")" | wc -l | tr -d ' ')"
if [[ "$COUNT" -eq 1 ]]; then
  pass "3x concurrent vdisplay on starts exactly 1 daemon"
else
  fail "3x concurrent vdisplay on started $COUNT daemons"
fi

# 11. Deleted & corrupted state.json recovery via daemon.lock
rm -f "$STATE_FILE"
if "$BIN" status --json | python3 -c "import json,sys; assert json.load(sys.stdin)['running'] is True"; then
  pass "status detects running daemon when state.json deleted"
else
  fail "status missed running daemon after state.json deletion"
fi
"$BIN" off >/dev/null
if ! pgrep -x "$(basename "$BIN")" >/dev/null 2>&1; then
  pass "vdisplay off recovers and stops daemon via daemon.lock"
else
  fail "vdisplay off left daemon running after state.json deletion"
fi

echo "{corrupt" > "$STATE_FILE"
"$BIN" off >/dev/null
if [[ ! -f "$STATE_FILE" ]]; then
  pass "vdisplay off cleans up corrupt state.json when stopped"
else
  fail "corrupt state.json not cleaned up"
fi

# 12. PID reuse protection
python3 -c "import json; json.dump({'pid':1,'displayID':999,'config':{'width':1920,'height':1080,'refreshRate':60,'hiDPI':False,'name':'Fake','clamshellOnly':False},'startedAt':'2026-01-01T00:00:00Z'}, open('$STATE_FILE','w'))"
if "$BIN" status --json | python3 -c "import json,sys; assert json.load(sys.stdin)['running'] is False"; then
  pass "PID reuse protection ignores unrelated PID 1"
else
  fail "PID reuse protection falsely reported PID 1 running"
fi
"$BIN" off >/dev/null

# 13. LaunchAgent autostart on -> off (no respawn) -> autostart off
"$BIN" autostart on --match-builtin --clamshell-only >/dev/null
"$BIN" off >/dev/null
sleep 1.5
if "$BIN" status --json | python3 -c "import json,sys; d=json.load(sys.stdin); assert d['running'] is False and d['autostartEnabled'] is True"; then
  pass "autostart on + vdisplay off does not respawn"
else
  fail "autostart respawned after vdisplay off"
fi
"$BIN" autostart off >/dev/null

echo "=== All tests finished: PASS=$PASS FAIL=$FAIL ==="
[[ "$FAIL" -eq 0 ]]
