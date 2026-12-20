#!/usr/bin/ucode

'use strict';

import { popen, readfile } from 'fs';
import { cursor } from 'uci';

const RUNTIME_DIR = '/var/run/xlnetacc';
const STATUS_FILE = RUNTIME_DIR + '/status.json';
const PID_FILE = RUNTIME_DIR + '/daemon.pid';
const LOG_FILE = '/var/log/xlnetacc.log';
const CLI = '/usr/bin/xlnetacc';

function parse_json(text, fallback) {
	if (type(text) != 'string' || text == '')
		return fallback;

	try {
		let value = json(text);
		return (value == null) ? fallback : value;
	}
	catch (e) {
		return fallback;
	}
}

function trim_text(value) {
	return replace((value == null) ? '' : '' + value, /^\s+|\s+$/g, '');
}

function empty_status() {
	return {
		version: 1,
		running: false,
		phase: 'stopped',
		last_error: '',
		login: { state: 'offline', user_id: '', message: '' },
		vip: {
			is_vip: null, is_exp: null, expire_time: '',
			bound_lan: '', current_lan: '', bound_user: '', current_user: '', same_lan: null
		},
		speedup: {
			state: 'inactive', message: '',
			basic_down: null, target_down: null, basic_up: null, target_up: null,
			isp: '', region: '', lan: '', lease_start: '', lease_end: ''
		}
	};
}

function read_pid() {
	let raw = readfile(PID_FILE);

	if (type(raw) != 'string')
		return null;

	let text = trim_text(raw);

	if (!match(text, /^[0-9]+$/))
		return null;

	return int(text);
}

function daemon_running() {
	let pid = read_pid();

	if (pid == null || pid <= 0)
		return false;

	let cmdline = readfile(sprintf('/proc/%d/cmdline', pid));

	if (type(cmdline) != 'string' || cmdline == '')
		return false;

	return (index(cmdline, 'xlnetacc') >= 0 || index(cmdline, 'cli.uc') >= 0);
}

function uci_enabled() {
	try {
		let c = cursor();
		let value = c.get('xlnetacc', 'general', 'enabled');
		c.unload();
		return value == '1' || value == 'true' || value == 'yes' || value == 'on';
	}
	catch (e) {
		return false;
	}
}

function set_enabled(enabled) {
	try {
		let c = cursor();
		c.set('xlnetacc', 'general', 'enabled', enabled ? '1' : '0');
		c.commit('xlnetacc');
		c.unload();
		return true;
	}
	catch (e) {
		return false;
	}
}

function init_action(action) {
	return system(['/etc/init.d/xlnetacc', action]);
}

function init_background(action) {
	/* Scheduled in the background so the RPC returns before the page reloads. */
	return system('/etc/init.d/xlnetacc ' + action + ' >/dev/null 2>&1 &');
}

function run_cli_json(command) {
	let handle = popen(CLI + ' ' + command + ' 2>/dev/null', 'r');

	if (!handle)
		return { ok: false, kind: 'local', error: '无法执行客户端命令' };

	let output = handle.read('all');
	handle.close();

	let result = parse_json(output, null);

	if (type(result) != 'object')
		return { ok: false, kind: 'protocol', error: '客户端命令未返回有效结果' };

	return result;
}

function tail_lines(text, count) {
	if (type(text) != 'string' || text == '')
		return '';

	let all = split(replace(text, /\n$/, ''), '\n');
	let start = length(all) - count;

	if (start < 0)
		start = 0;

	let out = [];

	for (let i = start; i < length(all); i++)
		push(out, all[i]);

	return join('\n', out);
}

const methods = {
	status: {
		call: function() {
			let state = parse_json(readfile(STATUS_FILE), null);

			if (type(state) != 'object')
				state = empty_status();

			let running = daemon_running();
			let enabled = uci_enabled();

			state.running = running;
			state.enabled = enabled;

			if (!running) {
				state.phase = 'stopped';

				if (type(state.speedup) == 'object' &&
				    (state.speedup.state == 'active' || state.speedup.state == 'opening'))
					state.speedup.state = 'inactive';
			}
			else if (state.phase == 'idle' || state.phase == null) {
				state.phase = 'starting';
			}

			return state;
		}
	},

	read_log: {
		args: { lines: 0 },
		call: function(request) {
			let count = 200;
			let requested = (type(request.args) == 'object') ? request.args.lines : null;

			if (type(requested) == 'int' && requested > 0) {
				count = requested;

				if (count > 2000)
					count = 2000;
			}

			let text = readfile(LOG_FILE);

			return { log: tail_lines((type(text) == 'string') ? text : '', count) };
		}
	},

	apply: {
		call: function() {
			let enabled = uci_enabled();
			let result = { ok: true, enabled: enabled };

			if (enabled) {
				result.enable_code = init_action('enable');
				result.apply_code = init_background('restart');
			}
			else {
				result.disable_code = init_action('disable');
				result.stop_code = init_background('stop');
			}

			return result;
		}
	},

	login: {
		args: { account: '', password: '' },
		call: function(request) {
			let result;
			let args = (type(request.args) == 'object') ? request.args : {};
			let account = trim_text(args.account);
			let password = (args.password == null) ? '' : '' + args.password;

			try {
				let c = cursor();

				if (account == '')
					account = trim_text(c.get('xlnetacc', 'general', 'account'));

				if (password == '')
					password = '' + (c.get('xlnetacc', 'general', 'password') || '');

				if (account == '' || password == '') {
					c.unload();
					return { ok: false, kind: 'config', error: '请先填写迅雷账号和密码' };
				}

				/* Persist the submitted credentials before the CLI reads UCI. */
				c.set('xlnetacc', 'general', 'account', account);
				c.set('xlnetacc', 'general', 'password', password);
				c.commit('xlnetacc');
				c.unload();
			}
			catch (e) {
				return { ok: false, kind: 'config', error: '读取配置失败' };
			}

			/* Stop an existing daemon first so login and daemon never race. */
			init_action('stop');

			result = run_cli_json('login');

			if (result.ok === true) {
				set_enabled(true);
				init_action('enable');
				let start_code = init_action('start');
				result.enabled = true;
				result.started = true;
				result.start_code = start_code;
			}
			else {
				result.enabled = uci_enabled();
				result.started = false;
			}

			return result;
		}
	},

	logout: {
		call: function() {
			init_action('stop');

			let result = run_cli_json('logout');

			set_enabled(false);
			init_action('disable');

			if (type(result) != 'object')
				result = { ok: true };

			result.enabled = false;
			return result;
		}
	}
};

return { 'luci.xlnetacc': methods };
