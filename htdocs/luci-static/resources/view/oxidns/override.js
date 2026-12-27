'use strict';
'require view';
'require rpc';
'require ui';

var callConfigOverrideRead = rpc.declare({
	object: 'luci.oxidns',
	method: 'config_override_read',
	expect: {}
});

var callConfigOverrideValidate = rpc.declare({
	object: 'luci.oxidns',
	method: 'config_override_validate',
	params: [ 'runtime', 'log', 'api' ],
	expect: {}
});

var callConfigOverrideSave = rpc.declare({
	object: 'luci.oxidns',
	method: 'config_override_save',
	params: [ 'runtime', 'log', 'api', 'base_mtime', 'restart' ],
	expect: {}
});

var overrideState = {};

function field(id) {
	var node = document.getElementById(id);
	return node ? node.value : '';
}

function row(label, input, id) {
	var attrs = { 'class': 'td left' };
	if (id)
		attrs.id = id;

	return E('div', { 'class': 'tr' }, [
		E('div', { 'class': 'td left', 'style': 'width: 240px' }, label),
		E('div', attrs, input)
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

function option(value, label, selected, disabled) {
	return E('option', {
		'value': value,
		'selected': selected ? 'selected' : null,
		'disabled': disabled ? 'disabled' : null
	}, label || value);
}

function selectInput(id, choices, value) {
	return E('select', { 'id': id, 'class': 'cbi-input-select' },
		choices.map(function(item) {
			return option(item[0], item[1], value === item[0], item[2]);
		}));
}

function setStatus(message, danger) {
	var node = document.getElementById('oxidns-override-status');
	if (!node)
		return;
	node.textContent = message || '';
	node.className = danger ? 'alert-message error' : 'alert-message info';
}

// Base configuration values: shown as placeholders and in the default
// choice of every select, so the effective value is visible without typing.
function baseValue(path) {
	var node = overrideState.base || {};
	for (var i = 0; i < path.length; i++) {
		if (node === null || typeof node !== 'object')
			return undefined;
		node = node[path[i]];
	}
	return node;
}

function baseText(path) {
	var value = baseValue(path);
	if (value === undefined || value === null)
		return '';
	return String(value);
}

function baseLabel(path) {
	var value = baseValue(path);
	if (value === undefined || value === null)
		return _('unset');
	if (value === true)
		return _('on');
	if (value === false)
		return _('off');
	return String(value);
}

function defaultChoice(path, label) {
	return [ '', '%s (%s)'.format(label || _('Default'), baseLabel(path)) ];
}

function overrideString(section, key) {
	var value = overrideState.override && overrideState.override[section];
	return (value && value[key] != null) ? String(value[key]) : '';
}

function deepValue(section, path) {
	var node = overrideState.override && overrideState.override[section];
	for (var i = 0; i < path.length; i++) {
		if (node === null || typeof node !== 'object')
			return '';
		node = node[path[i]];
	}
	return (node === undefined || node === null) ? '' : String(node);
}

function webuiEnabled() {
	return overrideState.webui_enabled !== false;
}

function setIf(obj, key, value) {
	if (value !== '' && value !== null && value !== undefined)
		obj[key] = value;
}

function hasKeys(obj) {
	return Object.keys(obj).length > 0;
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
	setIf(log, 'level', field('oxidns-override-log-level'));
	setIf(log, 'file', field('oxidns-override-log-file').trim());

	var rotationType = field('oxidns-override-rotation-type');
	var maxFiles = field('oxidns-override-rotation-max-files').trim();
	var rotation = {};
	if (maxFiles) {
		if (!/^[0-9]+$/.test(maxFiles))
			return { error: _('Rotation max files must be a non-negative integer.') };
		if (rotationType === 'never')
			return { error: _('Rotation max files is not used when rotation is set to never.') };
		rotation.max_files = parseInt(maxFiles, 10);
	}
	setIf(rotation, 'type', rotationType);
	if (hasKeys(rotation))
		log.rotation = rotation;

	return { value: log };
}

function buildApi() {
	var http = {};
	setIf(http, 'listen', field('oxidns-override-api-listen').trim());

	var ssl = {};
	setIf(ssl, 'cert', field('oxidns-override-ssl-cert').trim());
	setIf(ssl, 'key', field('oxidns-override-ssl-key').trim());
	setIf(ssl, 'client_ca', field('oxidns-override-ssl-client-ca').trim());
	var requireClientCert = field('oxidns-override-ssl-require-client-cert');
	if (requireClientCert)
		ssl.require_client_cert = (requireClientCert === 'true');
	if (hasKeys(ssl)) {
		if ((ssl.cert && !ssl.key) || (!ssl.cert && ssl.key))
			return { error: _('API SSL cert and key must be configured together.') };
		if (ssl.require_client_cert === true && !ssl.client_ca && !baseText([ 'api', 'http', 'ssl', 'client_ca' ]))
			return { error: _('API SSL client CA is required when client certificate verification is enabled.') };
		http.ssl = ssl;
	}

	var username = field('oxidns-override-auth-username').trim();
	var password = field('oxidns-override-auth-password');
	if (username || password) {
		if (!username)
			return { error: _('API basic auth requires a username.') };
		if (!password && !overrideState.override_password_set && !overrideState.api_password_set)
			return { error: _('API basic auth requires a password.') };
		http.auth = { username: username };
		if (password)
			http.auth.password = password;
	}

	var origins = field('oxidns-override-cors-origins').split(/[\n,]+/).map(function(s) {
		return s.trim();
	}).filter(function(s) {
		return !!s;
	});
	if (origins.length)
		http.cors = { allowed_origins: origins };

	var webui = {};
	setIf(webui, 'root', field('oxidns-override-webui-root').trim());
	setIf(webui, 'index', field('oxidns-override-webui-index').trim());
	if (hasKeys(webui))
		http.webui = webui;

	var api = {};
	if (hasKeys(http))
		api.http = http;
	return { value: api };
}

function buildOverride() {
	var runtime = buildRuntime();
	if (runtime.error)
		return runtime;
	var log = buildLog();
	if (log.error)
		return log;
	var api = buildApi();
	if (api.error)
		return api;
	return { runtime: runtime.value, log: log.value, api: api.value };
}

function runOverrideCall(label, call, args, onSuccess) {
	ui.showModal(_('OxiDNS'), [
		E('p', {}, label)
	]);

	return L.resolveDefault(call.apply(null, args), null).then(function(result) {
		ui.hideModal();
		if (!result || result.ok === false) {
			setStatus((result && (result.message || result.error)) || _('Operation failed'), true);
			return;
		}
		if (onSuccess)
			onSuccess(result);
		setStatus(result.message || _('Operation completed.'), false);
	}).catch(function(err) {
		ui.hideModal();
		setStatus(err.message || String(err), true);
	});
}

function validateOverride() {
	var built = buildOverride();
	if (built.error) {
		setStatus(built.error, true);
		return;
	}

	return runOverrideCall(_('Validating overrides...'), callConfigOverrideValidate, [
		JSON.stringify(built.runtime),
		JSON.stringify(built.log),
		JSON.stringify(built.api)
	]);
}

function saveOverride(restart) {
	var built = buildOverride();
	if (built.error) {
		setStatus(built.error, true);
		return;
	}

	return runOverrideCall(restart ? _('Saving and restarting service...') : _('Saving overrides...'), callConfigOverrideSave, [
		JSON.stringify(built.runtime),
		JSON.stringify(built.log),
		JSON.stringify(built.api),
		overrideState.mtime,
		!!restart
	], function(result) {
		overrideState.mtime = result.mtime;
		var password = document.getElementById('oxidns-override-auth-password');
		if (password)
			password.value = '';
		var count = document.getElementById('oxidns-override-count');
		if (count)
			count.textContent = result.override_count != null ? String(result.override_count) : '-';
	});
}

return view.extend({
	load: function() {
		return L.resolveDefault(callConfigOverrideRead(), null).then(function(result) {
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
	},

	render: function(data) {
		overrideState = data || {};
		var readFailed = overrideState.ok === false;
		var configMessage = readFailed
			? (overrideState.message || _('Unable to load configuration.'))
			: '';

		if (readFailed) {
			return E('div', { 'class': 'cbi-map' }, [
				E('h2', {}, _('OxiDNS Override')),
				E('div', { 'class': 'cbi-map-descr' },
					_('Override values of the base configuration without editing the configuration file.')),
				E('div', { 'class': 'cbi-section' }, [
					E('div', { 'class': 'alert-message warning', 'style': 'margin: 1em 0;' }, configMessage),
					E('a', {
						'class': 'btn cbi-button cbi-button-action',
						'href': L.url('admin/services/oxidns/core')
					}, _('Core'))
				])
			]);
		}

		var webuiRows = webuiEnabled() ? [
			row(_('WebUI root'), textInput('oxidns-override-webui-root',
				deepValue('api', [ 'http', 'webui', 'root' ]), false, baseText([ 'api', 'http', 'webui', 'root' ])), 'oxidns-override-webui-root-row'),
			row(_('WebUI index'), textInput('oxidns-override-webui-index',
				deepValue('api', [ 'http', 'webui', 'index' ]), false, baseText([ 'api', 'http', 'webui', 'index' ])), 'oxidns-override-webui-index-row')
		] : [];

		var passwordHint = overrideState.override_password_set
			? _('An override password is set. Enter a new value to replace it, leave blank to keep it.')
			: (overrideState.api_password_set
				? _('The base configuration sets a password. Leave blank to keep using it.')
				: _('Leave blank to use the base configuration value.'));

		return E('div', { 'class': 'cbi-map' }, [
			E('h2', {}, _('OxiDNS Override')),
			E('div', { 'class': 'cbi-map-descr' },
				_('Override values of the base configuration without editing the configuration file. Blank fields use the base value; the placeholders show it.')),
			E('div', { 'class': 'cbi-section' }, [
				E('div', { 'class': 'table cbi-section-table' }, [
					row(_('Base configuration'), overrideState.path || '-'),
					row(_('Active overrides'), String(overrideState.override_count != null ? overrideState.override_count : '-'), 'oxidns-override-count')
				]),
				webuiEnabled() ? '' : E('div', { 'class': 'alert-message info', 'style': 'margin: 1em 0;' },
					_('The WebUI is disabled in the settings, so WebUI options are not applied.')),
				E('h3', {}, _('Runtime')),
				E('div', { 'class': 'table cbi-section-table' }, [
					row(_('Worker threads'), textInput('oxidns-override-runtime-worker-threads',
						deepValue('runtime', [ 'worker_threads' ]), false, baseText([ 'runtime', 'worker_threads' ])))
				]),
				E('h3', {}, _('Log')),
				E('div', { 'class': 'table cbi-section-table' }, [
					row(_('Log level'), selectInput('oxidns-override-log-level', [
						defaultChoice([ 'log', 'level' ]),
						[ 'off', 'off' ], [ 'trace', 'trace' ], [ 'debug', 'debug' ],
						[ 'info', 'info' ], [ 'warn', 'warn' ], [ 'error', 'error' ]
					], deepValue('log', [ 'level' ]))),
					row(_('Log file'), textInput('oxidns-override-log-file',
						deepValue('log', [ 'file' ]), false, baseText([ 'log', 'file' ]))),
					row(_('Rotation'), selectInput('oxidns-override-rotation-type', [
						defaultChoice([ 'log', 'rotation', 'type' ]),
						[ 'never', 'never' ], [ 'minutely', 'minutely' ], [ 'hourly', 'hourly' ],
						[ 'daily', 'daily' ], [ 'weekly', 'weekly' ]
					], deepValue('log', [ 'rotation', 'type' ]))),
					row(_('Max files'), textInput('oxidns-override-rotation-max-files',
						deepValue('log', [ 'rotation', 'max_files' ]), false, baseText([ 'log', 'rotation', 'max_files' ])))
				]),
				E('h3', {}, _('API')),
				E('div', { 'class': 'table cbi-section-table' }, [
					row(_('Listen address'), textInput('oxidns-override-api-listen',
						deepValue('api', [ 'http', 'listen' ]), false, baseText([ 'api', 'http', 'listen' ]))),
					row(_('TLS certificate'), textInput('oxidns-override-ssl-cert',
						deepValue('api', [ 'http', 'ssl', 'cert' ]), false, baseText([ 'api', 'http', 'ssl', 'cert' ]))),
					row(_('TLS private key'), textInput('oxidns-override-ssl-key',
						deepValue('api', [ 'http', 'ssl', 'key' ]), false, baseText([ 'api', 'http', 'ssl', 'key' ]))),
					row(_('Client CA certificate'), textInput('oxidns-override-ssl-client-ca',
						deepValue('api', [ 'http', 'ssl', 'client_ca' ]), false, baseText([ 'api', 'http', 'ssl', 'client_ca' ]))),
					row(_('Require client certificate'), selectInput('oxidns-override-ssl-require-client-cert', [
						defaultChoice([ 'api', 'http', 'ssl', 'require_client_cert' ]),
						[ 'true', _('Yes') ], [ 'false', _('No') ]
					], deepValue('api', [ 'http', 'ssl', 'require_client_cert' ]))),
					row(_('Basic auth username'), textInput('oxidns-override-auth-username',
						deepValue('api', [ 'http', 'auth', 'username' ]), false, baseText([ 'api', 'http', 'auth', 'username' ]))),
					row(_('Basic auth password'), E('div', {}, [
						textInput('oxidns-override-auth-password', '', true),
						E('div', { 'class': 'cbi-value-description' }, passwordHint)
					])),
					row(_('Allowed CORS origins'), E('div', {}, [
						textInput('oxidns-override-cors-origins', deepValue('api', [ 'http', 'cors', 'allowed_origins' ]),
							false, baseText([ 'api', 'http', 'cors', 'allowed_origins' ])),
						E('div', { 'class': 'cbi-value-description' }, _('Comma-separated list of Origin values.'))
					]))
				].concat(webuiRows)),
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
