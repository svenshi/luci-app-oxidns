'use strict';
'require view';
'require rpc';
'require ui';

var callSettingsRead = rpc.declare({
	object: 'luci.oxidns',
	method: 'settings_read',
	expect: {}
});

var callSettingsSave = rpc.declare({
	object: 'luci.oxidns',
	method: 'settings_save',
	params: [
		'core_repository',
		'core_bundle',
		'working_dir',
		'download_proxy',
		'github_token',
		'clear_download_proxy',
		'clear_github_token',
		'log_syslog',
		'webui_enabled',
		'webui_source',
		'webui_url',
		'restart'
	],
	expect: {}
});

var callWebuiInstall = rpc.declare({
	object: 'luci.oxidns',
	method: 'webui_install',
	expect: {}
});

var callCoreReinstall = rpc.declare({
	object: 'luci.oxidns',
	method: 'core_reinstall',
	expect: {}
});

var callCoreProgress = rpc.declare({
	object: 'luci.oxidns',
	method: 'core_progress',
	expect: {}
});

var settingsState = {};
var rootNode = null;

var BUNDLES = [ 'full', 'standard', 'minimal' ];

function node(id) {
	return document.getElementById(id);
}

function field(id) {
	var target = node(id);
	return target ? target.value : '';
}

function checked(id) {
	var target = node(id);
	return !!(target && target.checked);
}

// `id` names the row itself: show/hide rules toggle the row, not its value cell.
function row(label, input, id) {
	var attrs = { 'class': 'td left' };

	return E(id ? { 'class': 'tr', 'id': id } : { 'class': 'tr' }, [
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

function setDescription(id, message) {
	var target = node(id);
	if (target)
		target.textContent = message || '';
}

function setStatus(message, danger) {
	var target = node('oxidns-settings-status');
	if (!target)
		return;
	target.textContent = message || '';
	target.className = danger ? 'alert-message error' : 'alert-message info';
}

function setClearOptionVisible(id, visible) {
	var target = node('%s-row'.format(id));
	var input = node(id);

	if (target)
		target.style.display = visible ? 'block' : 'none';
	if (input)
		input.checked = false;
}

function clearOption(id, label, enabled) {
	return E('label', {
		'id': '%s-row'.format(id),
		'style': 'display: %s; margin-top: .35em;'.format(enabled ? 'block' : 'none')
	}, [
		E('input', {
			'id': id,
			'type': 'checkbox',
			'style': 'margin-right: .5em;'
		}),
		label
	]);
}

function secretSettingInput(input, descriptionId, description, clearId, clearLabel, clearEnabled) {
	return E('div', {}, [
		input,
		E('div', {
			'id': descriptionId,
			'class': 'cbi-value-description'
		}, description),
		clearOption(clearId, clearLabel, clearEnabled)
	]);
}

function proxyDescription() {
	return _('Format: http://host:port, https://host:port, socks5://host:port, or socks5h://host:port. Use http://user:pass@host:port when authentication is required.');
}

function tokenDescription(isSet) {
	return isSet ? _('A token is currently configured. Enter a new value to replace it.') : _('Optional. The token is never shown after saving.');
}

function availableBundles() {
	var list = settingsState.available_bundles;
	return Array.isArray(list) && list.length ? list : BUNDLES.slice();
}

function bundleLabel(name) {
	return availableBundles().indexOf(name) < 0 ? _('%s (not published for this device)').format(name) : name;
}

function bundleSelect(id, value) {
	var selected = value || 'full';
	var webuiOn = settingsState.webui_enabled !== false;
	return E('select', {
		'id': id,
		'class': 'cbi-input-select',
		'change': function(ev) {
			applyBundleWebuiRules();
		}
	}, BUNDLES.map(function(name) {
		var disabled = availableBundles().indexOf(name) < 0 || (name === 'minimal' && webuiOn);
		return option(name, bundleLabel(name), selected === name, disabled);
	}));
}

// Rows that depend on the WebUI switch start out hidden while it is off;
// the change handlers take over once the page is in the document.
function shownWhen(rowNode, shown) {
	if (!shown)
		rowNode.style.display = 'none';
	return rowNode;
}

function radioInput(id, value, selected, label, description) {
	return E('label', { 'style': 'display: block; margin-top: .35em;' }, [
		E('input', {
			'id': id,
			'type': 'radio',
			'name': 'oxidns-setting-webui-source',
			'value': value,
			'checked': selected ? 'checked' : null,
			'style': 'margin-right: .5em;',
			'change': function(ev) {
				applyWebuiRules();
			}
		}),
		label,
		E('div', { 'class': 'cbi-value-description', 'style': 'margin-left: 1.5em;' }, description)
	]);
}

function selectedWebuiSource() {
	var custom = node('oxidns-setting-webui-source-custom');
	if (custom && custom.checked)
		return 'custom';
	return 'official';
}

function webuiSwitchedOn() {
	var webui = node('oxidns-setting-webui-enabled');
	return !!(webui && webui.checked && !webui.disabled);
}

// The minimal bundle is built without the API and WebUI: selecting it forces
// the WebUI off, and it cannot be picked while the WebUI is on.
function applyBundleWebuiRules() {
	var webui = node('oxidns-setting-webui-enabled');
	if (!webui)
		return;

	if (field('oxidns-setting-core-bundle') === 'minimal') {
		webui.checked = false;
		webui.disabled = true;
	}
	else {
		webui.disabled = false;
	}
	applyWebuiRules();
}

function applyWebuiRules() {
	var enabled = webuiSwitchedOn();
	var custom = selectedWebuiSource() === 'custom';
	var bundleSelectNode = node('oxidns-setting-core-bundle');
	var minimalOption = bundleSelectNode ? bundleSelectNode.querySelector('option[value="minimal"]') : null;
	var sourceRow = node('oxidns-setting-webui-source-row');
	var urlRow = node('oxidns-setting-webui-url-row');
	var installRow = node('oxidns-setting-webui-install-row');

	if (minimalOption) {
		minimalOption.disabled = enabled || availableBundles().indexOf('minimal') < 0;
		minimalOption.textContent = bundleLabel('minimal');
	}

	if (sourceRow)
		sourceRow.style.display = enabled ? '' : 'none';
	if (urlRow)
		urlRow.style.display = (enabled && custom) ? '' : 'none';
	if (installRow)
		installRow.style.display = (enabled && custom) ? 'flex' : 'none';
}

function saveSettings(restart) {
	var payload = {
		core_repository: field('oxidns-setting-core-repository') || 'svenshi/oxidns',
		core_bundle: field('oxidns-setting-core-bundle') || 'full',
		working_dir: field('oxidns-setting-working-dir') || '/var/lib/oxidns',
		download_proxy: field('oxidns-setting-download-proxy'),
		github_token: field('oxidns-setting-github-token'),
		clear_download_proxy: checked('oxidns-setting-clear-download-proxy'),
		clear_github_token: checked('oxidns-setting-clear-github-token'),
		log_syslog: checked('oxidns-setting-log-syslog') ? '1' : '0',
		webui_enabled: webuiSwitchedOn(),
		webui_source: selectedWebuiSource(),
		webui_url: field('oxidns-setting-webui-url').trim(),
		restart: !!restart
	};

	ui.showModal(_('OxiDNS'), [
		E('p', {}, restart ? _('Saving settings and restarting service...') : _('Saving settings...'))
	]);

	return L.resolveDefault(callSettingsSave(
		payload.core_repository,
		payload.core_bundle,
		payload.working_dir,
		payload.download_proxy,
		payload.github_token,
		payload.clear_download_proxy,
		payload.clear_github_token,
		payload.log_syslog,
		payload.webui_enabled,
		payload.webui_source,
		payload.webui_url,
		payload.restart
	), null).then(function(result) {
		ui.hideModal();
		if (!result || result.ok === false) {
			setStatus((result && (result.message || result.error)) || _('Failed to save settings'), true);
			return;
		}
		settingsState = result;
		applySavedSettings(result);
		setStatus(result.message || _('Settings saved.'), false);
		if (result.bundle_mismatch)
			return confirmBundleRepair(result);
	}).catch(function(err) {
		ui.hideModal();
		setStatus(err.message || String(err), true);
	});
}

function applySavedSettings(result) {
	var logSyslog = node('oxidns-setting-log-syslog');
	if (logSyslog)
		logSyslog.checked = result.log_syslog !== false;
	var proxy = node('oxidns-setting-download-proxy');
	if (proxy)
		proxy.value = result.download_proxy || '';
	var token = node('oxidns-setting-github-token');
	if (token)
		token.value = '';
	setClearOptionVisible('oxidns-setting-clear-download-proxy', result.download_proxy_set);
	setClearOptionVisible('oxidns-setting-clear-github-token', result.github_token_set);
	setDescription('oxidns-setting-download-proxy-description', proxyDescription());
	setDescription('oxidns-setting-github-token-description', tokenDescription(result.github_token_set));
}

function callWithRpcTimeout(call, seconds) {
	if (!seconds)
		return call();

	var previousTimeout = L.env.rpctimeout;
	L.env.rpctimeout = seconds;

	return call().then(function(result) {
		if (previousTimeout === undefined)
			delete L.env.rpctimeout;
		else
			L.env.rpctimeout = previousTimeout;
		return result;
	}, function(err) {
		if (previousTimeout === undefined)
			delete L.env.rpctimeout;
		else
			L.env.rpctimeout = previousTimeout;
		throw err;
	});
}

function replaceContent(target, content) {
	if (!target)
		return;

	while (target.firstChild)
		target.removeChild(target.firstChild);

	if (content === null || content === undefined)
		return;

	if (Array.isArray(content)) {
		for (var i = 0; i < content.length; i++)
			target.appendChild(content[i]);
	} else if (content.nodeType) {
		target.appendChild(content);
	} else {
		target.textContent = String(content);
	}
}

function showProgressModal(label) {
	var logNode = E('pre', {
		'id': 'oxidns-settings-progress-log',
		'style': [
			'box-sizing: border-box',
			'width: 100%',
			'min-height: 14em',
			'max-height: 40vh',
			'overflow: auto',
			'padding: 1em',
			'border: 1px solid #ccc',
			'background: #111',
			'color: #eee',
			'white-space: pre-wrap',
			'font-family: monospace',
			'font-size: 12px',
			'line-height: 1.45'
		].join(';')
	}, _('Waiting for command output...'));
	var resultNode = E('div', { 'id': 'oxidns-settings-progress-result' });
	var closeButton = E('button', {
		'class': 'btn cbi-button cbi-button-neutral',
		'disabled': 'disabled',
		'click': function(ev) {
			ev.preventDefault();
			ui.hideModal();
		}
	}, _('Close'));

	ui.showModal(_('OxiDNS'), [
		E('p', { 'id': 'oxidns-settings-progress-status' }, label),
		E('div', { 'class': 'cbi-value-title', 'style': 'margin-bottom: .35em;' }, _('Command output')),
		logNode,
		resultNode,
		E('div', { 'class': 'right', 'style': 'margin-top: 1em;' }, closeButton)
	]);

	return {
		log: logNode,
		result: resultNode,
		closeButton: closeButton,
		status: node('oxidns-settings-progress-status')
	};
}

function refreshProgressLog(logNode) {
	return L.resolveDefault(callCoreProgress(), null).then(function(result) {
		if (!result || result.ok === false)
			return;

		logNode.textContent = result.text || _('Waiting for command output...');
		logNode.scrollTop = logNode.scrollHeight;
	});
}

function finishProgress(uiNodes, failed, message) {
	if (uiNodes.status)
		uiNodes.status.textContent = failed ? _('Operation failed') : _('Operation completed.');
	replaceContent(uiNodes.result, E('p', {}, message));
	uiNodes.closeButton.disabled = false;
	uiNodes.closeButton.removeAttribute('disabled');
}

// Downloads and reinstalls take long: show the backend's progress log while
// the call runs, the same way the Core page does.
function runSettingsAction(label, call, timeout) {
	var uiNodes = showProgressModal(label);
	var timer = window.setInterval(function() {
		refreshProgressLog(uiNodes.log);
	}, 1000);
	window.setTimeout(function() {
		refreshProgressLog(uiNodes.log);
	}, 500);

	return L.resolveDefault(callWithRpcTimeout(call, timeout), null).then(function(result) {
		window.clearInterval(timer);
		return refreshProgressLog(uiNodes.log).then(function() {
			if (!result || result.ok === false) {
				finishProgress(uiNodes, true, (result && (result.message || result.error)) || _('Operation failed'));
				return;
			}
			finishProgress(uiNodes, false, _('Operation completed.'));
			return refreshView();
		});
	}).catch(function(err) {
		window.clearInterval(timer);
		return refreshProgressLog(uiNodes.log).then(function() {
			finishProgress(uiNodes, true, (err && err.message) || String(err));
		});
	});
}

function refreshView() {
	return L.resolveDefault(callSettingsRead(), null).then(function(result) {
		if (!result || result.ok === false)
			return;

		var fresh = renderSettings(result);
		if (rootNode && rootNode.parentNode)
			rootNode.parentNode.replaceChild(fresh, rootNode);
		rootNode = fresh;
	});
}

function handleWebuiInstall() {
	return runSettingsAction(_('Downloading and installing WebUI...'), callWebuiInstall, 300);
}

function handleReinstall() {
	return runSettingsAction(_('Repair reinstalling OxiDNS core...'), callCoreReinstall, 300);
}

function mismatchText(installed, selected) {
	return _('The installed core is the %s bundle, but the settings select %s.').format(installed, selected);
}

var repairNote = _('Repair Reinstall installs the selected bundle at the current version and applies the configured WebUI source.');

// After a save changed the selected bundle: offer to repair right away.
function confirmBundleRepair(result) {
	return new Promise(function(resolve) {
		ui.showModal(_('Bundle mismatch'), [
			E('p', {}, mismatchText(result.installed_bundle || '-', result.core_bundle || '-')),
			E('p', { 'class': 'cbi-section-descr' }, repairNote),
			E('div', { 'class': 'right', 'style': 'margin-top: 1em;' }, [
				E('button', {
					'class': 'btn cbi-button cbi-button-neutral',
					'click': function(ev) {
						ev.preventDefault();
						ui.hideModal();
						resolve();
					}
				}, _('Not now')),
				' ',
				E('button', {
					'class': 'btn cbi-button cbi-button-action',
					'click': function(ev) {
						ev.preventDefault();
						ui.hideModal();
						resolve(handleReinstall());
					}
				}, _('Repair Reinstall'))
			])
		]);
	});
}

function bundleMismatchNotice() {
	if (!settingsState.bundle_mismatch)
		return '';

	return E('div', {
		'id': 'oxidns-settings-bundle-mismatch',
		'class': 'alert-message warning',
		'style': 'margin: 1em 0;'
	}, [
		E('p', { 'style': 'margin: 0;' }, mismatchText(settingsState.installed_bundle || '-', settingsState.core_bundle || '-')),
		E('p', { 'class': 'cbi-value-description', 'style': 'margin: .25em 0 0 0;' }, repairNote),
		E('div', { 'style': 'margin-top: .5em;' }, [
			E('button', {
				'class': 'btn cbi-button cbi-button-action',
				'click': function(ev) {
					ev.preventDefault();
					return handleReinstall();
				}
			}, _('Repair Reinstall'))
		])
	]);
}

function renderSettings(settings) {
	settingsState = settings || {};
	var webuiOn = settingsState.webui_enabled !== false;
	var source = settingsState.webui_source || 'official';
	var customOn = webuiOn && source === 'custom';

	var rows = [
		row(_('Core repository'), textInput('oxidns-setting-core-repository', settingsState.core_repository || 'svenshi/oxidns')),
		row(_('Core bundle'), bundleSelect('oxidns-setting-core-bundle', settingsState.core_bundle || 'full')),
		row(_('Working directory'), textInput('oxidns-setting-working-dir', settingsState.working_dir || '/var/lib/oxidns')),
		row(_('Write to system log'), E('div', {}, [
			E('input', {
				'id': 'oxidns-setting-log-syslog',
				'type': 'checkbox',
				'checked': settingsState.log_syslog !== false ? 'checked' : null
			}),
			E('div', { 'class': 'cbi-value-description' },
				_('When disabled, the LuCI log page no longer shows new runtime logs. Restart OxiDNS after changing this setting.'))
		])),
		row(_('Enable WebUI'), E('div', {}, [
			E('input', {
				'id': 'oxidns-setting-webui-enabled',
				'type': 'checkbox',
				'checked': webuiOn ? 'checked' : null,
				'disabled': settingsState.core_bundle === 'minimal' ? 'disabled' : null,
				'change': function(ev) {
					applyWebuiRules();
				}
			}),
			E('div', { 'class': 'cbi-value-description' },
				_('When enabled, the OxiDNS WebUI is served by the core management API after the next restart. The minimal bundle has no WebUI.'))
		])),
		shownWhen(row(_('WebUI source'), E('div', {}, [
			radioInput('oxidns-setting-webui-source-official', 'official', source === 'official',
				_('Official'), _('Use the WebUI bundled with the downloaded core archive.')),
			radioInput('oxidns-setting-webui-source-custom', 'custom', source === 'custom',
				_('Custom'), _('Download a WebUI archive from the address below at core install, repair reinstall or on request.'))
		]), 'oxidns-setting-webui-source-row'), webuiOn),
		shownWhen(row(_('WebUI archive URL'), E('div', {}, [
			textInput('oxidns-setting-webui-url', settingsState.webui_url || '', false, 'https://example.com/oxidns-webui.tar.gz'),
			E('div', { 'class': 'cbi-value-description' },
				_('An http(s) address of a .tar.gz or .zip archive with an index.html at its root or in a single wrapper directory. The GitHub token is never sent to it.'))
		]), 'oxidns-setting-webui-url-row'), customOn),
		row(_('Download proxy'), secretSettingInput(
			textInput('oxidns-setting-download-proxy', settingsState.download_proxy || '', false, _('Example: http://127.0.0.1:7890')),
			'oxidns-setting-download-proxy-description',
			proxyDescription(),
			'oxidns-setting-clear-download-proxy',
			_('Clear configured download proxy'),
			settingsState.download_proxy_set)),
		row(_('GitHub token'), secretSettingInput(
			textInput('oxidns-setting-github-token', '', true),
			'oxidns-setting-github-token-description',
			tokenDescription(settingsState.github_token_set),
			'oxidns-setting-clear-github-token',
			_('Clear configured GitHub token'),
			settingsState.github_token_set))
	];

	var map = E('div', { 'class': 'cbi-map' }, [
		E('h2', {}, _('OxiDNS Settings')),
		E('div', { 'class': 'cbi-map-descr' },
			_('Configure OxiDNS core download sources, runtime paths, and optional download credentials.')),
		bundleMismatchNotice(),
		E('div', { 'class': 'cbi-section' }, [
			E('div', { 'class': 'table cbi-section-table' }, rows),
			E('div', {
				'id': 'oxidns-setting-webui-install-row',
				'class': 'cbi-button-row',
				'style': 'display: %s; margin-top: 1em;'.format(customOn ? 'flex' : 'none')
			}, [
				E('button', {
					'class': 'btn cbi-button cbi-button-action',
					'click': function(ev) {
						ev.preventDefault();
						return handleWebuiInstall();
					}
				}, _('Download and install WebUI'))
			]),
			E('div', { 'class': 'cbi-button-row', 'style': 'display: flex; flex-wrap: wrap; gap: .5em; margin-top: 1em;' }, [
				E('button', {
					'class': 'btn cbi-button cbi-button-positive',
					'click': function(ev) {
						ev.preventDefault();
						return saveSettings(false);
					}
				}, _('Save Settings')),
				E('button', {
					'class': 'btn cbi-button cbi-button-action',
					'click': function(ev) {
						ev.preventDefault();
						return saveSettings(true);
					}
				}, _('Save & Restart'))
			]),
			E('div', { 'id': 'oxidns-settings-status', 'style': 'margin-top: 1em;' })
		])
	]);

	return map;
}

return view.extend({
	load: function() {
		return L.resolveDefault(callSettingsRead(), {});
	},

	render: function(settings) {
		rootNode = renderSettings(settings);
		return rootNode;
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
