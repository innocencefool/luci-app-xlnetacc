#!/usr/bin/env python3
"""Local mock of the 2026 Xunlei/xluser and speedup.xunlei.com APIs.

Used by the host integration tests. It intentionally accepts only the raw
speedup Authorization token (as the official page does), validates PKCE and
requires user_id query parameters for speedup endpoints.

Usage: python3 tests/mock_xunlei.py --port 18081 --log /tmp/xunlei-requests.json
"""
import argparse
import base64
import hashlib
import json
import os
import secrets
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

XLUSER_CLIENT_ID = "XW5SkOhLDjnOZP7J"
SPEEDUP_CLIENT_ID = "ZN3CT_2NLl6a5Q7n"
REDIRECT_URI = "https://vip.xunlei.com/pages/2023/broadband-speed/m/"


class State:
    def __init__(self):
        self.lock = threading.Lock()
        self.reset()

    def reset(self):
        self.device_id = None
        self.captcha_tokens = set()
        self.xl_access = {}
        self.xl_refresh = {}
        self.refresh_counter = 0
        self.auth_codes = {}
        self.speed_tokens = {}
        self.speed_token_counter = 0
        self.active = False
        self.open_count = 0
        self.close_count = 0
        self.lease_end = None
        self.requests = []
        self.user_id = "239266870"
        self.device_short = None

    def log(self, entry):
        with self.lock:
            self.requests.append(entry)


STATE = State()


def b64url_sha256(value):
    return base64.urlsafe_b64encode(hashlib.sha256(value.encode()).digest()).rstrip(b"=").decode()


def now_ms():
    return int(time.time() * 1000)


class Handler(BaseHTTPRequestHandler):
    server_version = "MockXunlei/1.0"
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):
        # Keep test output quiet; request entries are stored in STATE.requests.
        return

    def _read_json(self):
        length = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(length) if length else b""
        try:
            return json.loads(raw.decode("utf-8")) if raw else None
        except Exception:
            return None

    def _send(self, status, body, content_type="application/json"):
        if isinstance(body, (dict, list)):
            data = json.dumps(body, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
        elif isinstance(body, str):
            data = body.encode("utf-8")
        else:
            data = body or b""
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def _record(self, body=None):
        parsed = urlparse(self.path)
        STATE.log({
            "method": self.command,
            "path": parsed.path,
            "query": parse_qs(parsed.query),
            "authorization": self.headers.get("Authorization"),
            "x_device_id": self.headers.get("X-Device-Id"),
            "x_captcha_token": bool(self.headers.get("x-captcha-token")),
            "content_type": self.headers.get("Content-Type"),
            "body": body,
        })

    def _speedup_auth(self):
        token = self.headers.get("Authorization") or ""
        with STATE.lock:
            return token in STATE.speed_tokens

    def _check_device_header(self):
        with STATE.lock:
            return bool(STATE.device_short) and self.headers.get("X-Device-Id") == STATE.device_short

    def _speedup_response(self, ret, msg, data=None, error_code=""):
        payload = {"ret": ret, "msg": msg, "error_code": error_code, "trace": "mock-trace"}
        if data is not None:
            payload["data"] = data
        return payload

    def _status_data(self):
        with STATE.lock:
            active = STATE.active
            lease_end = STATE.lease_end
            user_id = STATE.user_id
        return {
            "user_id": user_id,
            "vas_id": 14,
            "is_vip": True,
            "is_exp": False,
            "lan": "sh::ad80391186",
            "ip_addr": "127.0.0.1:12345",
            "region": "sh",
            "isp": "ct",
            "is_speedup": active,
            "current_time": time.strftime("%Y-%m-%dT%H:%M:%S+08:00"),
            "speed_data": {
                "app_id": "down_91",
                "isp": "ct",
                "region_code": "sh",
                "speed": 0,
                "ip_addr": "127.0.0.1:12345",
                "basic_rate_down": 100,
                "basic_rate_up": 20,
                "target_rate_down": 500 if active else 500,
                "target_rate_up": 20,
            },
            "speed_open": False,
        }

    # -- xluser endpoints -------------------------------------------------

    def _handle_risk(self, parsed, body):
        cmd = parse_qs(parsed.query).get("cmd", [""])[0]

        if cmd == "algorithm":
            salt = "a12247ffc2d9"
            js = (
                "function xl_al(xl){/* mock md5 salt helper */ var xa=\"%s\",xc=xa+xl;"
                "return xc; }" % salt
            )
            self._send(200, js, "application/javascript; charset=utf-8")
            return

        if cmd == "report":
            raw = (body or {}).get("xl_fp_raw", "")
            valid = (
                isinstance(body, dict)
                and isinstance(raw, str)
                and len(raw) == 32
                and body.get("xl_fp") == hashlib.md5(raw.encode()).hexdigest()
                and body.get("version") == 2
                and body.get("xl_fp_sign") == hashlib.md5(("a12247ffc2d9" + raw).encode()).hexdigest()
            )
            if not valid:
                self._send(400, {"error": "bad fingerprint"})
                return
            with STATE.lock:
                STATE.device_id = "wdi10." + secrets.token_hex(32)
                STATE.device_short = STATE.device_id[6:38]
                device = STATE.device_id
            self._send(200, {"deviceid": device})
            return

        self._send(404, {"error": "unknown risk command"})

    def _handle_captcha_init(self, body):
        if not body or body.get("client_id") != XLUSER_CLIENT_ID or body.get("action") != "POST:/v1/auth/signin":
            self._send(400, {"error": "bad captcha init"})
            return
        with STATE.lock:
            if not STATE.device_short or body.get("device_id") != STATE.device_short:
                self._send(400, {"error": "bad device"})
                return
            token = "ck0." + secrets.token_urlsafe(32)
            STATE.captcha_tokens.add(token)
        self._send(200, {"captcha_token": token, "expires_in": 300})

    def _handle_signin(self, body):
        token = self.headers.get("x-captcha-token") or ""
        with STATE.lock:
            captcha_ok = token in STATE.captcha_tokens
        if not captcha_ok:
            self._send(400, {
                "error": "captcha_required",
                "errorCode": 4001,
                "errorDescription": "Captcha required",
            })
            return
        if not body or body.get("username") != "test@example.com" or body.get("password") != "test-password" or body.get("client_id") != XLUSER_CLIENT_ID:
            self._send(400, {
                "error": "invalid_account_or_password",
                "error_code": 4022,
                "error_description": "verification failed",
                "details": [
                    {"@type": "type.googleapis.com/google.rpc.LocalizedMessage", "locale": "zh", "message": "账号或密码错误，请重新输入"}
                ],
            })
            return
        with STATE.lock:
            access = "xlu-access-" + secrets.token_hex(12)
            refresh = "xlu-refresh-" + secrets.token_hex(12)
            STATE.xl_access[access] = True
            STATE.xl_refresh[refresh] = True
            user_id = STATE.user_id
        self._send(200, {
            "token_type": "Bearer",
            "access_token": access,
            "refresh_token": refresh,
            "expires_in": 7200,
            "sub": user_id,
            "user_id": user_id,
            "user_group": ["vip_1_8_5"],
        })

    def _handle_token(self, body):
        if not body:
            self._send(400, {"error": "bad request"})
            return
        grant = body.get("grant_type")

        if grant == "refresh_token":
            with STATE.lock:
                if body.get("client_id") != XLUSER_CLIENT_ID or body.get("refresh_token") not in STATE.xl_refresh:
                    self._send(400, {"error": "invalid_grant", "error_code": 4126})
                    return
                del STATE.xl_refresh[body["refresh_token"]]
                access = "xlu-access-" + secrets.token_hex(12)
                refresh = "xlu-refresh-" + secrets.token_hex(12)
                STATE.xl_access[access] = True
                STATE.xl_refresh[refresh] = True
                user_id = STATE.user_id
            self._send(200, {
                "token_type": "Bearer", "access_token": access, "refresh_token": refresh,
                "expires_in": 7200, "sub": user_id, "user_id": user_id,
            })
            return

        if grant == "authorization_code":
            code = body.get("code")
            with STATE.lock:
                record = STATE.auth_codes.pop(code, None) if isinstance(code, str) else None
            if not isinstance(record, dict):
                self._send(400, {"error": "invalid_grant", "error_code": 4126})
                return
            verifier = body.get("code_verifier") or ""
            expected = record.get("challenge")
            if body.get("client_id") != SPEEDUP_CLIENT_ID or body.get("redirect_uri") != REDIRECT_URI or b64url_sha256(verifier) != expected:
                self._send(400, {"error": "invalid_grant", "error_code": 4126, "error_description": "PKCE verification failed"})
                return
            with STATE.lock:
                STATE.speed_token_counter += 1
                access = "sp-access-%d-%s" % (STATE.speed_token_counter, secrets.token_hex(8))
                STATE.speed_tokens[access] = True
                user_id = STATE.user_id
            self._send(200, {
                "token_type": "Bearer", "access_token": access, "expires_in": 7200,
                "sub": user_id, "user_id": user_id,
            })
            return

        self._send(400, {"error": "unsupported_grant_type"})

    def _handle_authorize(self, body):
        auth = self.headers.get("Authorization") or ""
        if not auth.startswith("Bearer ") or auth[7:] not in STATE.xl_access:
            self._send(401, {"error": "unauthenticated"})
            return
        if not body or body.get("client_id") != SPEEDUP_CLIENT_ID or body.get("response_type") != "code":
            self._send(400, {"error": "invalid_request"})
            return
        if body.get("redirect_uri") != REDIRECT_URI or body.get("code_challenge_method") != "S256" or body.get("scope") != "profile user sso":
            self._send(400, {"error": "invalid_request"})
            return
        code = "auth-code-" + secrets.token_urlsafe(16)
        with STATE.lock:
            STATE.auth_codes[code] = {"challenge": body.get("code_challenge"), "state": body.get("state")}
        self._send(200, {
            "code": code, "scope": "profile user sso", "state": body.get("state"), "expires_in": 120,
        })

    # -- speedup endpoints ------------------------------------------------

    def _handle_speedup(self, method, parsed, body):
        query = parse_qs(parsed.query)
        user_id = (query.get("user_id") or [""])[0]
        if parsed.path != "/v1/ip":
            if user_id == "":
                self._send(200, self._speedup_response(16, "登录态验证不通过: 缺少 user_id"))
                return
        if not self._speedup_auth():
            self._send(200, self._speedup_response(16, "登录验证失败 KICKOUT"))
            return
        if not self._check_device_header():
            self._send(200, self._speedup_response(16, "设备校验失败"))
            return
        with STATE.lock:
            expected_uid = STATE.user_id
        if parsed.path != "/v1/ip" and user_id != expected_uid:
            self._send(200, self._speedup_response(0, "ok", {
                "user_id": STATE.device_short, "coop": "xunlei_nologin", "is_vip": True,
                "is_speedup": True, "vas_id": 14,
            }))
            return

        if parsed.path == "/v1/user_query" and method == "GET":
            with STATE.lock:
                active = STATE.active
                lease_end = STATE.lease_end
            self._send(200, self._speedup_response(0, "ok", {
                "user_id": expected_uid,
                "coop": "",
                "vas_id": 14,
                "is_vip": True,
                "exipre_time": "2027-01-31T21:19:13+08:00",
                "expire_time": "2027-01-31T21:19:13+08:00",
                "is_speedup": True,
                "probation": 0,
                "lan": "ad****1186",
                "bound_lan": "ad****1186",
                "bound_lan_user": "18******249",
                "current_lan_user": "18******249",
                "current_lan": "ad****1186",
                "is_current_lan_equal_to_bound_lan": True,
                "speed_open": active,
                "speed_data": {
                    "app_id": "down_91", "isp": "ct", "region_code": "sh", "speed": 0,
                    "basic_rate_down": 100, "basic_rate_up": 20,
                    "target_rate_down": 500, "target_rate_up": 20,
                },
            }))
            return

        if parsed.path == "/v2/check_status" and method == "GET":
            self._send(200, self._speedup_response(0, "ok", self._status_data()))
            return

        if parsed.path == "/v1/check_status" and method == "GET":
            with STATE.lock:
                active = STATE.active
                lease_end = STATE.lease_end
            if not active:
                self._send(200, self._speedup_response(5, "用户已经主动关闭加速", error_code="5003"))
                return
            self._send(200, self._speedup_response(0, "ok", {
                "user_id": expected_uid, "is_vip": True, "is_speedup": True,
                "start_time": "mock-start", "end_time": lease_end or "mock-end",
                "speed_data": self._status_data()["speed_data"],
            }))
            return

        if parsed.path == "/v1/open" and method == "POST":
            if not isinstance(body, dict) or str(body.get("user_id", "")) != expected_uid:
                self._send(200, self._speedup_response(11, "user_id mismatch"))
                return
            with STATE.lock:
                STATE.open_count += 1
                STATE.active = True
                STATE.lease_end = time.strftime("%Y-%m-%dT%H:%M:%S+08:00", time.localtime(time.time() + 3600))
            self._send(200, self._speedup_response(0, "ok", True))
            return

        if parsed.path == "/v1/close" and method == "POST":
            with STATE.lock:
                STATE.close_count += 1
                STATE.active = False
            self._send(200, self._speedup_response(0, "ok", True))
            return

        if parsed.path == "/v1/ip" and method == "GET":
            self._send(200, self._speedup_response(0, "ok", {
                "ip_addr": {"ip": "127.0.0.1", "port": "12345"}, "interval": 300,
            }))
            return

        self._send(404, self._speedup_response(5, "unknown endpoint"))

    def _handle(self, method):
        parsed = urlparse(self.path)
        body = self._read_json() if method == "POST" else None
        self._record(body)

        if parsed.path.startswith("/risk"):
            self._handle_risk(parsed, body)
            return

        if parsed.path == "/v1/shield/captcha/init" and method == "POST":
            self._handle_captcha_init(body)
            return

        if parsed.path == "/v1/auth/signin" and method == "POST":
            self._handle_signin(body)
            return

        if parsed.path == "/v1/auth/token" and method == "POST":
            self._handle_token(body)
            return

        if parsed.path == "/v1/user/authorize" and method == "POST":
            self._handle_authorize(body)
            return

        if parsed.path.startswith("/v1/") or parsed.path.startswith("/v2/"):
            self._handle_speedup(method, parsed, body)
            return

        self._send(404, {"error": "not found", "path": parsed.path})

    def do_GET(self):
        self._handle("GET")

    def do_POST(self):
        self._handle("POST")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", type=int, default=18081)
    ap.add_argument("--log", default="")
    args = ap.parse_args()
    server = ThreadingHTTPServer(("127.0.0.1", args.port), Handler)
    if args.log:
        def dump_periodically():
            while True:
                time.sleep(0.5)
                with STATE.lock:
                    data = list(STATE.requests)
                    summary = {
                        "requests": data,
                        "device_id": STATE.device_id,
                        "open_count": STATE.open_count,
                        "close_count": STATE.close_count,
                        "active": STATE.active,
                    }
                tmp = args.log + ".tmp"
                try:
                    with open(tmp, "w", encoding="utf-8") as fh:
                        json.dump(summary, fh)
                    os.replace(tmp, args.log)
                except Exception as exc:
                    sys.stderr.write("mock log error: %s\n" % exc)
        threading.Thread(target=dump_periodically, daemon=True).start()
    print("mock_xunlei listening on http://127.0.0.1:%d" % args.port, flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()


if __name__ == "__main__":
    main()
