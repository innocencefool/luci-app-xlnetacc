#!/usr/bin/ucode
// Host unit tests for pure helpers and the Xunlei API client layer.
// Run with: tests/run.sh   (or: ucode -L ... tests/unit.uc)

'use strict';

import * as digest from 'digest';
import * as api from 'api';
import * as util from 'util';

let passed = 0;
let failed = 0;

function check(condition, message) {
	if (condition) {
		passed++;
	}
	else {
		failed++;
		warn('FAIL: ' + message + '\n');
	}
}

function equal(actual, expected, message) {
	check(actual == expected, message + ' (got ' + sprintf('%J', actual) + ', expected ' + sprintf('%J', expected) + ')');
}

const XLU = 'https://xluser.example';
const SPU = 'https://speedup.example';
const DEVICE = 'wdi10.abababababababababababababababababababababababababababababababab';
const SHORT = 'abababababababababababababababab';

let calls = [];
let mode = {
	captcha_url: false,
	wrong_password: false,
	open_ret: 0,
	guest: false,
	expired_raw: false,
	valid_xlu: 'xlu-valid',
	refresh_ok: true,
	valid_code: null,
	verifier_seen: null,
	state_seen: null
};

function fake_transport(request) {
	let url = request.url;
	let path = replace(url, /^https?:\/\/[^\/]+/, '');
	let route = replace(path, /\?.*$/, '');
	let body = request.body;
	push(calls, {
		url: url,
		path: replace(path, /\?.*$/, ''),
		query: replace(path, /^[^?]*\??/, ''),
		method: request.method,
		headers: request.headers || {},
		body: body
	});

	if (path == '/risk?cmd=algorithm&t=' + replace(path, /^.*t=/, '')) {
		return { ok: true, http_status: 200, raw: 'function xl_al(xl){var xa="a12247ffc2d9",xc=xa+xl;return xc;}', data: null };
	}

	if (path == '/risk?cmd=algorithm' || match(path, /^\/risk\?cmd=algorithm&/)) {
		return { ok: true, http_status: 200, raw: 'function xl_al(xl){/* */ var xa="a12247ffc2d9",xc=xa+xl;return xc;}', data: null };
	}

	if (path == '/risk?cmd=report') {
		if (type(body) != 'object' || !match(body.xl_fp_raw, /^[0-9a-f]{32}$/) ||
		    body.xl_fp != digest.md5(body.xl_fp_raw) ||
		    body.xl_fp_sign != digest.md5('a12247ffc2d9' + body.xl_fp_raw) ||
		    body.version != 2)
			return { ok: true, http_status: 400, data: { error: 'bad fingerprint' } };

		return { ok: true, http_status: 200, data: { deviceid: DEVICE } };
	}

	if (route == '/v1/shield/captcha/init') {
		if (mode.captcha_url)
			return { ok: true, http_status: 200, data: { url: 'https://verify.example/challenge?token=abc' } };

		return { ok: true, http_status: 200, data: { captcha_token: 'ck0-test-captcha', expires_in: 300 } };
	}

	if (route == '/v1/auth/signin') {
		if (!request.headers['x-captcha-token'] || !request.headers['Cookie'])
			return { ok: true, http_status: 400, data: { error: 'captcha_required', errorCode: 4001 } };

		if (mode.wrong_password)
			return {
				ok: true, http_status: 400,
				data: {
					error: 'invalid_account_or_password', error_code: 4022,
					error_description: 'verification failed',
					details: [ { '@type': 'LocalizedMessage', locale: 'zh', message: '账号或密码错误，请重新输入' } ]
				}
			};

		return {
			ok: true, http_status: 200,
			data: {
				token_type: 'Bearer', access_token: mode.valid_xlu, refresh_token: 'xlu-refresh-1',
				expires_in: 7200, sub: '239266870', user_id: '239266870', user_group: [ 'vip_1_8_5' ]
			}
		};
	}

	if (route == '/v1/auth/token') {
		if (body.grant_type == 'refresh_token') {
			if (!mode.refresh_ok)
				return { ok: true, http_status: 400, data: { error: 'invalid_grant', error_code: 4126 } };

			return {
				ok: true, http_status: 200,
				data: {
					token_type: 'Bearer', access_token: 'xlu-refreshed', refresh_token: 'xlu-refresh-2',
					expires_in: 7200, sub: '239266870', user_id: '239266870'
				}
			};
		}

		if (body.grant_type == 'authorization_code') {
			if (body.code != mode.valid_code || !mode.verifier_seen ||
			    util.base64url_hex(digest.sha256(body.code_verifier)) != mode.verifier_seen)
				return { ok: true, http_status: 400, data: { error: 'invalid_grant', error_code: 4126 } };

			return {
				ok: true, http_status: 200,
				data: { token_type: 'Bearer', access_token: 'sp-access-test', expires_in: 7200, sub: '239266870', user_id: '239266870' }
			};
		}
	}

	if (route == '/v1/user/authorize') {
		if (request.headers.Authorization != 'Bearer ' + mode.valid_xlu && request.headers.Authorization != 'Bearer xlu-refreshed')
			return { ok: true, http_status: 401, data: { error: 'unauthenticated' } };

		if (body.code_challenge_method != 'S256' || body.client_id != api.SPEEDUP_CLIENT_ID)
			return { ok: true, http_status: 400, data: { error: 'invalid_request' } };

		mode.verifier_seen = body.code_challenge;
		mode.state_seen = body.state;
		mode.valid_code = 'code-' + body.state;

		return { ok: true, http_status: 200, data: { code: mode.valid_code, state: body.state, scope: 'profile user sso', expires_in: 120 } };
	}

	if (match(route, /^\/v1\/(user_query|open|close)$/) || match(route, /^\/v[12]\/check_status$/)) {
		if (mode.expired_raw || request.headers.Authorization != 'sp-access-test')
			return { ok: true, http_status: 200, data: { ret: 16, msg: '登录验证失败 KICKOUT', error_code: 'KICKOUT' } };

		if (mode.guest || (mode.guest == null)) {
			/* not used by default */
		}

		if (mode.guest)
			return { ok: true, http_status: 200, data: { ret: 0, data: { user_id: SHORT, coop: 'xunlei_nologin', is_vip: true } } };

		if (route == '/v1/user_query')
			return {
				ok: true, http_status: 200,
				data: {
					ret: 0, data: {
						user_id: '239266870', is_vip: true, is_exp: false,
						expire_time: '2027-01-31T21:19:13+08:00', lan: 'ad****1186',
						bound_lan: 'ad****1186', current_lan: 'ad****1186',
						is_current_lan_equal_to_bound_lan: true, is_speedup: true,
						speed_data: { basic_rate_down: 100, target_rate_down: 500 }
					}
				}
			};

		if (route == '/v2/check_status')
			return {
				ok: true, http_status: 200,
				data: {
					ret: 0, data: {
						user_id: '239266870', is_vip: true, is_speedup: true, is_exp: false,
						lan: 'ad****1186', isp: 'ct', region: 'sh',
						speed_data: { basic_rate_down: 100, target_rate_down: 500, basic_rate_up: 20, target_rate_up: 20 }
					}
				}
			};

		if (route == '/v1/open') {
			if (mode.open_ret != 0)
				return { ok: true, http_status: 200, data: { ret: mode.open_ret, msg: '宽带帐号已经绑定别的帐号', error_code: '' } };

			return { ok: true, http_status: 200, data: { ret: 0, msg: 'ok', data: true } };
		}

		if (route == '/v1/close')
			return { ok: true, http_status: 200, data: { ret: 0, msg: 'ok', data: true } };
	}

	return { ok: false, http_status: 0, error: 'unexpected fake request: ' + request.method + ' ' + path, data: null, raw: '' };
}

let client = api.create_api({
	transport: fake_transport,
	xluser_base: XLU,
	speedup_base: SPU,
	timeout: 5,
	bind_ip: ''
});

// --- util tests ----------------------------------------------------------

equal(util.trim('  hello \n'), 'hello', 'trim');
equal(util.parse_uint('15', 20, 5, 120), 15, 'parse_uint valid');
equal(util.parse_uint('200', 20, 5, 120), 20, 'parse_uint clamp fallback');
equal(util.parse_uint('abc', 20, 5, 120), 20, 'parse_uint invalid');
equal(util.parse_bool('on'), true, 'parse_bool on');
equal(util.parse_bool('off'), false, 'parse_bool off');
equal(util.base64url_hex(digest.sha256('abc')), 'ungWv48Bz-pBQUDeXa4iI7ADYaOWF3qctBD_YfIAFa0', 'SHA-256 base64url / PKCE');
equal(length(util.random_hex(16)), 32, 'random_hex length');
equal(util.error_text({ error: 'x', details: [ { '@type': 'LocalizedMessage', message: '中文信息' } ], error_description: 'English' }, 'fallback'), '中文信息', 'error_text prefers localized message');
equal(api.device_identity(DEVICE).short, SHORT, 'device_identity short id');
equal(api.device_identity('not-a-device'), null, 'device_identity rejects invalid');

// --- device provisioning -------------------------------------------------

let provisioned = api.provision_device(client);
check(provisioned.ok === true, 'provision_device succeeds');
equal(provisioned.deviceid, DEVICE, 'provision_device returns device id');
check(calls[0].path == '/risk' && calls[1].path == '/risk', 'risk calls recorded');
let has_fp = false, has_report = false;
for (let i = 0; i < length(calls); i++) {
	if (calls[i].body && type(calls[i].body) == 'object' && calls[i].body.xl_fp_raw && calls[i].body.xl_fp_sign)
		has_fp = true;
	if (calls[i].method == 'POST' && calls[i].path == '/risk')
		has_report = true;
}
check(has_fp, 'fingerprint payload generated');
check(has_report, 'report call recorded');

// --- password sign-in and captcha --------------------------------------

calls = [];
let signed = api.password_signin(client, 'test@example.com', 'secret', DEVICE);
if (signed.ok) passed++; else { failed++; warn('FAIL signin: ' + sprintf('%J', signed) + '\n'); }
let signin_call = null;
for (let i = 0; i < length(calls); i++) if (calls[i].path == '/v1/auth/signin') signin_call = calls[i];
check(signin_call != null, 'signin request recorded');
check(signin_call.headers['x-captcha-token'] == 'ck0-test-captcha', 'captcha token header sent');
check(signin_call.headers['x-device-id'] == SHORT && signin_call.headers['x-device-sign'] == DEVICE, 'device headers sent');
equal(signin_call.body.username, 'test@example.com', 'signin username payload');

mode.captcha_url = true;
let challenge = api.password_signin(client, 'test@example.com', 'secret', DEVICE);
mode.captcha_url = false;
check(challenge.ok === false && challenge.kind == 'captcha', 'captcha challenge detected');
equal(challenge.captcha_url, 'https://verify.example/challenge?token=abc', 'captcha URL returned');

mode.wrong_password = true;
let bad = api.password_signin(client, 'test@example.com', 'wrong', DEVICE);
mode.wrong_password = false;
check(bad.ok === false, 'wrong password rejected');
check(index(bad.error, '账号或密码错误') >= 0, 'localized error message extracted: ' + bad.error);

// --- refresh token -------------------------------------------------------

let refreshed = api.refresh_xluser(client, 'xlu-refresh-1');
check(refreshed.ok === true, 'refresh_xluser succeeds');
equal(refreshed.data.refresh_token, 'xlu-refresh-2', 'refresh token rotated');

// --- PKCE OAuth authorize + exchange ------------------------------------

calls = [];
let auth = api.authorize_speedup(client, 'xlu-valid');
if (auth.ok) passed++; else { failed++; warn('FAIL authorize: ' + sprintf('%J', auth) + '\n'); }
equal(auth.data.access_token, 'sp-access-test', 'PKCE exchange returns speedup token');
check(mode.verifier_seen != null && match(mode.verifier_seen, /^[A-Za-z0-9_-]+$/), 'S256 challenge generated');
let authorize_call = null;
for (let i = 0; i < length(calls); i++) if (calls[i].path == '/v1/user/authorize') authorize_call = calls[i];
check(authorize_call != null && authorize_call.body.client_id == api.SPEEDUP_CLIENT_ID, 'authorize uses speedup client id');
check(authorize_call.headers.Authorization == 'Bearer xlu-valid', 'authorize sends xluser Bearer token');
check(authorize_call.body.code_challenge_method == 'S256', 'PKCE S256 method sent');

// --- speedup API semantics ----------------------------------------------

calls = [];
let uq = api.get_user_query(client, 'sp-access-test', '239266870', DEVICE);
check(uq.ok === true, 'user_query succeeds');
equal(uq.data.bound_lan, 'ad****1186', 'user_query returns membership/binding');

let cs = api.get_check_status(client, 'sp-access-test', '239266870', DEVICE);
check(cs.ok === true && cs.data.is_speedup === true, 'v2 check_status returns active state');
let speed_calls = calls;
check(length(speed_calls) >= 2, 'speedup calls recorded');
check(speed_calls[0].headers.Authorization == 'sp-access-test', 'speedup Authorization is raw token');
check(speed_calls[0].query == 'user_id=239266870', 'speedup user_id query present');
check(speed_calls[0].headers['X-Device-Id'] == SHORT, 'speedup device header present');

let opened = api.open_speedup(client, 'sp-access-test', '239266870', DEVICE, '');
check(opened.ok === true && opened.data === true, 'open returns success');
let open_call = null;
for (let i = 0; i < length(calls); i++) if (calls[i].path == '/v1/open') open_call = calls[i];
check(open_call.method == 'POST' && open_call.body.user_id == '239266870' && open_call.body.exp_ver == '', 'open body contains user id and empty exp_ver');
check(open_call.query == 'user_id=239266870', 'open query contains user id');

mode.open_ret = 11;
let blocked = api.open_speedup(client, 'sp-access-test', '239266870', DEVICE, '');
mode.open_ret = 0;
check(blocked.ok === false && blocked.kind == 'api' && blocked.ret == 11, 'open ret 11 is reported as API error');
check(index(blocked.error, '绑定') >= 0, 'open error message preserved');

mode.expired_raw = true;
let expired = api.get_user_query(client, 'sp-access-test', '239266870', DEVICE);
mode.expired_raw = false;
check(expired.ok === false && expired.kind == 'auth' && expired.ret == 16, 'raw-token rejection is auth failure');

mode.guest = true;
let guest = api.get_user_query(client, 'sp-access-test', '239266870', DEVICE);
mode.guest = false;
check(guest.ok === false && guest.kind == 'auth', 'guest/nologin response is treated as auth failure');

let closed = api.close_speedup(client, 'sp-access-test', '239266870', DEVICE);
check(closed.ok === true, 'close returns success');

// --- transport-level error ------------------------------------------------

let broken = api.create_api({
	transport: function() {
		return { ok: false, http_status: 0, error: 'curl: (28) Operation timed out', data: null, raw: '' };
	},
	xluser_base: XLU,
	speedup_base: SPU
});
let timed = api.get_user_query(broken, 'sp-access-test', '239266870', DEVICE);
check(timed.ok === false && timed.kind == 'timeout', 'network timeout classified as timeout');

print(sprintf('unit tests: %d passed, %d failed\n', passed, failed));

if (failed > 0)
	exit(1);

exit(0);
