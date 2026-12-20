'use strict';

import * as digest from 'digest';
import { http_request } from 'http';
import {
	as_string, base64url_hex, error_text, random_hex, trim
} from 'util';

const XLUSER_CLIENT_ID = 'XW5SkOhLDjnOZP7J';
const SPEEDUP_CLIENT_ID = 'ZN3CT_2NLl6a5Q7n';
const REDIRECT_URI = 'https://vip.xunlei.com/pages/2023/broadband-speed/m/';
const OAUTH_SCOPE = 'profile user sso';
const DEFAULT_XLUSER_BASE = 'https://xluser-ssl.xunlei.com';
const DEFAULT_SPEEDUP_BASE = 'https://speedup.xunlei.com';
const UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';
const XLUSER_SDK_VERSION = '9.2.2';
const XLUSER_CLIENT_VERSION = '1.1.22';
const SPEEDUP_SDK_VERSION = '7.0.8';

function int_or(value, fallback) {
	if (type(value) == 'int')
		return value;

	if (type(value) == 'string' && match(trim(value), /^-?[0-9]+$/))
		return int(trim(value));

	return fallback;
}

function browser_headers(origin, referer) {
	return {
		'User-Agent': UA,
		'Accept': 'application/json, text/plain, */*',
		'Accept-Language': 'zh-CN,zh;q=0.9',
		'Origin': origin,
		'Referer': referer
	};
}

function copy_object(source) {
	let target = {};

	if (type(source) == 'object') {
		for (let key in source)
			target[key] = source[key];
	}

	return target;
}

function normalize_transport_result(res) {
	if (type(res) != 'object')
		return { ok: false, http_status: 0, data: null, raw: '', error: 'empty HTTP response', curl_exit: null };

	let status = int_or(res.http_status, int_or(res.status, 0));

	return {
		ok: res.ok === true,
		http_status: status,
		data: res.data,
		raw: (type(res.raw) == 'string') ? res.raw : '',
		error: as_string(res.error),
		curl_exit: res.curl_exit
	};
}

function create_api(options) {
	let opts = options || {};
	let ctx = {
		transport: opts.transport,
		xluser_base: trim(opts.xluser_base || getenv('XLNETACC_XLUSER_BASE') || DEFAULT_XLUSER_BASE),
		speedup_base: trim(opts.speedup_base || getenv('XLNETACC_SPEEDUP_BASE') || DEFAULT_SPEEDUP_BASE),
		timeout: opts.timeout || 20,
		bind_ip: (opts.bind_ip == null) ? '' : trim(opts.bind_ip),
		debug: (type(opts.debug) == 'function') ? opts.debug : null
	};

	if (type(ctx.transport) != 'function')
		ctx.transport = http_request;

	if (ctx.timeout < 1)
		ctx.timeout = 20;

	return ctx;
}

function send(ctx, label, method, url, headers, body) {
	let request = {
		method: method || 'GET',
		url: url,
		headers: headers || {},
		timeout: ctx.timeout,
		bind_ip: ctx.bind_ip
	};

	if (body != null)
		request.body = body;

	let res;

	try {
		res = normalize_transport_result(ctx.transport(request));
	}
	catch (e) {
		res = { ok: false, http_status: 0, data: null, raw: '', error: as_string(e), curl_exit: null };
	}

	if (ctx.debug) {
		try {
			ctx.debug(sprintf('%s -> HTTP %d%s',
				label,
				res.http_status,
				(!res.ok && res.error != '') ? ' (' + error_text(res.data, res.error) + ')' : ''));
		}
		catch (e) {
		}
	}

	return res;
}

function http_error(res, data) {
	if (!res.ok && res.http_status == 0)
		return {
			ok: false,
			kind: 'network',
			http_status: 0,
			error: (res.error != '') ? res.error : 'network error',
			data: null
		};

	return {
		ok: false,
		kind: 'http',
		http_status: res.http_status,
		error: error_text(data, 'HTTP ' + res.http_status),
		data: data
	};
}

function xluser_url(ctx, path) {
	return ctx.xluser_base + path;
}

function speedup_url(ctx, path, user_id) {
	return ctx.speedup_base + path + '?user_id=' + as_string(user_id);
}

function device_identity(deviceid) {
	let id = trim(deviceid);

	if (!match(id, /^wdi10\.[0-9a-fA-F]{64}$/))
		return null;

	let rest = substr(id, 6);
	let short = substr(rest, 0, 32);

	return { full: id, short: short };
}

function xluser_device_headers(device) {
	let headers = browser_headers('https://i.xunlei.com', 'https://i.xunlei.com/');
	let output = copy_object(headers);

	output['x-client-id'] = XLUSER_CLIENT_ID;
	output['x-client-version'] = XLUSER_CLIENT_VERSION;
	output['x-sdk-version'] = XLUSER_SDK_VERSION;
	output['x-protocol-version'] = '301';
	output['x-device-id'] = device.short;
	output['x-device-sign'] = device.full;
	output['x-device-model'] = 'chrome%2F131.0.0.0';
	output['x-device-name'] = 'PC-Chrome';
	output['x-net-work-type'] = 'NONE';
	output['x-os-version'] = 'Win32';
	output['x-platform-version'] = '1';
	output['x-provider-name'] = 'NONE';

	return output;
}

function account_meta(account) {
	let value = trim(account);

	if (match(value, /^\+?[0-9]+$/))
		return { phone_number: value };

	if (index(value, '@') > 0)
		return { email: value };

	return { username: value };
}

/**
 * Generate a fresh risk device identity with the current xluser algorithm.
 * The algorithm response contains a rotating salt; the fingerprint is
 * xl_fp = md5(random), xl_fp_sign = md5(salt + random).
 */
function provision_device(api) {
	let algorithm = send(api, 'risk-algorithm', 'GET',
		xluser_url(api, '/risk?cmd=algorithm&t=' + (time() * 1000)),
		browser_headers('https://i.xunlei.com', 'https://i.xunlei.com/'), null);

	if (algorithm.http_status != 200 || algorithm.raw == '')
		return http_error(algorithm, null);

	let salt_match = match(algorithm.raw, /xa="([0-9a-fA-F]+)"/);

	if (!salt_match)
		return { ok: false, kind: 'protocol', error: 'unable to parse xluser risk algorithm', data: null };

	let raw = random_hex(16);

	if (raw == null)
		return { ok: false, kind: 'local', error: 'unable to read /dev/urandom', data: null };

	let payload = {
		xl_fp_raw: raw,
		xl_fp: digest.md5(raw),
		version: 2,
		xl_fp_sign: digest.md5(salt_match[1] + raw)
	};

	let report = send(api, 'risk-report', 'POST', xluser_url(api, '/risk?cmd=report'),
		browser_headers('https://i.xunlei.com', 'https://i.xunlei.com/'), payload);
	let data = report.data;

	if (report.http_status != 200 || type(data) != 'object')
		return http_error(report, data);

	let identity = device_identity(data.deviceid);

	if (identity == null)
		return { ok: false, kind: 'protocol', error: 'xluser returned an invalid device id', data: data };

	return { ok: true, kind: 'ok', deviceid: identity.full, data: data };
}

/**
 * Request an invisible-captcha token and perform xluser password sign-in.
 * If the server asks for an interactive verification, the returned result
 * has kind 'captcha' and a captcha_url that the user has to complete.
 */
function password_signin(api, account, password, deviceid) {
	let device = device_identity(deviceid);

	if (device == null)
		return { ok: false, kind: 'protocol', error: 'invalid device id', data: null };

	let headers = xluser_device_headers(device);
	headers['Cookie'] = 'deviceid=' + device.full;

	let init = send(api, 'captcha-init', 'POST',
		xluser_url(api, '/v1/shield/captcha/init'),
		headers,
		{
			client_id: XLUSER_CLIENT_ID,
			action: 'POST:/v1/auth/signin',
			device_id: device.short,
			meta: account_meta(account)
		});
	let init_data = init.data;

	if (init.http_status != 200 || type(init_data) != 'object')
		return http_error(init, init_data);

	if (type(init_data.url) == 'string' && trim(init_data.url) != '') {
		return {
			ok: false,
			kind: 'captcha',
			error: 'interactive verification required',
			captcha_url: init_data.url,
			data: init_data
		};
	}

	let captcha_token = as_string(init_data.captcha_token);

	if (captcha_token == '')
		return { ok: false, kind: 'captcha', error: 'captcha token missing', data: init_data };

	headers['x-captcha-token'] = captcha_token;

	let signin = send(api, 'auth-signin', 'POST',
		xluser_url(api, '/v1/auth/signin'),
		headers,
		{
			username: as_string(account),
			password: as_string(password),
			client_id: XLUSER_CLIENT_ID
		});
	let data = signin.data;

	if (signin.http_status != 200 || type(data) != 'object')
		return http_error(signin, data);

	if (type(data.access_token) != 'string' || data.access_token == '')
		return { ok: false, kind: 'api', error: error_text(data, 'sign-in failed'), data: data };

	return { ok: true, kind: 'ok', data: data };
}

function refresh_xluser(api, refresh_token) {
	if (type(refresh_token) != 'string' || refresh_token == '')
		return { ok: false, kind: 'auth', error: 'refresh token missing', data: null };

	let headers = browser_headers('https://i.xunlei.com', 'https://i.xunlei.com/');
	headers['x-client-id'] = XLUSER_CLIENT_ID;
	headers['x-client-version'] = XLUSER_CLIENT_VERSION;
	headers['x-sdk-version'] = XLUSER_SDK_VERSION;
	headers['x-protocol-version'] = '301';

	let res = send(api, 'auth-refresh', 'POST',
		xluser_url(api, '/v1/auth/token'),
		headers,
		{
			client_id: XLUSER_CLIENT_ID,
			grant_type: 'refresh_token',
			refresh_token: refresh_token
		});
	let data = res.data;

	if (res.http_status != 200 || type(data) != 'object')
		return http_error(res, data);

	if (type(data.access_token) != 'string' || data.access_token == '')
		return { ok: false, kind: 'auth', error: error_text(data, 'token refresh failed'), data: data };

	return { ok: true, kind: 'ok', data: data };
}

/**
 * Authorize the speedup client and exchange the resulting one-time code
 * using PKCE S256. Returns a short-lived speedup bearer token.
 */
function authorize_speedup(api, xluser_token) {
	let verifier = random_hex(32);

	if (verifier == null)
		return { ok: false, kind: 'local', error: 'unable to read /dev/urandom', data: null };

	let challenge = base64url_hex(digest.sha256(verifier));
	let state = 'xlnetacc-' + random_hex(8);

	if (challenge == null || state == 'xlnetacc-null')
		return { ok: false, kind: 'local', error: 'unable to generate PKCE values', data: null };

	let headers = browser_headers('https://i.xunlei.com', 'https://i.xunlei.com/');
	headers['Authorization'] = 'Bearer ' + as_string(xluser_token);
	headers['x-client-id'] = XLUSER_CLIENT_ID;
	headers['x-client-version'] = XLUSER_CLIENT_VERSION;
	headers['x-sdk-version'] = XLUSER_SDK_VERSION;
	headers['x-protocol-version'] = '301';

	let authorize = send(api, 'oauth-authorize', 'POST',
		xluser_url(api, '/v1/user/authorize'),
		headers,
		{
			client_id: SPEEDUP_CLIENT_ID,
			response_type: 'code',
			redirect_uri: REDIRECT_URI,
			state: state,
			scope: OAUTH_SCOPE,
			code_challenge: challenge,
			code_challenge_method: 'S256'
		});
	let auth_data = authorize.data;

	if (authorize.http_status != 200 || type(auth_data) != 'object')
		return http_error(authorize, auth_data);

	if (as_string(auth_data.state) != state)
		return { ok: false, kind: 'protocol', error: 'OAuth state mismatch', data: auth_data };

	if (type(auth_data.code) != 'string' || auth_data.code == '')
		return { ok: false, kind: 'auth', error: error_text(auth_data, 'authorization was not granted'), data: auth_data };

	let exchange_headers = browser_headers('https://vip.xunlei.com', REDIRECT_URI);
	exchange_headers['x-client-id'] = SPEEDUP_CLIENT_ID;
	exchange_headers['x-sdk-version'] = SPEEDUP_SDK_VERSION;
	exchange_headers['x-protocol-version'] = '301';

	let exchange = send(api, 'oauth-token', 'POST',
		xluser_url(api, '/v1/auth/token'),
		exchange_headers,
		{
			client_id: SPEEDUP_CLIENT_ID,
			grant_type: 'authorization_code',
			code: auth_data.code,
			code_verifier: verifier,
			redirect_uri: REDIRECT_URI
		});
	let token_data = exchange.data;

	if (exchange.http_status != 200 || type(token_data) != 'object')
		return http_error(exchange, token_data);

	if (type(token_data.access_token) != 'string' || token_data.access_token == '')
		return { ok: false, kind: 'auth', error: error_text(token_data, 'OAuth token exchange failed'), data: token_data };

	return { ok: true, kind: 'ok', data: token_data };
}

function speedup_headers(device, access_token) {
	let headers = browser_headers('https://vip.xunlei.com', REDIRECT_URI + '?referfrom=k_gw');

	/* The official web bundle sends the raw access token (without "Bearer"). */
	headers['Authorization'] = as_string(access_token);
	headers['Platform'] = 'web';
	headers['Version-name'] = '';
	headers['X-Device-Id'] = device.short;
	headers['Channel'] = '';

	return headers;
}

function parse_speedup(res, expected_user_id) {
	let data = res.data;

	if (!res.ok && res.http_status == 0)
		return {
			ok: false,
			kind: (match(res.error, /timed out|timeout/i) ? 'timeout' : 'network'),
			http_status: 0,
			ret: null,
			error: (res.error != '') ? res.error : 'network error',
			data: null
		};

	if (res.http_status < 200 || res.http_status >= 300)
		return http_error(res, data);

	if (type(data) != 'object')
		return { ok: false, kind: 'protocol', error: 'invalid JSON response from speedup API', data: data };

	let ret = int_or(data.ret, -1);
	let inner = data.data;

	if (ret == 0) {
		if (type(inner) == 'object') {
			if (as_string(inner.coop) == 'xunlei_nologin')
				return { ok: false, kind: 'auth', ret: ret, error: 'speedup login session is not authenticated', data: inner };

			if (expected_user_id != null && as_string(expected_user_id) != '' &&
			    inner.user_id != null && type(inner) != 'array' &&
			    as_string(inner.user_id) != as_string(expected_user_id) && inner.is_vip != null)
				return { ok: false, kind: 'auth', ret: ret, error: 'speedup session user mismatch', data: inner };
		}

		return { ok: true, kind: 'ok', ret: ret, http_status: res.http_status, data: inner, error: '' };
	}

	return {
		ok: false,
		kind: (ret == 16) ? 'auth' : 'api',
		ret: ret,
		http_status: res.http_status,
		data: inner,
		error: error_text(data, 'speedup API error ' + ret)
	};
}

function speedup_call(api, access_token, user_id, deviceid, label, method, path, body) {
	let device = device_identity(deviceid);

	if (device == null)
		return { ok: false, kind: 'protocol', error: 'invalid device id', data: null };

	let headers = speedup_headers(device, access_token);
	let res = send(api, label, method, speedup_url(api, path, user_id), headers, body);

	return parse_speedup(res, (body != null && body.user_id != null) ? body.user_id : user_id);
}

function get_user_query(api, access_token, user_id, deviceid) {
	return speedup_call(api, access_token, user_id, deviceid, 'user-query', 'GET', '/v1/user_query', null);
}

function get_check_status(api, access_token, user_id, deviceid) {
	return speedup_call(api, access_token, user_id, deviceid, 'check-status', 'GET', '/v2/check_status', null);
}

function get_check_status_v1(api, access_token, user_id, deviceid) {
	return speedup_call(api, access_token, user_id, deviceid, 'check-status-v1', 'GET', '/v1/check_status', null);
}

function open_speedup(api, access_token, user_id, deviceid, exp_ver) {
	return speedup_call(api, access_token, user_id, deviceid, 'speedup-open', 'POST', '/v1/open', {
		exp_ver: as_string(exp_ver),
		user_id: as_string(user_id)
	});
}

function close_speedup(api, access_token, user_id, deviceid) {
	return speedup_call(api, access_token, user_id, deviceid, 'speedup-close', 'POST', '/v1/close', {
		user_id: as_string(user_id)
	});
}

function get_ip(api, access_token, user_id, deviceid) {
	return speedup_call(api, access_token, user_id, deviceid, 'speedup-ip', 'GET', '/v1/ip', null);
}

export {
	create_api, provision_device, password_signin, refresh_xluser, authorize_speedup,
	get_user_query, get_check_status, get_check_status_v1, open_speedup, close_speedup, get_ip,
	device_identity, XLUSER_CLIENT_ID, SPEEDUP_CLIENT_ID, REDIRECT_URI, OAUTH_SCOPE
};
