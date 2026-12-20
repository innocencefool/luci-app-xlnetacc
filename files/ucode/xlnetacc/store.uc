'use strict';

import { chmod, mkdir, readfile, rename, stat, unlink, writefile } from 'fs';
import { as_string, current_pid, parse_json, parse_uint, trim } from 'util';

const LOG_MAX_BYTES = 262144;
const LOG_KEEP_LINES = 500;

function env_path(name, fallback) {
	let value = trim(getenv(name));
	return (value != '') ? value : fallback;
}

function paths() {
	let runtime = env_path('XLNETACC_RUNTIME_DIR', '/var/run/xlnetacc');

	return {
		runtime: runtime,
		status: env_path('XLNETACC_STATUS_FILE', runtime + '/status.json'),
		pid: env_path('XLNETACC_PID_FILE', runtime + '/daemon.pid'),
		session: env_path('XLNETACC_SESSION_FILE', '/etc/xlnetacc/session.json'),
		log: env_path('XLNETACC_LOG_FILE', '/var/log/xlnetacc.log')
	};
}

function ensure_dir(path, mode) {
	if (stat(path))
		return true;

	mkdir(path);
	chmod(path, mode);
	return true;
}

function ensure_parent(path, mode) {
	let parent = replace(path, /\/[^\/]*$/, '');

	if (parent != '' && parent != path)
		ensure_dir(parent, mode);
}

function read_json(path, fallback) {
	let raw = readfile(path);

	if (type(raw) != 'string')
		return fallback;

	let parsed = parse_json(raw, null);
	return (parsed == null) ? fallback : parsed;
}

function write_json(path, value, mode) {
	let text = sprintf('%J', value) + '\n';

	try {
		ensure_parent(path, 0x1c0);
		let tmp = path + '.tmp';

		writefile(tmp, text);
		chmod(tmp, mode || 0x180);
		rename(tmp, path);
		chmod(path, mode || 0x180);
		return true;
	}
	catch (e) {
		return false;
	}
}

function load_session(paths) {
	let value = read_json(paths.session, null);

	if (type(value) != 'object' || type(value.version) != 'int' || value.version != 1)
		return null;

	return value;
}

function save_session(paths, session) {
	ensure_parent(paths.session, 0x1c0);
	return write_json(paths.session, session, 0x180);
}

function clear_session(paths) {
	try {
		unlink(paths.session);
	}
	catch (e) {
	}
}

function read_status(paths, fallback) {
	let value = read_json(paths.status, null);

	if (type(value) != 'object')
		return fallback;

	return value;
}

function write_status(paths, status) {
	return write_json(paths.status, status, 0x1a4);
}

function write_pid(paths) {
	let pid = current_pid();

	if (pid == null)
		return null;

	ensure_parent(paths.pid, 0x1c0);
	writefile(paths.pid, sprintf('%d\n', pid));
	chmod(paths.pid, 0x1a4);
	return pid;
}

function read_pid(paths) {
	let raw = readfile(paths.pid);

	if (type(raw) != 'string')
		return null;

	return parse_uint(trim(raw), null, 1, 2147483647);
}

function remove_pid(paths) {
	try {
		unlink(paths.pid);
	}
	catch (e) {
	}
}

function is_pid_running(pid) {
	if (pid == null)
		return false;

	let cmdline = readfile(sprintf('/proc/%d/cmdline', pid));

	if (type(cmdline) != 'string' || cmdline == '')
		return false;

	return (index(cmdline, 'xlnetacc') >= 0 || index(cmdline, 'cli.uc') >= 0);
}

function daemon_running(paths) {
	return is_pid_running(read_pid(paths));
}

function format_timestamp(epoch) {
	let t = localtime((epoch == null) ? time() : epoch);

	return sprintf('%04d-%02d-%02d %02d:%02d:%02d',
		t.year, t.mon, t.mday, t.hour, t.min, t.sec);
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

function rotate_log(path) {
	let info = stat(path);

	if (!info || (info.size || 0) <= LOG_MAX_BYTES)
		return;

	let text = readfile(path);

	if (type(text) != 'string')
		return;

	let kept = tail_lines(text, LOG_KEEP_LINES);

	if (kept != '')
		write_json_raw(path, kept + '\n');
}

function write_json_raw(path, text) {
	try {
		writefile(path + '.tmp', text);
		chmod(path + '.tmp', 0x1a4);
		rename(path + '.tmp', path);
	}
	catch (e) {
	}
}

/**
 * Append a line to the client log. The log is best-effort and never allowed
 * to break the daemon.
 */
function log_line(paths, logging, message, level) {
	if (!logging)
		return;

	try {
		let line = format_timestamp() + ' [' + as_string(level || 'info') + '] ' + as_string(message);

		ensure_parent(paths.log, 0x1c0);
		rotate_log(paths.log);

		let old = readfile(paths.log);

		if (type(old) != 'string')
			old = '';

		write_json_raw(paths.log, old + line + '\n');
	}
	catch (e) {
	}
}

function read_log(paths, count) {
	let n = parse_uint(count, 200, 1, 2000);
	let text = readfile(paths.log);

	if (type(text) != 'string')
		return '';

	return tail_lines(text, n);
}

export {
	paths, ensure_dir, ensure_parent, read_json, write_json,
	load_session, save_session, clear_session, read_status, write_status,
	write_pid, read_pid, remove_pid, is_pid_running, daemon_running,
	format_timestamp, tail_lines, log_line, read_log
};
