'use strict';

import { popen } from 'fs';
import { connect } from 'ubus';
import { cursor } from 'uci';
import * as api from 'api';
import * as auth from 'auth';
import * as runner from 'runner';
import * as store from 'store';
import {
	as_string, current_pid, parse_bool, parse_uint, trim
} from 'util';

const VERSION = '2.0.1';

function defaults() {
	return {
		enabled: false,
		account: '',
		password: '',
		network: 'wan',
		keepalive: 5,
		timeout: 20,
		logging: true,
		verbose: false
	};
}

function load_config() {
	let cfg = defaults();

	try {
		let c = cursor();
		let general = c.get_all('xlnetacc', 'general');

		c.unload();

		if (type(general) != 'object')
			return cfg;

		cfg.enabled = parse_bool(general.enabled);
		cfg.account = trim(as_string(general.account));
		cfg.password = as_string(general.password);
		cfg.network = trim(as_string(general.network));
		cfg.keepalive = parse_uint(general.keepalive, 5, 1, 60);
		cfg.timeout = parse_uint(general.timeout, 20, 5, 120);
		cfg.logging = (general.logging == null) ? true : parse_bool(general.logging);
		cfg.verbose = parse_bool(general.verbose);

		if (!match(cfg.network, /^[A-Za-z0-9_.-]+$/))
			cfg.network = 'wan';
	}
	catch (e) {
		return cfg;
	}

	return cfg;
}

function get_wan_ip(network) {
	let conn = null;
	let address = '';

	try {
		conn = connect();
		let status = conn.call('network.interface.' + network, 'status');

		if (type(status) == 'object') {
			let addresses = status['ipv4-address'];

			if (type(addresses) == 'array') {
				for (let i = 0; i < length(addresses); i++) {
					let item = addresses[i];

					if (type(item) == 'object' && type(item.address) == 'string' &&
					    item.address != '' && item.address != '0.0.0.0') {
						address = item.address;
						break;
					}
				}
			}
		}
	}
	catch (e) {
	}

	/*
	 * Each connect() consumes one ubusd client slot. Always release it,
	 * including on error paths, otherwise a long-running daemon leaks one
	 * descriptor per cycle until ubusd cannot accept new clients (LuCI then
	 * fails with "Failed to connect to ubus" / a render exception).
	 */
	if (conn != null) {
		try {
			conn.disconnect();
		}
		catch (e) {
		}
	}

	return address;
}

function emit(value) {
	print(sprintf('%J', value) + '\n');
}

function stop_service() {
	let handle = popen('/etc/init.d/xlnetacc stop >/dev/null 2>&1', 'r');

	if (handle) {
		handle.read('all');
		handle.close();
	}
}

function create_runtime_api(config) {
	return api.create_api({
		timeout: config.timeout,
		bind_ip: get_wan_ip(config.network)
	});
}

function failure_json(result) {
	let out = {
		ok: false,
		kind: as_string(result.kind, 'error'),
		error: as_string(result.error, 'unknown error')
	};

	if (result.captcha_url != null)
		out.captcha_url = result.captcha_url;

	return out;
}

function login_summary(session, api_obj) {
	let out = { ok: true, message: '登录成功' };

	if (type(session) != 'object' || type(session.speedup) != 'object')
		return out;

	let user_id = as_string(session.speedup.user_id);
	let token = as_string(session.speedup.access_token);
	let deviceid = as_string(session.deviceid);

	out.user_id = user_id;

	let uq = api.get_user_query(api_obj, token, user_id, deviceid);

	if (uq.ok && type(uq.data) == 'object') {
		out.is_vip = uq.data.is_vip;
		out.expire_time = as_string(uq.data.expire_time || uq.data.exipre_time);
		out.bound_lan = as_string(uq.data.bound_lan);
		out.current_lan = as_string(uq.data.current_lan);
		out.same_lan = uq.data.is_current_lan_equal_to_bound_lan;
	}

	return out;
}

function cmd_login(args) {
	let config = load_config();

	if (config.account == '' || config.password == '') {
		emit({ ok: false, kind: 'config', error: '请先填写迅雷账号和密码' });
		return 1;
	}

	let paths = store.paths();
	let api_obj = create_runtime_api(config);
	let session = store.load_session(paths);
	let result = auth.password_login(api_obj, config.account, config.password, session, {
		force_password: true
	});

	if (!result.ok) {
		emit(failure_json(result));
		return 1;
	}

	let out = login_summary(result.session, api_obj);
	emit(out);
	return 0;
}

function best_effort_close(api_obj, config, session, force) {
	if (type(session) != 'object')
		return { ok: true, kind: 'ok', skipped: true, error: '' };

	let closed = runner.close_session(api_obj, session);

	if (closed.skipped && !force)
		return closed;

	if (closed.skipped || (!closed.ok && closed.kind == 'auth')) {
		let ensured = auth.ensure_speedup(api_obj, config.account, config.password, session);

		if (ensured.ok && type(ensured.session) == 'object')
			closed = runner.close_session(api_obj, ensured.session);
		else
			return {
				ok: false,
				kind: ensured.kind || 'auth',
				error: ensured.error || 'unable to re-authorize for closing speed-up'
			};
	}

	return closed;
}

function write_logged_out_state(paths) {
	let state = runner.new_state();

	state.running = false;
	state.phase = 'stopped';
	state.login.state = 'offline';
	state.speedup.state = 'inactive';
	state.speedup.message = '已注销';
	store.write_status(paths, state);
}

function cmd_logout() {
	let config = load_config();
	let paths = store.paths();

	if (store.daemon_running(paths))
		stop_service();

	let session = store.load_session(paths);
	let api_obj = create_runtime_api(config);
	let closed = best_effort_close(api_obj, config, session, true);

	store.clear_session(paths);
	write_logged_out_state(paths);

	let out = {
		ok: true,
		message: closed.ok ? '账号已注销，提速已关闭' : '账号已注销，但关闭提速失败',
		closed: closed.ok,
		session_cleared: true
	};

	if (!closed.ok)
		out.warning = as_string(closed.error, 'unknown error');

	emit(out);
	return 0;
}

function cmd_close() {
	let config = load_config();
	let paths = store.paths();
	let session = store.load_session(paths);
	let api_obj = create_runtime_api(config);
	let closed = best_effort_close(api_obj, config, session, true);

	emit(closed);
	return closed.ok ? 0 : 1;
}

function effective_state(paths) {
	let state = store.read_status(paths, runner.new_state());
	let running = store.daemon_running(paths);

	state.running = running;

	if (!running && state.phase != 'stopped') {
		state.phase = 'stopped';

		if (state.speedup.state == 'active' || state.speedup.state == 'opening')
			state.speedup.state = 'inactive';
	}
	else if (running && state.phase == 'idle') {
		state.phase = 'starting';
	}

	return state;
}

function cmd_status() {
	let paths = store.paths();
	let state = effective_state(paths);

	state.daemon_running = store.daemon_running(paths);
	emit(state);
	return 0;
}

function daemon_log(paths, config, level, message) {
	store.log_line(paths, config.logging, message, level);
}

function sleep_until(seconds, is_stopping) {
	let deadline = time() + seconds;

	while (!is_stopping() && time() < deadline)
		sleep(250);
}

function daemon_main() {
	let config = load_config();
	let paths = store.paths();
	let state = runner.new_state();
	let pid = current_pid();

	store.ensure_dir(paths.runtime, 0x1c0);

	let previous_pid = store.read_pid(paths);

	if (previous_pid != null && previous_pid != pid && store.is_pid_running(previous_pid)) {
		print(sprintf('xlnetacc: daemon already running (pid %d)\n', previous_pid));
		return 1;
	}

	state.running = true;
	state.pid = pid;
	state.started_at = time();
	state.phase = 'starting';

	if (!config.enabled) {
		state.running = false;
		state.phase = 'stopped';
		store.write_status(paths, state);
		return 0;
	}

	if (config.account == '' || config.password == '') {
		state.running = false;
		state.phase = 'error';
		state.login.state = 'error';
		state.login.message = '账号或密码为空';
		state.last_error = '账号或密码为空';
		state.speedup.state = 'error';
		state.speedup.message = state.last_error;
		store.write_status(paths, state);
		daemon_log(paths, config, 'error', '未配置账号或密码，迅雷快鸟服务无法启动');
		return 1;
	}

	let stopping = false;

	function request_stop() {
		stopping = true;
	}

	signal('TERM', request_stop);
	signal('INT', request_stop);
	signal('QUIT', request_stop);
	signal('HUP', request_stop);

	let session = store.load_session(paths);
	let api_obj = api.create_api({
		timeout: config.timeout,
		bind_ip: ''
	});
	let ctx = {
		api: api_obj,
		config: config,
		paths: paths,
		state: state,
		session: session,
		pid: pid,
		get_wan_ip: function() { return get_wan_ip(config.network); },
		sleep_seconds: function(seconds) { sleep_until(seconds, function() { return stopping; }); },
		stop_requested: function() { return stopping; }
	};

	store.write_pid(paths);
	store.write_status(paths, state);
	daemon_log(paths, config, 'info', sprintf('迅雷快鸟服务启动（接口 %s，检查间隔 %d 分钟）',
		config.network, config.keepalive));

	while (!stopping) {
		let delay = 30;

		try {
			delay = runner.run_cycle(ctx);
		}
		catch (e) {
			state = runner.state_for(ctx);
			state.phase = 'error';
			state.last_error = '内部错误：' + as_string(e);
			state.speedup.state = 'error';
			state.speedup.message = state.last_error;
			state.running = true;
			daemon_log(paths, config, 'error', state.last_error);
			runner.write_state(ctx, 30);
			delay = 30;
		}

		if (stopping)
			break;

		let wait = parse_uint(delay, 30, 1, 3600);
		sleep_until(wait, function() { return stopping; });
	}

	let closed = { ok: true, skipped: true, error: '' };

	try {
		if (type(ctx.session) == 'object')
			closed = best_effort_close(api_obj, config, ctx.session,
				state.speedup.state == 'active' || state.speedup.state == 'opening');
	}
	catch (e) {
		closed = { ok: false, kind: 'local', error: as_string(e) };
	}

	runner.mark_stopped(ctx, closed);
	store.remove_pid(paths);

	if (!closed.ok)
		daemon_log(paths, config, 'warn', '服务停止时关闭提速失败：' + as_string(closed.error, 'unknown error'));
	else
		daemon_log(paths, config, 'info', '迅雷快鸟服务已停止');

	return 0;
}

function usage() {
	print('Usage: xlnetacc <daemon|login|logout|close|status|version|help>\n');
	print('  daemon   run the background supervisor\n');
	print('  login    validate credentials and refresh the saved session\n');
	print('  logout   stop daemon if needed, close speedup and clear the session\n');
	print('  close    close speedup using the current session\n');
	print('  status   print status JSON\n');
	print('  version  print version\n');
}

function main() {
	let argv = ARGV;
	let command = as_string(argv[0], 'help');

	switch (command) {
	case '--start':
	case '--daemon':
		command = 'daemon';
		break;
	case '--login':
		command = 'login';
		break;
	case '--logout':
		command = 'logout';
		break;
	case '--close':
	case '--stop':
		command = 'close';
		break;
	case '--status':
		command = 'status';
		break;
	}

	switch (command) {
	case 'daemon':
		return daemon_main();
	case 'login':
		return cmd_login(argv);
	case 'logout':
		return cmd_logout();
	case 'close':
		return cmd_close();
	case 'status':
		return cmd_status();
	case 'version':
		print('xlnetacc ' + VERSION + '\n');
		return 0;
	case 'help':
	case '--help':
	case '-h':
		usage();
		return 0;
	default:
		usage();
		return 2;
	}
}

let exit_code = main();
if (exit_code != null)
	exit(exit_code);
