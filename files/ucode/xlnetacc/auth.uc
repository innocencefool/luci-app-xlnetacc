'use strict';

import * as digest from 'digest';
import {
	authorize_speedup, device_identity, password_signin, provision_device, refresh_xluser
} from 'api';
import * as store from 'store';
import { as_string } from 'util';

const TOKEN_MARGIN = 300;
const REFRESH_MARGIN = 60;

function now() {
	return time();
}

function fingerprint(account, password) {
	return digest.sha256(as_string(account) + '\n' + as_string(password));
}

function new_session(account, password) {
	let timestamp = now();

	return {
		version: 1,
		account_digest: fingerprint(account, password),
		deviceid: null,
		created_at: timestamp,
		updated_at: timestamp,
		xluser: null,
		speedup: null
	};
}

function session_valid(session, account, password) {
	return (type(session) == 'object')
		&& (session.version == 1)
		&& (type(session.account_digest) == 'string')
		&& (session.account_digest == fingerprint(account, password));
}

function token_live(tokens, margin) {
	if (type(tokens) != 'object' || type(tokens.access_token) != 'string' || tokens.access_token == '')
		return false;

	let expires_at = tokens.expires_at;

	if (type(expires_at) != 'int')
		expires_at = int(expires_at);

	if (expires_at <= 0)
		return false;

	return expires_at > (now() + (margin || 0));
}

function apply_xluser_tokens(session, data, previous_refresh) {
	let expires_in = int(data.expires_in);

	if (expires_in <= 0)
		expires_in = 7200;

	session.xluser = {
		access_token: as_string(data.access_token),
		refresh_token: as_string(data.refresh_token || previous_refresh),
		expires_at: now() + expires_in,
		user_id: as_string(data.sub || data.user_id || (type(session.xluser) == 'object' ? session.xluser.user_id : '')),
		user_group: (type(data.user_group) == 'array') ? data.user_group : []
	};
}

function apply_speedup_token(session, data) {
	let expires_in = int(data.expires_in);

	if (expires_in <= 0)
		expires_in = 7200;

	session.speedup = {
		access_token: as_string(data.access_token),
		expires_at: now() + expires_in,
		user_id: as_string(data.user_id || data.sub || (type(session.xluser) == 'object' ? session.xluser.user_id : ''))
	};
}

function save(paths, session) {
	session.updated_at = now();
	let ok = store.save_session(paths, session);
	if (!ok)
		return { ok: false, kind: 'local', error: 'unable to save session', session: session };

	return null;
}

function failure(result, session) {
	let copy = {};

	copy.ok = false;
	copy.kind = result.kind || 'error';
	copy.error = result.error || 'unknown error';
	copy.session = session;

	if (result.captcha_url != null)
		copy.captcha_url = result.captcha_url;

	if (result.data != null)
		copy.data = result.data;

	return copy;
}

function password_login(api, account, password, session, options) {
	let opts = options || {};
	let paths = store.paths();
	let base = session_valid(session, account, password) ? session : new_session(account, password);

	if (base.deviceid != null && device_identity(base.deviceid) == null)
		base.deviceid = null;

	if (base.deviceid == null || base.deviceid == '' || opts.new_device === true) {
		let device = provision_device(api);

		if (!device.ok)
			return failure(device, base);

		base.deviceid = device.deviceid;

		let device_save_error = save(paths, base);
		if (device_save_error)
			return device_save_error;
	}

	let signin = password_signin(api, account, password, base.deviceid);

	if (!signin.ok)
		return failure(signin, base);

	let previous_refresh = (type(base.xluser) == 'object') ? base.xluser.refresh_token : '';
	apply_xluser_tokens(base, signin.data, previous_refresh);

	if (base.xluser.access_token == '')
		return failure({ kind: 'auth', error: 'sign-in returned no access token' }, base);

	let authorized = authorize_speedup(api, base.xluser.access_token);

	if (!authorized.ok) {
		if (authorized.kind == 'auth') {
			base.xluser = null;
			base.speedup = null;
		}

		return failure(authorized, base);
	}

	apply_speedup_token(base, authorized.data);

	if (base.speedup.access_token == '')
		return failure({ kind: 'auth', error: 'OAuth exchange returned no access token' }, base);

	let save_error = save(paths, base);

	if (save_error)
		return save_error;

	return { ok: true, kind: 'ok', session: base, changed: true, error: '' };
}

/**
 * Ensure the in-memory session has a valid speedup access token.
 *
 * 1. Reuse an unexpired speedup token.
 * 2. Refresh the xluser token (refresh_token grant) and re-authorize.
 * 3. Fall back to a full password login (new device if needed).
 *
 * `options.force_password` skips steps 1–2, which is used by the UI's
 * "login now" action.
 */
function ensure_speedup(api, account, password, session, options) {
	let opts = options || {};
	let paths = store.paths();
	let margin = (opts.margin != null) ? opts.margin : TOKEN_MARGIN;
	let base = session_valid(session, account, password) ? session : new_session(account, password);
	let force = opts.force_password === true;

	if (!force && token_live(base.speedup, margin))
		return { ok: true, kind: 'ok', session: base, changed: false, error: '', reused: 'speedup' };

	if (!force) {
		let xl = (type(base.xluser) == 'object') ? base.xluser : null;

		if (xl != null && !token_live(xl, REFRESH_MARGIN) && xl.refresh_token != '') {
			let refreshed = refresh_xluser(api, xl.refresh_token);

			if (refreshed.ok) {
				let old_refresh = xl.refresh_token;
				apply_xluser_tokens(base, refreshed.data, old_refresh);
				xl = base.xluser;
			}
			else if (refreshed.kind == 'network' || refreshed.kind == 'timeout') {
				return failure(refreshed, base);
			}
			else {
				base.xluser = null;
				base.speedup = null;
				xl = null;
			}
		}

		if (xl != null && token_live(xl, REFRESH_MARGIN)) {
			let authorized = authorize_speedup(api, xl.access_token);

			if (authorized.ok) {
				apply_speedup_token(base, authorized.data);
				if (base.speedup.access_token == '') {
					base.xluser = null;
					base.speedup = null;
				}
				else {
					let save_error = save(paths, base);
					if (save_error)
						return save_error;

					return { ok: true, kind: 'ok', session: base, changed: true, error: '', reused: 'authorize' };
				}
			}
			else if (authorized.kind == 'network' || authorized.kind == 'timeout') {
				return failure(authorized, base);
			}
			else {
				base.xluser = null;
				base.speedup = null;
			}
		}
	}

	if (as_string(password) == '')
		return failure({ kind: 'auth', error: 'password is required' }, base);

	return password_login(api, account, password, base, { new_device: opts.new_device });
}

function clear_speedup_token(session) {
	if (type(session) == 'object')
		session.speedup = null;
}

function clear_auth(session) {
	if (type(session) == 'object') {
		session.xluser = null;
		session.speedup = null;
	}
}

export {
	fingerprint, new_session, session_valid, token_live,
	password_login, ensure_speedup, clear_speedup_token, clear_auth
};
