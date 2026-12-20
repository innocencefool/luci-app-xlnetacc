'use strict';

// Host-test stub for the OpenWrt `uci` module. Reads a JSON document from
// XLNETACC_TEST_CONFIG instead of /etc/config/xlnetacc.
import { readfile } from 'fs';

function load_document() {
	let path = getenv('XLNETACC_TEST_CONFIG');

	if (type(path) != 'string' || path == '')
		return {};

	let raw = readfile(path);

	if (type(raw) != 'string')
		return {};

	try {
		let doc = json(raw);
		return (type(doc) == 'object') ? doc : {};
	}
	catch (e) {
		return {};
	}
}

function cursor() {
	return {
		get_all: function(config, section) {
			let doc = load_document();
			let cfg = (type(doc[config]) == 'object') ? doc[config] : {};

			if (section == null)
				return cfg;

			return (type(cfg[section]) == 'object') ? cfg[section] : null;
		},
		get: function(config, section, option) {
			let doc = load_document();
			let cfg = (type(doc[config]) == 'object') ? doc[config] : {};
			let sec = (type(cfg[section]) == 'object') ? cfg[section] : {};

			return sec[option];
		},
		unload: function() {
		}
	};
}

export {
	cursor
};
