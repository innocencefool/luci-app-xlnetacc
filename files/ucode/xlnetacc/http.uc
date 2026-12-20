'use strict';

import { chmod, mkdir, popen, readfile, stat, unlink, writefile } from 'fs';
import { as_string, parse_json, random_hex, shellquote, trim } from 'util';

let request_counter = 0;
let runtime_dir_ready = false;
let instance_id = null;

function runtime_dir() {
	return trim(getenv('XLNETACC_RUNTIME_DIR')) || '/var/run/xlnetacc';
}

function ensure_runtime_dir() {
	if (runtime_dir_ready)
		return true;

	let dir = runtime_dir();

	if (!stat(dir)) {
		mkdir(dir);
		chmod(dir, 0x1c0); /* 0700 */
	}

	if (!stat(dir))
		return false;

	runtime_dir_ready = true;
	return true;
}

function curl_binary() {
	return trim(getenv('XLNETACC_CURL')) || '/usr/bin/curl';
}

function config_quote(value) {
	return '"' + replace(replace(as_string(value), '\\', '\\\\'), '"', '\\"') + '"';
}

function temp_path(kind) {
	if (instance_id == null)
		instance_id = random_hex(4) || sprintf('%x', time());

	request_counter++;
	return sprintf('%s/http-%s-%d-%s', runtime_dir(), instance_id, request_counter, kind);
}

function remove_quietly(path) {
	if (path == null)
		return;

	try {
		unlink(path);
	}
	catch (e) {
	}
}

function error_result(message, http_status, raw, exit_code) {
	return {
		ok: false,
		http_status: http_status || 0,
		data: null,
		raw: raw || '',
		error: message || 'HTTP transport error',
		curl_exit: (exit_code == null) ? null : exit_code
	};
}

function do_request(options, cleanup) {
	let url = trim(options.url);
	let method = trim(options.method || 'GET');
	let timeout = int(options.timeout || 20);

	if (timeout < 1 || timeout > 300)
		timeout = 20;

	if (url == '' || !match(url, /^https?:\/\//))
		return error_result('invalid URL', 0, '', null);

	if (!ensure_runtime_dir())
		return error_result('unable to create runtime directory', 0, '', null);

	let cfg_path = temp_path('cfg');
	let out_path = temp_path('out');
	let err_path = temp_path('err');
	push(cleanup, cfg_path, out_path, err_path);

	let headers = options.headers || {};
	let body_text = null;
	let body_path = null;

	if (options.body != null) {
		if (type(options.body) == 'object' || type(options.body) == 'array')
			body_text = sprintf('%J', options.body);
		else
			body_text = as_string(options.body);
	}

	let lines = [
		'silent',
		'show-error',
		'compressed',
		'connect-timeout = ' + config_quote(sprintf('%d', (timeout < 10) ? timeout : 10)),
		'max-time = ' + config_quote(sprintf('%d', timeout)),
		'url = ' + config_quote(url),
		'output = ' + config_quote(out_path),
		'stderr = ' + config_quote(err_path),
		'write-out = "%{http_code}"'
	];

	if (options.bind_ip != null && trim(options.bind_ip) != '')
		push(lines, 'interface = ' + config_quote(trim(options.bind_ip)));

	if (method != 'GET')
		push(lines, 'request = ' + config_quote(method));

	let has_content_type = false;

	for (let name in headers) {
		let value = as_string(headers[name]);

		if (trim(name) == '' || match(name, /[\r\n:]/) || match(value, /[\r\n]/))
			return error_result('invalid request header', 0, '', null);

		if (name == 'Content-Type')
			has_content_type = true;

		push(lines, 'header = ' + config_quote(name + ': ' + value));
	}

	if (body_text != null) {
		body_path = temp_path('body');
		push(cleanup, body_path);
		writefile(body_path, body_text);
		chmod(body_path, 0x180); /* 0600 */
		push(lines, 'data-binary = ' + config_quote('@' + body_path));

		if (!has_content_type)
			push(lines, 'header = ' + config_quote('Content-Type: application/json'));
	}

	writefile(cfg_path, join('\n', lines) + '\n');
	chmod(cfg_path, 0x180); /* 0600 */

	let handle = popen(shellquote(curl_binary()) + ' --config ' + shellquote(cfg_path), 'r');

	if (!handle)
		return error_result('failed to start curl', 0, '', null);

	let status_text = handle.read('all');
	let exit_code = handle.close();
	let raw = readfile(out_path);
	let stderr = readfile(err_path);

	if (type(raw) != 'string')
		raw = '';

	if (type(stderr) != 'string')
		stderr = '';

	let http_status = match(trim(status_text), /^[0-9]{3}$/) ? int(trim(status_text)) : 0;

	if (exit_code != 0 || http_status == 0) {
		let message = trim(stderr);

		if (message == '')
			message = (exit_code != 0)
				? sprintf('curl exited with code %d', exit_code)
				: 'no HTTP response';

		return error_result(message, http_status, raw, exit_code);
	}

	return {
		ok: true,
		http_status: http_status,
		data: parse_json(raw, null),
		raw: raw,
		error: '',
		curl_exit: exit_code
	};
}

/**
 * Execute a single HTTP(S) request through curl.
 *
 * Request bodies, headers and cookies are passed via a mode-0600 config file
 * and temporary files instead of command line arguments so that secrets are
 * not exposed in the process list.
 *
 * @param {Object} opts
 * @param {string} opts.method  HTTP method (default GET)
 * @param {string} opts.url     Absolute HTTP(S) URL
 * @param {Object} [opts.headers] Request headers
 * @param {Object|string} [opts.body] JSON object/array or raw string
 * @param {number} [opts.timeout] Total timeout in seconds (default 20)
 * @param {string} [opts.bind_ip] Optional source IP to bind
 * @returns {Object} { ok, http_status, data, raw, error, curl_exit }
 */
function http_request(opts) {
	let options = opts || {};
	let cleanup = [];
	let result;

	try {
		result = do_request(options, cleanup);
	}
	catch (e) {
		result = error_result('HTTP transport error: ' + as_string(e), 0, '', null);
	}

	for (let i = 0; i < length(cleanup); i++)
		remove_quietly(cleanup[i]);

	return result;
}

export {
	http_request
};
