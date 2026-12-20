'use strict';

'require view';
'require form';
'require poll';
'require rpc';
'require uci';
'require ui';
'require tools.widgets as widgets';

var callStatus = rpc.declare({
	object: 'luci.xlnetacc',
	method: 'status',
	expect: {}
});

var callReadLog = rpc.declare({
	object: 'luci.xlnetacc',
	method: 'read_log',
	params: [ 'lines' ],
	expect: {}
});

var callApply = rpc.declare({
	object: 'luci.xlnetacc',
	method: 'apply',
	expect: {}
});

var callLogin = rpc.declare({
	object: 'luci.xlnetacc',
	method: 'login',
	params: [ 'account', 'password' ],
	expect: {}
});

var callLogout = rpc.declare({
	object: 'luci.xlnetacc',
	method: 'logout',
	expect: {}
});

var PHASE_LABELS = {
	starting: _('Starting'),
	waiting_network: _('Waiting for network'),
	logging_in: _('Signing in'),
	active: _('Speed-up active'),
	inactive: _('Not active'),
	opening: _('Opening speed-up'),
	error: _('Error'),
	stopped: _('Stopped'),
	idle: _('Idle')
};

var LOGIN_LABELS = {
	online: _('Online'),
	offline: _('Offline'),
	error: _('Login failed'),
	captcha_required: _('Verification required')
};

var SPEED_LABELS = {
	active: _('Active'),
	inactive: _('Not active'),
	opening: _('Opening'),
	error: _('Failed'),
	unavailable: _('Not eligible')
};

function textOr(value, fallback) {
	return (value == null || value === '') ? (fallback || '—') : String(value);
}

function fmtTime(epoch) {
	if (epoch == null || isNaN(Number(epoch)))
		return '—';

	return new Date(Number(epoch) * 1000).toLocaleString();
}

function fmtMbps(value) {
	return (value == null) ? '—' : String(value) + ' Mbps';
}

function fmtBandwidth(basicDown, targetDown, basicUp, targetUp) {
	var down = fmtMbps(basicDown) + ' → ' + fmtMbps(targetDown);

	if (basicUp != null && targetUp != null && String(basicUp) !== String(targetUp))
		down += ' / ' + _('Up') + ': ' + fmtMbps(basicUp) + ' → ' + fmtMbps(targetUp);

	return down;
}

return view.extend({
	load: function() {
		return Promise.all([
			L.resolveDefault(uci.load('xlnetacc'), null),
			L.resolveDefault(uci.load('network'), null)
		]);
	},

	render: function() {
		var m, s, o;
		var statusEls = {};
		var busy = false;

		function statusRow(label, key) {
			var value = E('span', { 'id': 'xlnetacc-status-' + key }, _('Collecting data...'));

			statusEls[key] = value;

			return E('div', { 'class': 'cbi-value' }, [
				E('label', { 'class': 'cbi-value-title' }, label),
				E('div', { 'class': 'cbi-value-field' }, value)
			]);
		}

		var actionMessage = E('span', { 'id': 'xlnetacc-action-msg', 'style': 'margin-left:10px' });
		var loginButton = E('button', {
			'type': 'button',
			'class': 'cbi-button cbi-button-apply',
			'id': 'xlnetacc-login-button'
		}, _('Login and enable'));
		var logoutButton = E('button', {
			'type': 'button',
			'class': 'cbi-button cbi-button-reset',
			'id': 'xlnetacc-logout-button'
		}, _('Logout and stop'));

		var logOutput = E('pre', {
			'id': 'xlnetacc-log-output',
			'style': 'margin:0;max-height:360px;overflow:auto;white-space:pre-wrap;word-break:break-all;'
		}, _('Collecting data...'));

		var statusSection = E('div', { 'class': 'cbi-section', 'id': 'xlnetacc-status-section' }, [
			E('h3', {}, _('Running Status')),
			E('div', { 'class': 'cbi-section-node' }, [
				statusRow(_('Service'), 'service'),
				statusRow(_('Phase'), 'phase'),
				statusRow(_('Login status'), 'login'),
				statusRow(_('Membership'), 'membership'),
				statusRow(_('Speed-up status'), 'speedup'),
				statusRow(_('Bandwidth'), 'bandwidth'),
				statusRow(_('Bound broadband'), 'broadband'),
				statusRow(_('Last update'), 'updated'),
				statusRow(_('Last error'), 'error'),
				E('div', { 'class': 'cbi-value' }, [
					E('label', { 'class': 'cbi-value-title' }, _('Actions')),
					E('div', { 'class': 'cbi-value-field' }, [ loginButton, ' ', logoutButton, actionMessage ])
				])
			]),
			E('div', { 'class': 'cbi-section-node' }, [
				E('h4', {}, _('Service Log')),
				logOutput
			])
		]);

		var heading = E('h2', { 'name': 'content' }, _('XLNetAcc'));
		var description = E('div', { 'class': 'cbi-map-descr' },
			_('XLNetAcc brings Thunder Kuaoniao broadband speed-up to OpenWrt. It uses the current speedup.xunlei.com API and automatically renews its one-hour speed-up lease.'));

		function setActionMessage(text, kind, url) {
			while (actionMessage.firstChild)
				actionMessage.removeChild(actionMessage.firstChild);

			if (text)
				actionMessage.appendChild(document.createTextNode(text));

			if (url && /^https?:\/\//.test(url)) {
				actionMessage.appendChild(document.createTextNode(' '));
				actionMessage.appendChild(E('a', {
					'href': url,
					'target': '_blank',
					'rel': 'noopener noreferrer'
				}, _('Open verification page')));
			}

			actionMessage.style.color = kind === 'error' ? '#c0392b' : (kind === 'success' ? '#2e7d32' : '');
		}

		function setBusy(value) {
			busy = value;
			loginButton.disabled = value;
			logoutButton.disabled = value;
		}

		function updateStatus(st) {
			st = st || {};

			var login = st.login || {};
			var vip = st.vip || {};
			var speed = st.speedup || {};
			var phase = st.phase || 'stopped';
			var loginState = login.state || 'offline';
			var speedState = speed.state || 'inactive';

			statusEls.service.textContent = st.running ? _('Running') : _('Stopped');
			statusEls.phase.textContent = PHASE_LABELS[phase] || phase;

			statusEls.login.textContent = (LOGIN_LABELS[loginState] || loginState) +
				(st.user_id ? '' : '') +
				(login.user_id ? ' (' + login.user_id + ')' : '');

			if (vip.is_vip === true) {
				var member = _('Kuaoniao VIP');
				if (vip.is_exp === true)
					member = _('Kuaoniao VIP (expired)');
				if (vip.expire_time)
					member += ' · ' + _('Expires') + ' ' + vip.expire_time;
				statusEls.membership.textContent = member;
			}
			else if (vip.is_vip === false) {
				statusEls.membership.textContent = _('No valid Kuaoniao VIP');
			}
			else {
				statusEls.membership.textContent = '—';
			}

			statusEls.speedup.textContent = (SPEED_LABELS[speedState] || speedState) +
				(speed.message ? ' · ' + speed.message : '');

			statusEls.bandwidth.textContent = fmtBandwidth(
				speed.basic_down, speed.target_down, speed.basic_up, speed.target_up);

			if (vip.bound_lan || vip.current_lan) {
				var bound = _('Bound') + ': ' + textOr(vip.bound_lan) +
					(vip.bound_user ? ' (' + vip.bound_user + ')' : '');
				var current = _('Current') + ': ' + textOr(vip.current_lan) +
					(vip.current_user ? ' (' + vip.current_user + ')' : '');
				var relation = vip.same_lan === false ? ' · ' + _('Mismatch') : '';
				statusEls.broadband.textContent = bound + ' / ' + current + relation;
			}
			else {
				statusEls.broadband.textContent = '—';
			}

			statusEls.updated.textContent = st.updated_at ? fmtTime(st.updated_at) : '—';
			statusEls.error.textContent = st.last_error ? st.last_error : '—';
			statusEls.error.style.color = st.last_error ? '#c0392b' : '';

			if (busy)
				return;

			if (st.enabled === false && st.running === false)
				loginButton.disabled = false;
			else
				loginButton.disabled = false;

			logoutButton.disabled = !(st.running || st.enabled);

			var captchaUrl = login.captcha_url;

			if (loginState === 'error' && captchaUrl)
				setActionMessage(_('Interactive verification is required. Open the verification page, then retry after saving.'),
					'error', captchaUrl);
		}

		function refreshLog() {
			return callReadLog(200).then(function(data) {
				var text = (data && data.log) ? data.log : '';

				logOutput.textContent = text || _('No log data.');
			}).catch(function() {
				logOutput.textContent = _('Unable to read log data.');
			});
		}

		function refreshStatus() {
			return callStatus().then(function(st) {
				updateStatus(st);
				return st;
			}).catch(function(err) {
				setActionMessage(_('Failed to read status') + ': ' + (err && err.message ? err.message : err), 'error');
			});
		}

		function setEnabledCheckbox(checked) {
			var el = document.querySelector('[data-field="cbid.xlnetacc.general.enabled"] input[type="checkbox"]')
				|| document.querySelector('input[name="cbid.xlnetacc.general.enabled"]')
				|| document.getElementById('widget.cbid.xlnetacc.general.enabled');

			if (!el)
				return;

			if (el.tagName === 'INPUT' && el.type === 'checkbox')
				el.checked = checked;
			else {
				var input = el.querySelector('input[type="checkbox"]');
				if (input)
					input.checked = checked;
			}
		}

		function getFormValue(option) {
			var id = 'cbid.xlnetacc.general.' + option;
			var candidates = [
				document.getElementById('widget.' + id),
				document.getElementById(id),
				document.querySelector('[data-field="' + id + '"] input'),
				document.querySelector('input[name="' + id + '"]')
			];

			for (var i = 0; i < candidates.length; i++) {
				var el = candidates[i];

				if (!el)
					continue;

				if (el.tagName === 'INPUT' || el.tagName === 'TEXTAREA' || el.tagName === 'SELECT')
					return el.value || '';

				var input = el.querySelector('input, textarea, select');
				if (input)
					return input.value || '';
			}

			return '';
		}

		loginButton.addEventListener('click', function(ev) {
			if (busy)
				return;

			var account = getFormValue('account').trim();
			var password = getFormValue('password');

			if (!account || !password) {
				setActionMessage(_('Please fill in the Xunlei account and password first.'), 'error');
				return;
			}

			setBusy(true);
			setActionMessage(_('Signing in...'), 'info');

			return callLogin(account, password).then(function(result) {
				result = result || {};

				if (result.ok) {
					setEnabledCheckbox(true);
					setActionMessage(_('Login succeeded; the service is starting.'), 'success');
				}
				else {
					var text = _('Login failed') + ': ' + textOr(result.error, _('unknown error'));

					setActionMessage(text, 'error', result.captcha_url);
				}

				setBusy(false);
				return refreshStatus();
			}).catch(function(err) {
				setBusy(false);
				setActionMessage(_('Login failed') + ': ' + (err && err.message ? err.message : err), 'error');
			});
		}.bind(this));

		logoutButton.addEventListener('click', function() {
			if (busy)
				return;

			if (!window.confirm(_('Stop speed-up, log out, and disable the service?')))
				return;

			setBusy(true);
			setActionMessage(_('Stopping service and logging out...'), 'info');

			return callLogout().then(function(result) {
				result = result || {};
				setEnabledCheckbox(false);

				if (result.closed === false) {
					setActionMessage(_('Logged out, but closing speed-up failed:') + ' ' +
						textOr(result.warning, _('unknown error')), 'error');
				}
				else {
					setActionMessage(_('Logged out and stopped.'), 'success');
				}

				setBusy(false);
				return refreshStatus();
			}).catch(function(err) {
				setBusy(false);
				setActionMessage(_('Logout failed') + ': ' + (err && err.message ? err.message : err), 'error');
			});
		});

		function onUciApplied() {
			/* The apply RPC schedules the init restart and returns quickly. */
			callApply().catch(function() {
			});
		}

		document.addEventListener('uci-applied', onUciApplied);

		/* The page heading and description are rendered explicitly so that the
		 * running-status card can sit between them and the settings form. */
		m = new form.Map('xlnetacc', '', '');

		s = m.section(form.NamedSection, 'general', 'general', _('General Settings'));
		s.addremove = false;

		o = s.option(form.Flag, 'enabled', _('Enabled'),
			_('Start the background service on boot and apply the speed-up automatically.'));
		o.rmempty = false;

		o = s.option(form.Value, 'account', _('Xunlei account'),
			_('Email address, phone number or Xunlei account name used on the official website.'));
		o.rmempty = false;
		o.placeholder = 'name@example.com';

		o = s.option(form.Value, 'password', _('Xunlei password'));
		o.password = true;
		o.rmempty = false;
		o.placeholder = _('Password');

		o = s.option(widgets.NetworkSelect, 'network', _('WAN interface'),
			_('Logical network interface whose IPv4 address and route are used for speed-up requests.'));
		o.nocreate = true;
		o.rmempty = false;
		o.default = 'wan';

		o = s.option(form.ListValue, 'keepalive', _('Status check interval'),
			_('The speed-up lease is valid for one hour. The daemon checks the actual status at this interval and re-opens speed-up after a lease expires.'));
		[ 1, 2, 3, 5, 10, 15, 30, 60 ].forEach(function(v) {
			o.value(String(v), v + ' ' + _('minutes'));
		});
		o.default = '5';
		o.rmempty = false;

		o = s.option(form.ListValue, 'timeout', _('HTTP request timeout'),
			_('Maximum time in seconds for a single HTTP request to the Xunlei API.'));
		[ 5, 10, 15, 20, 30, 60, 120 ].forEach(function(v) {
			o.value(String(v), v + ' ' + _('seconds'));
		});
		o.default = '20';
		o.rmempty = false;

		o = s.option(form.Flag, 'logging', _('Enable logging'),
			_('Store diagnostic messages in /var/log/xlnetacc.log.'));
		o.default = '1';
		o.rmempty = false;

		o = s.option(form.Flag, 'verbose', _('Enable verbose logging'),
			_('Include additional debugging messages in the client log.'));
		o.depends('logging', '1');

		return m.render().then(L.bind(function(nodes) {
			var root = E('div', { 'id': 'xlnetacc-view' }, [ heading, description, statusSection, nodes ]);

			poll.add(function() {
				return refreshStatus().then(refreshLog);
			}, 5);

			refreshStatus();
			refreshLog();

			return root;
		}, this));
	}
});
