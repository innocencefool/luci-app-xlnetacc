'use strict';

// Host-test stub for the OpenWrt `ubus` module. Only the network interface
// status call used by XLNetAcc is emulated; the address comes from
// XLNETACC_TEST_WAN_IP.
function connect() {
	return {
		call: function(object, method, args) {
			if (method == 'status' && match(object, /^network\.interface\./)) {
				let address = getenv('XLNETACC_TEST_WAN_IP');

				if (address == null)
					address = '127.0.0.1';

				if (address == '')
					return {};

				return {
					'ipv4-address': [ { address: address, mask: 24 } ]
				};
			}

			return null;
		}
	};
}

export {
	connect
};
