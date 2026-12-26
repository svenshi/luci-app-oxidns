'use strict';
'require view';
'require rpc';
'require ui';

var callConfigOverrideRead = rpc.declare({
	object: 'luci.oxidns',
	method: 'config_override_read',
	expect: {}
});

var callConfigOverrideSave = rpc.declare({
	object: 'luci.oxidns',
	method: 'config_override_save',
	params: [ 'log', 'api', 'base_mtime', 'restart' ],
	expect: {}
});

var callStatus = rpc.declare({
	object: 'luci.oxidns',
	method: 'status',
	expect: {}
});

var overrideState = {};

function field(id) {
	var node = document.getElementById(id);
	return node ? node.value : '';
}

function checked(id) {
	var node = document.getElementById(id);
	return !!(node && node.checked);
}

function row(label, input) {
	return E('div', { 'class': 'tr' }, [
		E('div', { 'class': 'td left', 'style': 'width: 240px' }, label),
		E('div', { 'class': 'td left' }, input)
	]);
}

function textInput(id, value, password, placeholder) {
	return E('input', {
		'id': id,
		'class': 'cbi-input-text',
		'type': password ? 'password' : 'text',
		'value': value || '',
		'placeholder': placeholder || null
	});
}

function option(value, label, selected) {
	return E('option', {
		'value': value,
		'selected': selected ? 'selected' : null
	}, label || value);
}

function selectInput(id, choices, value) {
	return E('select', { 'id': id, 'class': 'cbi-input-select' },
		choices.map(function(item) {
			return option(item[0], item[1], value === item[0]);
		}));
}

function setStatus(message, danger) {
	var node = document.getElementById('oxidns-override-status');
	if (!node)
		return;
	node.textContent = message || '';
	node.className = danger ? 'alert-message error' : 'alert-message info';
}

function buildRuntime() {
	var threads = field('oxidns-override-runtime-worker-threads').trim();
	if (!threads)
		return { value: {} };
	if (!/^[1-9][0-9]*$/.test(threads))
		return { error: _('Worker threads must be a positive integer.') };
	return { value: { worker_threads: parseInt(threads, 10) } };
}

function buildLog() {
	var log = {};
	var level = field('oxidns-override-log-level');
	if (level)
		log.level = level;

	var file = field('oxidns-override-log-file').trim();
	if (file)
		log.file = file;

	var rotationType = field('oxidns-override-rotation-type');
	if (rotationType && rotationType !== 'never') {
		log.rotation = { type: rotationType };
		var maxFiles = field('oxidns-override-rotation-max-files').trim();
		if (maxFiles) {
			if (!/^[0-9]+$/.test(maxFiles))
				return { error: _('Rotation max files must be a non-negative integer.') };
			log.rotation.max_files = parseInt(maxFiles, 10);
		}
	}

	return { value: log };
}

function buildApi() {
	var listen = field('oxidns-override-api-listen').trim();
	if (!listen)
		return { value: {} };

	var api = { http: { listen: listen } };
	var cert = field('oxidns-override-ssl-cert').trim();
	var key = field('oxidns-override-ssl-key').trim();
	var clientCa = field('oxidns-override-ssl-client-ca').trim();
	var requireClientCert = checked('oxidns-override-ssl-require-client-cert');

	if (cert || key || clientCa || requireClientCert) {
		if ((cert && !key) || (!cert && key))
			return { error: _('API SSL cert and key must be configured together.') };
		if (requireClientCert && !clientCa)
			return { error: _('API SSL client CA is required when client certificate verification is enabled.') };
		var ssl = {};
		if (cert)
			ssl.cert = cert;
		if (key)
			ssl.key = key;
		if (clientCa)
			ssl.client_ca = clientCa;
		if (requireClientCert)
			ssl.require_client_cert = true;
		api.http.ssl = ssl;
	}

	var username = field('oxidns-override-auth-username').trim();
	var password = field('oxidns-override-auth-password');
	if (username || password) {
		if (!username || (!password && !overrideState.api_auth_password_set))
			return { error: _('API basic auth requires both username and password.') };
		api.http.auth = { type: 'basic', username: username };
		if (password)
			api.http.auth.password = password;
	}

	var origins = field('oxidns-override-cors-origins').split(/[\n,]+/).map(function(s) {
		return s.trim();
	}).filter(function(s) {
		return !!s;
	});
	if (origins.length)
		api.http.cors = { allowed_origins: origins };

	var root = field('oxidns-override-webui-root').trim();
	var index = field('oxidns-override-webui-index').trim();
	if (root || index) {
		if (!root)
			return { error: _('API WebUI root is required when WebUI options are set.') };
		api.http.webui = { root: root };
		if (index)
			api.http.webui.index = index;
	}

	return { value: api };
}

function runOverrideCall(label, args, onSuccess) {
	ui.showModal(_('OxiDNS'), [
		E('p', {}, label)
	]);

	return L.resolveDefault(callConfigOverrideSave.apply(null, args), null).then(function(result) {
		ui.hideModal();
		if (!result || result.ok === false) {
			setStatus((result && (result.message || result.error)) || _('Operation failed'), true);
			return;
		}
		if (onSuccess)
			onSuccess(result);
		setStatus(_('Override saved.'), false);
	}).catch(function(err) {
		ui.hideModal();
		setStatus(err.message || String(err), true);
	});
}

function validateOverride() {
	var runtime = buildRuntime();
	if (runtime.error) {
		setStatus(runtime.error, true);
		return;
	}
	var log = buildLog();
	if (log.error) {
		setStatus(log.error, true);
		return;
	}
	var api = buildApi();
	if (api.error) {
		setStatus(api.error, true);
		return;
	}
	setStatus('', false);
	ui.showModal(_('OxiDNS'), [
		E('p', {}, _('Validating configuration...'))
	]);

	var payload = JSON.stringify({
		runtime: runtime.value,
		log: log.value,
		api: api.value,
		base_mtime: overrideState.mtime
	});
	return L.resolveDefault(callConfigValidate(payload), null).then(function(result) {
		ui.hideModal();
		if (!result || result.ok === false) {
			setStatus((result && (result.message || result.error)) || _('Operation failed'), true);
			return;
		}
		setStatus(result.message || _('Operation completed.'), false);
	}).catch(function(err) {
		ui.hideModal();
		setStatus(err.message || String(err), true);
	});
}

function saveOverride(restart) {
	var runtime = buildRuntime();
	if (runtime.error) {
		setStatus(runtime.error, true);
		return;
	}
	var log = buildLog();
	if (log.error) {
		setStatus(log.error, true);
		return;
	}
	var api = buildApi();
	if (api.error) {
		setStatus(api.error, true);
		return;
	}

	return runOverrideCall(restart ? _('Saving and restarting service...') : _('Saving configuration...'), [
		JSON.stringify(runtime.value),
		JSON.stringify(log.value),
		JSON.stringify(api.value),
		overrideState.mtime,
		restart
	], function(result) {
		overrideState.mtime = result.mtime;
		var password = document.getElementById('oxidns-override-auth-password');
		if (password)
			password.value = '';
	});
}

return view.extend({
	load: function() {
		var overridePromise = L.resolveDefault(callConfigOverrideRead(), null).then(function(result) {
			return result || {
				ok: false,
				message: _('Unable to load configuration.')
			};
		}).catch(function(err) {
			return {
				ok: false,
				message: (err && (err.message || err.error)) || _('Unable to load configuration.')
			};
		});

		return Promise.all([
			overridePromise,
			L.resolveDefault(callStatus(), {})
		]).then(function(results) {
			return {
				override: results[0],
				status: results[1] || {}
			};
		});
	},

	render: function(data) {
		overrideState = data && data.override ? data.override : {};
		var statusState = data && data.status ? data.status : {};
		var runtime = overrideState.runtime || {};
		var log = overrideState.log || {};
		var api = overrideState.api || {};
		var http = api.http || {};
		if (typeof http === 'string')
			http = { listen: http };
		var ssl = http.ssl || {};
		var auth = http.auth || {};
		var cors = http.cors || {};
		var webui = http.webui || {};
		var rotation = log.rotation || {};
		var readFailed = overrideState.ok === false;
		var configMessage = readFailed
			? (overrideState.message || _('Unable to load configuration.'))
			: '';

		if (readFailed && !(statusState.core && statusState.core.installed)) {
			return E('div', { 'class': 'cbi-map' }, [
				E('h2', {}, _('OxiDNS Override')),
				E('div', { 'class': 'cbi-map-descr' },
					_('Override the global runtime, log and api sections without touching other configuration sections.')),
				E('div', { 'class': 'cbi-section' }, [
					E('div', { 'class': 'alert-message warning', 'style': 'margin: 1em 0;' },
						_('Install the OxiDNS core before editing the configuration.')),
					E('a', {
						'class': 'btn cbi-button cbi-button-action',
						'href': L.url('admin/services/oxidns/core')
					}, _('Install Core'))
				])
			]);
		}

		return E('div', { 'class': 'cbi-map' }, [
			E('h2', {}, _('OxiDNS Override')),
			E('div', { 'class': 'cbi-map-descr' },
				_('Override the global runtime, log and api sections without touching other configuration sections.')),
			E('div', { 'class': 'cbi-section' }, [
				E('div', { 'class': 'table cbi-section-table' }, [
					row(_('Path'), overrideState.path || '-')
				]),
				readFailed ? E('div', {
					'class': 'alert-message warning',
					'style': 'margin: 1em 0;'
				}, configMessage) : '',
				E('h3', {}, _('Runtime')),
				E('div', { 'class': 'table cbi-section-table' }, [
					row(_('Worker threads'), textInput('oxidns-override-runtime-worker-threads', runtime.worker_threads != null ? runtime.worker_threads : ''))
				]),
				E('h3', {}, _('Log')),
				E('div', { 'class': 'table cbi-section-table' }, [
					row(_('Log level'), selectInput('oxidns-override-log-level', [
						[ 'off', 'off' ], [ 'trace', 'trace' ], [ 'debug', 'debug' ],
						[ 'info', 'info' ], [ 'warn', 'warn' ], [ 'error', 'error' ]
					], log.level || 'info')),
					row(_('Log file'), textInput('oxidns-override-log-file', log.file || '')),
					row(_('Rotation'), selectInput('oxidns-override-rotation-type', [
						[ '', 'never' ], [ 'minutely', 'minutely' ], [ 'hourly', 'hourly' ],
						[ 'daily', 'daily' ], [ 'weekly', 'weekly' ]
					], rotation.type || '')),
					row(_('Max files'), textInput('oxidns-override-rotation-max-files', rotation.max_files != null ? rotation.max_files : ''))
				]),
				E('h3', {}, _('API')),
				E('div', { 'class': 'table cbi-section-table' }, [
					row(_('Listen address'), textInput('oxidns-override-api-listen', http.listen || '', false, ':9199')),
					row(_('TLS certificate'), textInput('oxidns-override-ssl-cert', ssl.cert || '')),
					row(_('TLS private key'), textInput('oxidns-override-ssl-key', ssl.key || '')),
					row(_('Client CA certificate'), textInput('oxidns-override-ssl-client-ca', ssl.client_ca || '')),
					row(_('Require client certificate'), E('input', {
						'id': 'oxidns-override-ssl-require-client-cert',
						'type': 'checkbox',
						'checked': ssl.require_client_cert ? 'checked' : null
					})),
					row(_('Basic auth username'), textInput('oxidns-override-auth-username', auth.username || '')),
					row(E('div', {}, [
						_('Basic auth password'),
						overrideState.api_auth_password_set ? E('div', {
							'class': 'cbi-value-description'
						}, _('A password is currently configured. Enter a new value to replace it.')) : ''
					]), textInput('oxidns-override-auth-password', '', true)),
					row(_('Allowed CORS origins'), E('div', {}, [
						textInput('oxidns-override-cors-origins', (cors.allowed_origins || []).join(', ')),
						E('div', { 'class': 'cbi-value-description' }, _('Comma-separated list of Origin values.'))
					])),
					row(_('WebUI root'), textInput('oxidns-override-webui-root', webui.root || '')),
					row(_('WebUI index'), textInput('oxidns-override-webui-index', webui.index || ''))
				]),
				E('div', {
					'class': 'cbi-button-row',
					'style': 'display: flex; flex-wrap: wrap; gap: .5em; margin-top: 1em;'
				}, [
					E('button', {
						'class': 'btn cbi-button cbi-button-action',
						'click': function(ev) {
							ev.preventDefault();
							return validateOverride();
						}
					}, _('Validate')),
					E('button', {
						'class': 'btn cbi-button cbi-button-positive',
						'click': function(ev) {
							ev.preventDefault();
							return saveOverride(false);
						}
					}, _('Save')),
					E('button', {
						'class': 'btn cbi-button cbi-button-action',
						'click': function(ev) {
							ev.preventDefault();
							return saveOverride(true);
						}
					}, _('Save & Restart'))
				]),
				E('div', { 'id': 'oxidns-override-status', 'style': 'margin-top: 1em;' })
			])
		]);
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
