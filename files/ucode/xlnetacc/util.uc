'use strict';

import { readfile } from 'fs';

/**
 * Small, dependency-free helpers shared by the XLNetAcc ucode modules.
 * Everything in this file is pure (safe to run in host-based unit tests).
 */

function trim(value) {
	return replace(value == null ? '' : '' + value, /^\s+|\s+$/g, '');
}

function as_string(value, fallback) {
	if (value == null)
		return fallback == null ? '' : fallback;

	return '' + value;
}

/** Quote a value for /bin/sh (used for fixed helper commands only). */
function shellquote(value) {
	return "'" + replace(as_string(value), "'", "'\\''") + "'";
}

/**
 * Parse a non-negative decimal integer from UCI/JSON, clamped to [min, max].
 * Invalid input yields `fallback`.
 */
function parse_uint(value, fallback, min, max) {
	if (value == null)
		return fallback;

	let text = trim(value);

	if (!match(text, /^[0-9]+$/))
		return fallback;

	let number = int(text);

	if (number < min || number > max)
		return fallback;

	return number;
}

function parse_bool(value) {
	switch (trim(value)) {
	case '1':
	case 'true':
	case 'yes':
	case 'on':
	case 'enabled':
		return true;
	default:
		return false;
	}
}

/** Encode an array of byte values as base64url without padding. */
function base64url_bytes(bytes) {
	const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_';
	let out = '';

	for (let i = 0; i < length(bytes); i += 3) {
		let b0 = bytes[i];
		let b1 = (i + 1 < length(bytes)) ? bytes[i + 1] : 0;
		let b2 = (i + 2 < length(bytes)) ? bytes[i + 2] : 0;
		let n = (b0 << 16) | (b1 << 8) | b2;

		out += substr(alphabet, (n >> 18) & 63, 1);
		out += substr(alphabet, (n >> 12) & 63, 1);

		if (i + 1 < length(bytes))
			out += substr(alphabet, (n >> 6) & 63, 1);

		if (i + 2 < length(bytes))
			out += substr(alphabet, n & 63, 1);
	}

	return out;
}

/** Convert a lowercase/uppercase hex digest into base64url (RFC 4648 §5). */
function base64url_hex(hex) {
	let bytes = [];

	if (type(hex) != 'string' || (length(hex) % 2) != 0 || !match(hex, /^[0-9a-fA-F]+$/))
		return null;

	for (let i = 0; i < length(hex); i += 2)
		push(bytes, int(substr(hex, i, 2), 16));

	return base64url_bytes(bytes);
}

/** Read `count` bytes from /dev/urandom and return lowercase hex. */
function random_hex(count) {
	let data = readfile('/dev/urandom', count);

	if (type(data) != 'string' || length(data) < count)
		return null;

	let out = '';

	for (let i = 0; i < count; i++)
		out += sprintf('%02x', ord(data, i));

	return out;
}

function parse_json(text, fallback) {
	if (type(text) != 'string' || trim(text) == '')
		return fallback;

	try {
		let value = json(text);
		return (value == null) ? fallback : value;
	}
	catch (e) {
		return fallback;
	}
}

function json_encode(value) {
	return sprintf('%J', value);
}

/** Return a human-readable message from a Xunlei error object. */
function error_text(data, fallback) {
	if (type(data) != 'object')
		return fallback || '';

	let messages = [];
	let descriptions = [];

	if (type(data.details) == 'array') {
		for (let i = 0; i < length(data.details); i++) {
			let item = data.details[i];

			if (type(item) != 'object')
				continue;

			if (type(item.message) == 'string' && trim(item.message) != '')
				push(messages, trim(item.message));

			if (type(item.reason) == 'string' && trim(item.reason) != '' &&
			    !match(trim(item.reason), /^[A-Za-z_]+$/))
				push(descriptions, trim(item.reason));
		}
	}

	if (type(data.msg) == 'string' && trim(data.msg) != '')
		push(messages, trim(data.msg));

	if (type(data.message) == 'string' && trim(data.message) != '')
		push(messages, trim(data.message));

	if (type(data.error_description) == 'string' && trim(data.error_description) != '')
		push(descriptions, trim(data.error_description));

	if (type(data.error) == 'string' && trim(data.error) != '' &&
	    !match(trim(data.error), /^[a-z_]+$/))
		push(descriptions, trim(data.error));

	if (length(messages))
		return messages[0];

	if (length(descriptions))
		return descriptions[0];

	return fallback || '';
}

/** Build a safe, single-line log suffix from an arbitrary value. */
function one_line(value) {
	return replace(as_string(value), /\s+/g, ' ');
}

/** Read first field of /proc/self/stat, which is the current process id. */
function current_pid() {
	let stat = readfile('/proc/self/stat');

	if (type(stat) != 'string')
		return null;

	let space = index(stat, ' ');
	if (space <= 0)
		return null;

	return parse_uint(substr(stat, 0, space), null, 1, 2147483647);
}

export {
	trim, as_string, shellquote, parse_uint, parse_bool,
	base64url_bytes, base64url_hex, random_hex, parse_json, json_encode,
	error_text, one_line, current_pid
};
