'use strict';

import * as auth from 'auth';
import {
	close_speedup, get_check_status, get_user_query, open_speedup
} from 'api';
import * as store from 'store';
import { as_string, parse_uint, trim } from 'util';

function now() {
	return time();
}

function is_true(value) {
	return value === true || value === 1 || value === '1' || value === 'true' || value === 'on';
}

function is_false(value) {
	return value === false || value === 0 || value === '0' || value === 'false' || value === 'off';
}

function int_or_null(value) {
	if (type(value) == 'int')
		return value;

	if (type(value) == 'double')
		return int(value);

	if (type(value) == 'string' && match(trim(value), /^-?[0-9]+$/))
		return int(trim(value));

	return null;
}

function new_state() {
	let timestamp = now();

	return {
		version: 1,
		running: false,
		phase: 'idle',
		pid: null,
		started_at: null,
		updated_at: timestamp,
		next_check_at: null,
		last_success_at: null,
		last_error: '',
		network: {
			interface: '',
			bind_ip: ''
		},
		login: {
			state: 'offline',
			user_id: '',
			group: [],
			message: ''
		},
		vip: {
			is_vip: null,
			is_exp: null,
			expire_time: '',
			bound_lan: '',
			current_lan: '',
			bound_user: '',
			current_user: '',
			same_lan: null
		},
		speedup: {
			state: 'inactive',
			message: '',
			basic_down: null,
			target_down: null,
			basic_up: null,
			target_up: null,
			isp: '',
			region: '',
			lan: '',
			lease_start: '',
			lease_end: '',
			opened_at: null
		}
	};
}

function state_for(ctx) {
	if (type(ctx.state) != 'object')
		ctx.state = new_state();

	return ctx.state;
}

function ctx_paths(ctx) {
	return (type(ctx.paths) == 'object') ? ctx.paths : store.paths();
}

function log(ctx, level, message) {
	let config = ctx.config || {};
	let text = as_string(message);

	if (text == '')
		return;

	if (level == 'debug' && !is_true(config.verbose))
		return;

	if (type(ctx.log) == 'function') {
		ctx.log(level, text);
		return;
	}

	store.log_line(ctx_paths(ctx), is_true(config.logging), text, level);
}

function write_state(ctx, delay) {
	let state = state_for(ctx);

	state.updated_at = now();

	if (delay != null) {
		state.next_check_at = now() + delay;
		state.running = true;
	}

	store.write_status(ctx_paths(ctx), state);
}

function finish(ctx, delay) {
	write_state(ctx, delay);
	return delay;
}

function sleep_seconds(ctx, seconds) {
	if (type(ctx.sleep_seconds) == 'function')
		ctx.sleep_seconds(seconds);
	else
		sleep(seconds * 1000);
}

function stopping(ctx) {
	return (type(ctx.stop_requested) == 'function') ? ctx.stop_requested() === true : false;
}

function retry_delay(kind, ret) {
	if (kind == 'timeout' || kind == 'network')
		return 15;

	if (kind == 'captcha')
		return 300;

	if (kind == 'auth')
		return 120;

	if (kind == 'api' && (ret == 720 || ret == 11))
		return 300;

	if (kind == 'local' || kind == 'protocol')
		return 120;

	return 60;
}

function speedup_snapshot(data) {
	let source = (type(data) == 'object') ? data : {};
	let speed = (type(source.speed_data) == 'object') ? source.speed_data : {};

	return {
		basic_down: int_or_null(speed.basic_rate_down),
		target_down: int_or_null(speed.target_rate_down),
		basic_up: int_or_null(speed.basic_rate_up),
		target_up: int_or_null(speed.target_rate_up),
		isp: as_string(speed.isp),
		region: as_string(speed.region_code),
		lan: as_string(source.lan),
		ip_addr: as_string(source.ip_addr)
	};
}

function apply_active(ctx, cs_data, opened_now) {
	let state = state_for(ctx);
	let snapshot = speedup_snapshot(cs_data);
	let was_active = (state.speedup.state == 'active');

	state.phase = 'active';
	state.login.state = 'online';
	state.login.message = '';
	state.login.captcha_url = null;
	state.speedup.state = 'active';
	state.speedup.message = opened_now ? '提速已生效' : '当前宽带正在提速';
	state.speedup.basic_down = snapshot.basic_down;
	state.speedup.target_down = snapshot.target_down;
	state.speedup.basic_up = snapshot.basic_up;
	state.speedup.target_up = snapshot.target_up;
	state.speedup.isp = snapshot.isp;
	state.speedup.region = snapshot.region;
	state.speedup.lan = snapshot.lan || state.vip.current_lan || state.vip.bound_lan;
	state.last_error = '';
	state.last_success_at = now();

	if (opened_now) {
		if (snapshot.basic_down != null && snapshot.target_down != null)
			log(ctx, 'info', sprintf('提速成功，下行带宽 %d → %d Mbps', snapshot.basic_down, snapshot.target_down));
		else
			log(ctx, 'info', '提速成功');
	}
	else if (!was_active && ctx.announce_active !== false) {
		log(ctx, 'info', '检测到当前宽带已处于提速状态');
	}

	return was_active;
}

function apply_vip(ctx, uq, cs) {
	let state = state_for(ctx);
	let user = (type(uq) == 'object') ? uq : {};
	let check = (type(cs) == 'object') ? cs : {};
	let is_vip = null;
	let is_exp = null;

	if (user.is_vip != null)
		is_vip = is_true(user.is_vip);
	else if (check.is_vip != null)
		is_vip = is_true(check.is_vip);

	if (user.is_exp != null)
		is_exp = is_true(user.is_exp);
	else if (check.is_exp != null)
		is_exp = is_true(check.is_exp);

	let same_lan = null;

	if (user.is_current_lan_equal_to_bound_lan != null)
		same_lan = is_true(user.is_current_lan_equal_to_bound_lan);
	else if (user.bound_lan != null && user.current_lan != null)
		same_lan = (as_string(user.bound_lan) == as_string(user.current_lan));

	state.vip.is_vip = is_vip;
	state.vip.is_exp = is_exp;
	state.vip.expire_time = as_string(user.expire_time || user.exipre_time);
	state.vip.bound_lan = as_string(user.bound_lan);
	/* user_query calls the current broadband "lan"; v2 check_status may add current_lan. */
	state.vip.current_lan = as_string(user.current_lan || user.lan || check.lan);
	state.vip.bound_user = as_string(user.bound_lan_user);
	state.vip.current_user = as_string(user.current_lan_user);
	state.vip.same_lan = same_lan;

	state.speedup.isp = as_string((type(user.speed_data) == 'object') ? user.speed_data.isp : '');
	state.speedup.region = as_string((type(user.speed_data) == 'object') ? user.speed_data.region_code : '');
	state.speedup.lan = as_string(user.lan || check.lan || '');
}

function auth_failure(ctx, result) {
	let state = state_for(ctx);

	state.phase = 'error';
	state.login.state = 'error';
	state.login.message = result.error || 'authentication failed';
	state.speedup.state = 'error';
	state.speedup.message = result.error || 'authentication failed';
	state.last_error = result.error || 'authentication failed';

	if (result.kind == 'captcha' && result.captcha_url != null)
		state.login.captcha_url = result.captcha_url;
	else
		state.login.captcha_url = null;

	log(ctx, 'error', '登录失败：' + state.last_error);

	return finish(ctx, retry_delay(result.kind || 'error', result.ret));
}

/**
 * Execute one scheduling cycle:
 *   - validate WAN binding address
 *   - ensure/rotate credentials
 *   - query membership and actual speedup status
 *   - open speedup when inactive and poll for the state change
 * Returns the number of seconds until the next cycle.
 */
function run_cycle(ctx) {
	let state = state_for(ctx);
	let config = ctx.config || {};
	let api = ctx.api;

	state.running = true;
	state.pid = (ctx.pid == null) ? state.pid : ctx.pid;

	let ip = '';

	if (type(ctx.get_wan_ip) == 'function')
		ip = as_string(ctx.get_wan_ip());

	state.network.interface = as_string(config.network);
	state.network.bind_ip = ip;
	api.bind_ip = ip;

	if (ip == '') {
		state.phase = 'waiting_network';
		state.login.state = 'offline';
		state.speedup.state = 'inactive';
		state.speedup.message = '等待 WAN 接口就绪';
		state.last_error = sprintf('接口 %s 尚未获取 IPv4 地址', as_string(config.network, 'wan'));
		log(ctx, 'debug', state.last_error);
		return finish(ctx, 30);
	}

	state.phase = 'logging_in';
	write_state(ctx);
	let ensured = auth.ensure_speedup(api, config.account, config.password, ctx.session);

	if (type(ensured.session) == 'object')
		ctx.session = ensured.session;

	if (!ensured.ok)
		return auth_failure(ctx, ensured);

	state.login.captcha_url = null;
	write_state(ctx);

	let session = ctx.session;

	if (ensured.changed === true)
		log(ctx, 'info', '账号认证成功，已获取提速授权');

	if (type(session) != 'object' || type(session.speedup) != 'object') {
		return auth_failure(ctx, { kind: 'auth', error: 'session has no speedup authorization' });
	}

	let access_token = as_string(session.speedup.access_token);
	let user_id = as_string(session.speedup.user_id);
	let deviceid = as_string(session.deviceid);
	let state_login = state.login;

	state_login.state = 'online';
	state_login.user_id = user_id;
	state_login.message = '';

	let user_query = get_user_query(api, access_token, user_id, deviceid);

	if (!user_query.ok) {
		if (user_query.kind == 'auth') {
			auth.clear_speedup_token(session);
			state.last_error = '提速授权已失效，正在重新认证';
			log(ctx, 'debug', state.last_error);
			return finish(ctx, 1);
		}

		state.phase = 'error';
		state.last_error = user_query.error || '获取会员信息失败';
		log(ctx, 'error', '获取会员信息失败：' + state.last_error);
		state.speedup.message = state.last_error;
		return finish(ctx, retry_delay(user_query.kind, user_query.ret));
	}

	let check = get_check_status(api, access_token, user_id, deviceid);

	if (!check.ok) {
		if (check.kind == 'auth') {
			auth.clear_speedup_token(session);
			state.last_error = '提速授权已失效，正在重新认证';
			log(ctx, 'debug', state.last_error);
			return finish(ctx, 1);
		}

		state.phase = 'error';
		state.last_error = check.error || '查询宽带提速状态失败';
		log(ctx, 'error', '查询宽带提速状态失败：' + state.last_error);
		state.speedup.message = state.last_error;
		return finish(ctx, retry_delay(check.kind, check.ret));
	}

	let cs = (type(check.data) == 'object') ? check.data : {};
	let uq = (type(user_query.data) == 'object') ? user_query.data : {};

	apply_vip(ctx, uq, cs);

	if (is_true(cs.is_speedup)) {
		let was_active = (state.speedup.state == 'active');
		apply_active(ctx, cs, false);

		if (was_active)
			log(ctx, 'debug', sprintf('宽带仍处于提速状态（下行 %s Mbps）',
				as_string(state.speedup.target_down, '?')));

		let keepalive = parse_uint(config.keepalive, 5, 1, 60);
		return finish(ctx, keepalive * 60);
	}

	/* Not active: check eligibility from the membership query before opening. */
	let vip_ok = !is_false(state.vip.is_vip);
	let exp_ok = !is_true(state.vip.is_exp);

	if (!vip_ok || !exp_ok) {
		state.phase = 'inactive';
		state.speedup.state = 'unavailable';
		state.speedup.message = !vip_ok ? '账号没有有效的快鸟会员' : '快鸟会员已到期';
		state.last_error = state.speedup.message;
		log(ctx, 'warn', state.speedup.message);
		let keepalive = parse_uint(config.keepalive, 5, 1, 60);
		return finish(ctx, keepalive * 60);
	}

	if (is_false(state.vip.same_lan)) {
		state.phase = 'error';
		state.speedup.state = 'error';
		state.speedup.message = sprintf('当前宽带 %s 与绑定宽带 %s 不一致',
			as_string(state.vip.current_lan, '?'), as_string(state.vip.bound_lan, '?'));
		state.last_error = state.speedup.message;
		log(ctx, 'error', state.speedup.message);
		return finish(ctx, 300);
	}

	state.phase = 'opening';
	state.speedup.state = 'opening';
	state.speedup.message = '正在发送提速请求';
	write_state(ctx);

	let opened = open_speedup(api, access_token, user_id, deviceid, '');

	if (!opened.ok) {
		if (opened.kind == 'auth') {
			auth.clear_speedup_token(session);
			state.last_error = '提速授权已失效，正在重新认证';
			log(ctx, 'debug', state.last_error);
			return finish(ctx, 1);
		}

		state.phase = 'error';
		state.speedup.state = 'error';
		state.speedup.message = opened.error || '提速请求失败';
		state.last_error = '提速失败：' + state.speedup.message;
		log(ctx, 'error', state.last_error);
		return finish(ctx, retry_delay(opened.kind, opened.ret));
	}

	log(ctx, 'info', '提速请求已受理，等待生效');

	let last_check = null;
	let active = false;

	for (let attempt = 0; attempt < 10; attempt++) {
		if (stopping(ctx))
			break;

		sleep_seconds(ctx, 3);

		if (stopping(ctx))
			break;

		let polled = get_check_status(api, access_token, user_id, deviceid);

		if (polled.ok && is_true((type(polled.data) == 'object') ? polled.data.is_speedup : false)) {
			last_check = (type(polled.data) == 'object') ? polled.data : {};
			active = true;
			break;
		}

		if (!polled.ok && polled.kind == 'auth') {
			auth.clear_speedup_token(session);
			state.last_error = '提速授权已失效，正在重新认证';
			log(ctx, 'debug', state.last_error);
			return finish(ctx, 1);
		}
	}

	if (active) {
		state.speedup.opened_at = now();
		apply_active(ctx, last_check, true);
		let keepalive = parse_uint(config.keepalive, 5, 1, 60);
		return finish(ctx, keepalive * 60);
	}

	state.phase = 'error';
	state.speedup.state = 'error';
	state.speedup.message = '提速请求已受理，但宽带尚未生效';
	state.last_error = state.speedup.message;
	log(ctx, 'warn', state.speedup.message);
	return finish(ctx, 15);
}

/**
 * Best-effort close used by daemon shutdown and the logout command.
 */
function close_session(api, session, deviceid, user_id, access_token) {
	if (type(session) != 'object' || type(session.speedup) != 'object')
		return { ok: true, kind: 'ok', skipped: true, error: '' };

	let token = as_string(access_token || session.speedup.access_token);
	let id = as_string(user_id || session.speedup.user_id);
	let device = as_string(deviceid || session.deviceid);

	if (token == '' || id == '' || device == '')
		return { ok: true, kind: 'ok', skipped: true, error: '' };

	return close_speedup(api, token, id, device);
}

function mark_stopped(ctx, close_result) {
	let state = state_for(ctx);

	state.running = false;
	state.phase = 'stopped';
	state.speedup.state = 'inactive';
	state.speedup.message = '服务已停止';
	state.login.state = 'offline';
	state.next_check_at = null;
	state.updated_at = now();

	if (close_result && !close_result.ok && !close_result.skipped)
		state.last_error = '关闭提速失败：' + as_string(close_result.error, 'unknown error');
	else
		state.last_error = '';

	store.write_status(ctx_paths(ctx), state);
}

export {
	new_state, run_cycle, close_session, mark_stopped, apply_active, apply_vip,
	auth_failure, retry_delay, is_true, write_state, log, state_for
};
