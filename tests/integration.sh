#!/bin/bash
# Host integration test for the new speedup.xunlei.com client.
#
# Requires: bash, python3, curl (used by the client transport) and a host
# ucode binary with the standard fs/digest modules. Override UCODE=... if it
# is not at the default path. The test talks only to a local mock server.
set -euo pipefail

ROOT="$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)"
UCODE="${UCODE:-/opt/ucode-src/build-host/ucode}"
if [ ! -x "$UCODE" ]; then
	UCODE="$(command -v ucode || true)"
fi
if [ -z "$UCODE" ] || [ ! -x "$UCODE" ]; then
	echo "SKIP: ucode host binary not found (set UCODE=/path/to/ucode)" >&2
	exit 77
fi

UCODE="$(CDPATH= cd -- "$(dirname "$UCODE")" && pwd)/$(basename "$UCODE")"
HOSTMOD="$(dirname "$UCODE")"
MODS="$ROOT/files/ucode/xlnetacc"
STUBS="$ROOT/tests/stubs"
CLI="$ROOT/files/ucode/xlnetacc/cli.uc"

TMP="$(mktemp -d /tmp/xlnetacc-it.XXXXXX)"
PORT="$(python3 - <<'PY'
import socket
s = socket.socket()
s.bind(("127.0.0.1", 0))
print(s.getsockname()[1])
s.close()
PY
)"
MOCK_LOG="$TMP/mock.json"
MOCK_PID=""
DAEMON_PID=""

cleanup() {
	set +e
	if [ -n "$DAEMON_PID" ] && kill -0 "$DAEMON_PID" 2>/dev/null; then
		kill -TERM "$DAEMON_PID" 2>/dev/null
		for _ in $(seq 1 40); do
			kill -0 "$DAEMON_PID" 2>/dev/null || break
			sleep 0.25
		done
		kill -KILL "$DAEMON_PID" 2>/dev/null
	fi
	if [ -n "$MOCK_PID" ] && kill -0 "$MOCK_PID" 2>/dev/null; then
		kill -TERM "$MOCK_PID" 2>/dev/null
		wait "$MOCK_PID" 2>/dev/null
	fi
	if [ "${KEEP_TMP:-0}" = 1 ]; then
		echo "test temp kept at $TMP"
	else
		rm -rf "$TMP"
	fi
}
trap cleanup EXIT

export XLNETACC_TEST_CONFIG="$TMP/config.json"
export XLNETACC_TEST_WAN_IP="127.0.0.1"
export XLNETACC_RUNTIME_DIR="$TMP/run"
export XLNETACC_SESSION_FILE="$TMP/session.json"
export XLNETACC_LOG_FILE="$TMP/xlnetacc.log"
export XLNETACC_XLUSER_BASE="http://127.0.0.1:$PORT"
export XLNETACC_SPEEDUP_BASE="http://127.0.0.1:$PORT"
export XLNETACC_TEST_UBUS_TRACK="$TMP/ubus-connections.log"

python3 - "$TMP/config.json" <<'PY'
import json, sys
json.dump({"xlnetacc": {"general": {
    "enabled": "1", "account": "test@example.com", "password": "test-password",
    "network": "wan", "keepalive": "1", "timeout": "5", "logging": "1", "verbose": "1"
}}}, open(sys.argv[1], "w"))
PY
chmod 600 "$XLNETACC_TEST_CONFIG"

python3 "$ROOT/tests/mock_xunlei.py" --port "$PORT" --log "$MOCK_LOG" >"$TMP/mock.out" 2>"$TMP/mock.err" &
MOCK_PID=$!

for _ in $(seq 1 50); do
	if python3 - "$PORT" <<'PY'
import socket, sys
s = socket.socket(); s.settimeout(0.2)
try:
    s.connect(("127.0.0.1", int(sys.argv[1])))
except OSError:
    sys.exit(1)
finally:
    s.close()
PY
	then break; fi
	sleep 0.1
done
if ! kill -0 "$MOCK_PID" 2>/dev/null; then
	echo "mock server failed to start" >&2
	cat "$TMP/mock.err" >&2 || true
	exit 1
fi

run_cli() {
	"$UCODE" -L "$MODS" -L "$STUBS" -L "$HOSTMOD" "$CLI" "$@"
}

echo "[1/6] CLI login (risk -> captcha init -> signin -> PKCE authorize -> token exchange)"
if ! run_cli login >"$TMP/login.json"; then
	echo "login failed:" >&2
	cat "$TMP/login.json" >&2
	exit 1
fi
sleep 0.8

python3 - "$TMP/login.json" "$TMP/session.json" "$MOCK_LOG" <<'PY'
import json, os, re, stat, sys
out = json.load(open(sys.argv[1]))
assert out.get("ok") is True, out
assert out.get("is_vip") is True, out
assert out.get("same_lan") is True, out
assert out.get("bound_lan") == "ad****1186", out
assert out.get("user_id") == "239266870", out
assert "password" not in json.dumps(out).lower(), "login output must not contain secrets"
p = sys.argv[2]
st = os.stat(p)
assert stat.S_IMODE(st.st_mode) == 0o600, oct(st.st_mode & 0o777)
raw = open(p).read()
assert "test-password" not in raw, "plaintext password must not be saved in session"
sess = json.loads(raw)
assert re.fullmatch(r"wdi10\.[0-9a-f]{64}", sess["deviceid"]), sess["deviceid"]
assert sess["xluser"]["access_token"] and sess["xluser"]["refresh_token"]
assert sess["speedup"]["access_token"] and sess["speedup"]["user_id"] == "239266870"
assert sess["xluser"]["expires_at"] > sess["created_at"]
log = json.load(open(sys.argv[3]))
paths = [r["path"] for r in log["requests"]]
for required in ["/risk", "/v1/shield/captcha/init", "/v1/auth/signin", "/v1/user/authorize", "/v1/auth/token"]:
    assert required in paths, (required, paths)
auth = [r for r in log["requests"] if r["path"].startswith("/v2/") or r["path"] in ("/v1/user_query", "/v1/open", "/v1/close")]
assert auth, "no speedup requests recorded"
for r in auth:
    assert r["authorization"] and r["authorization"].startswith("sp-access-"), r
    assert not r["authorization"].startswith("Bearer "), "speedup uses raw token"
    assert r["x_device_id"] and len(r["x_device_id"]) == 32, r["x_device_id"]
    assert r["query"].get("user_id") == ["239266870"], r["query"]
print("  login/session/API wire checks passed")
PY

echo "[2/6] daemon opens speed-up and reports active state"
"$UCODE" -L "$MODS" -L "$STUBS" -L "$HOSTMOD" "$CLI" daemon >"$TMP/daemon.out" 2>"$TMP/daemon.err" &
DAEMON_PID=$!

ACTIVE=0
for _ in $(seq 1 50); do
	sleep 0.4
	if ! kill -0 "$DAEMON_PID" 2>/dev/null; then break; fi
	run_cli status >"$TMP/status.json" || true
	STATE_NOW="$(python3 -c 'import json; d=json.load(open("'"$TMP"'/status.json")); print((d.get("speedup") or {}).get("state",""))')"
	if [ "$STATE_NOW" = "active" ]; then ACTIVE=1; break; fi
done
if [ "$ACTIVE" != 1 ]; then
	echo "daemon did not become active" >&2
	cat "$TMP/status.json" 2>/dev/null || true
	cat "$TMP/xlnetacc.log" 2>/dev/null || true
	cat "$TMP/daemon.err" 2>/dev/null || true
	exit 1
fi
sleep 0.8
python3 - "$TMP/status.json" "$TMP/xlnetacc.log" "$MOCK_LOG" <<'PY'
import json, sys
st = json.load(open(sys.argv[1]))
assert st.get("running") is True, st
assert st.get("phase") == "active", st
sp = st["speedup"]
assert sp["state"] == "active" and sp["basic_down"] == 100 and sp["target_down"] == 500, sp
assert st["login"]["state"] == "online", st["login"]
assert st["vip"]["is_vip"] is True and st["vip"]["same_lan"] is True, st["vip"]
assert st.get("last_error") == "", st.get("last_error")
logtext = open(sys.argv[2]).read()
assert "提速成功" in logtext, logtext
log = json.load(open(sys.argv[3]))
assert log["active"] is True and log["open_count"] == 1, (log["active"], log["open_count"])
assert log["close_count"] == 0, log["close_count"]
print("  active state and lease open checks passed")
PY

echo "[3/6] SIGTERM gracefully closes speed-up and marks the daemon stopped"
kill -TERM "$DAEMON_PID"
EXIT_CODE=0
for _ in $(seq 1 80); do
	kill -0 "$DAEMON_PID" 2>/dev/null || break
	sleep 0.25
done
if kill -0 "$DAEMON_PID" 2>/dev/null; then
	echo "daemon ignored SIGTERM" >&2
	exit 1
fi
wait "$DAEMON_PID" || EXIT_CODE=$?
DAEMON_PID=""
[ "$EXIT_CODE" = 0 ] || { echo "daemon exit code $EXIT_CODE" >&2; exit 1; }
sleep 0.8
run_cli status >"$TMP/status.json"
python3 - "$TMP/status.json" "$MOCK_LOG" "$TMP/xlnetacc.log" <<'PY'
import json, sys
st = json.load(open(sys.argv[1]))
assert st.get("running") is False, st
assert st.get("phase") == "stopped", st
assert st["speedup"]["state"] == "inactive", st["speedup"]
assert st.get("last_error") == "", st.get("last_error")
log = json.load(open(sys.argv[2]))
assert log["active"] is False and log["close_count"] >= 1, (log["active"], log["close_count"])
assert "服务已停止" in open(sys.argv[3]).read()
print("  graceful shutdown / remote close checks passed")
PY

echo "[4/6] second daemon run reuses the saved session and re-opens the lease"
python3 - "$TMP/session.json" <<'PY'
import json, sys, time
p = sys.argv[1]
d = json.load(open(p))
d["xluser"]["expires_at"] = int(time.time()) - 10
d["speedup"]["expires_at"] = int(time.time()) - 10
json.dump(d, open(p, "w"))
PY
BEFORE_SIGNIN="$(python3 -c 'import json; d=json.load(open("'"$MOCK_LOG"'")); print(sum(1 for r in d["requests"] if r["path"]=="/v1/auth/signin"))')"
BEFORE_OPEN="$(python3 -c 'import json; d=json.load(open("'"$MOCK_LOG"'")); print(d["open_count"])')"
"$UCODE" -L "$MODS" -L "$STUBS" -L "$HOSTMOD" "$CLI" daemon >"$TMP/daemon2.out" 2>"$TMP/daemon2.err" &
DAEMON_PID=$!
ACTIVE=0
for _ in $(seq 1 50); do
	sleep 0.4
	if ! kill -0 "$DAEMON_PID" 2>/dev/null; then break; fi
	run_cli status >"$TMP/status.json" || true
	STATE_NOW="$(python3 -c 'import json; d=json.load(open("'"$TMP"'/status.json")); print((d.get("speedup") or {}).get("state",""))')"
	if [ "$STATE_NOW" = "active" ]; then ACTIVE=1; break; fi
done
if [ "$ACTIVE" != 1 ]; then
	echo "second daemon did not become active" >&2
	cat "$TMP/status.json" 2>/dev/null || true
	cat "$TMP/xlnetacc.log" 2>/dev/null || true
	cat "$TMP/daemon2.err" 2>/dev/null || true
	exit 1
fi
sleep 0.8
python3 - "$MOCK_LOG" "$BEFORE_SIGNIN" "$BEFORE_OPEN" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
before_signin, before_open = int(sys.argv[2]), int(sys.argv[3])
after_signin = sum(1 for r in d["requests"] if r["path"] == "/v1/auth/signin")
refresh_grants = [r for r in d["requests"] if r["path"] == "/v1/auth/token" and isinstance(r.get("body"), dict) and r["body"].get("grant_type") == "refresh_token"]
assert after_signin == before_signin, (before_signin, after_signin)
assert refresh_grants, "expected an xluser refresh_token grant"
assert d["open_count"] == before_open + 1, (before_open, d["open_count"])
assert d["active"] is True
print("  token refresh + session reuse checks passed (no new password sign-in)")
PY
kill -TERM "$DAEMON_PID"
for _ in $(seq 1 80); do
	kill -0 "$DAEMON_PID" 2>/dev/null || break
	sleep 0.25
done
wait "$DAEMON_PID" || true
DAEMON_PID=""
sleep 0.8

echo "[5/6] logout clears the session and leaves the lease closed"
run_cli logout >"$TMP/logout.json"
sleep 0.8
python3 - "$TMP/logout.json" "$TMP/session.json" "$MOCK_LOG" <<'PY'
import json, os, sys
out = json.load(open(sys.argv[1]))
assert out.get("ok") is True and out.get("session_cleared") is True, out
assert not os.path.exists(sys.argv[2]), "session file should be removed"
log = json.load(open(sys.argv[3]))
assert log["active"] is False and log["close_count"] >= 2, (log["active"], log["close_count"])
print("  logout checks passed")
PY

echo "[6/6] wrong password returns a useful error and non-zero exit code"
python3 - "$XLNETACC_TEST_CONFIG" <<'PY'
import json, sys
p = sys.argv[1]
d = json.load(open(p))
d["xlnetacc"]["general"]["password"] = "definitely-wrong"
json.dump(d, open(p, "w"))
PY
set +e
run_cli login >"$TMP/badlogin.json"
BAD_RC=$?
set -e
if [ "$BAD_RC" = 0 ]; then
	echo "wrong password unexpectedly succeeded" >&2
	exit 1
fi
python3 - "$TMP/badlogin.json" <<'PY'
import json, sys
out = json.load(open(sys.argv[1]))
assert out.get("ok") is False, out
assert "账号或密码错误" in out.get("error", ""), out
print("  error handling checks passed")
PY

# Regression check for the ubus connection leak fixed in v2.0.1: every
# connect() issued by the CLI/daemon must be paired with disconnect().
python3 - "$XLNETACC_TEST_UBUS_TRACK" <<'PY'
import sys
events = open(sys.argv[1]).read().split()
opened = events.count("open")
closed = events.count("close")
assert opened > 0, "expected ubus connections to be exercised"
assert opened == closed, f"ubus connection leak: {opened} opened, {closed} closed"
print(f"  ubus connection balance OK ({opened} opened / {closed} closed)")
PY

echo "ALL INTEGRATION TESTS PASSED"
