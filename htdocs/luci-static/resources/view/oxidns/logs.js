'use strict';
'require view';
'require rpc';
'require poll';

var callLogsRecent = rpc.declare({
	object: 'luci.oxidns',
	method: 'logs_recent',
	params: [ 'limit', 'channel' ],
	expect: {}
});

var LOG_LIMIT = 100;
var CHANNELS = [ 'app', 'core' ];

function newViewState() {
	return {
		lines: [],
		pending: [],
		rawLines: [],
		paused: false,
		followTail: true,
		clearBaseline: null
	};
}

// Each tab keeps its own pause/clear/scroll state so switching tabs never
// mixes the two syslog channels.
var views = {
	core: newViewState(),
	app: newViewState()
};
var active = 'app';

function currentView() {
	return views[active];
}

function byId(id) {
	return document.getElementById(id);
}

function normalizeLines(result) {
	var lines = result && result.lines;
	return Array.isArray(lines) ? lines : [];
}

function trimClearedLines(view, lines) {
	var baseline = view.clearBaseline;
	var remove = 0;

	if (!baseline || !baseline.length)
		return lines;

	for (var i = Math.min(baseline.length, lines.length); i > 0; i--) {
		var match = true;

		for (var j = 0; j < i; j++) {
			if (baseline[baseline.length - i + j] !== lines[j]) {
				match = false;
				break;
			}
		}

		if (match) {
			remove = i;
			break;
		}
	}

	if (remove > 0)
		return lines.slice(remove);

	return lines;
}

function afterPaint(fn) {
	if (window.requestAnimationFrame)
		window.requestAnimationFrame(fn);
	else
		window.setTimeout(fn, 0);
}

function isNearBottom(node) {
	return node.scrollHeight - node.scrollTop - node.clientHeight < 24;
}

function scrollLogToBottom() {
	var log = byId('oxidns-log-lines');
	if (log)
		log.scrollTop = log.scrollHeight;
}

function renderLines() {
	var log = byId('oxidns-log-lines');
	if (!log)
		return;

	var view = currentView();
	var shouldFollow = view.followTail || isNearBottom(log);
	log.textContent = view.lines.join('\n');

	if (shouldFollow) {
		view.followTail = true;
		afterPaint(scrollLogToBottom);
	}
}

function updatePauseButton() {
	var button = byId('oxidns-log-pause-toggle');
	if (!button)
		return;

	button.textContent = currentView().paused ? _('Resume') : _('Pause');
	button.className = 'btn cbi-button cbi-button-%s'.format(currentView().paused ? 'positive' : 'neutral');
}

function tabClass(channel) {
	return channel === active ? 'cbi-tab cbi-tab-active' : 'cbi-tab';
}

function updateTabs() {
	for (var i = 0; i < CHANNELS.length; i++) {
		var tab = byId('oxidns-log-tab-' + CHANNELS[i]);
		if (tab)
			tab.className = tabClass(CHANNELS[i]);
	}
}

function refreshLogs(channel) {
	var target = (channel === 'core' || channel === 'app') ? channel : active;

	return L.resolveDefault(callLogsRecent(LOG_LIMIT, target), null).then(function(result) {
		if (!result || result.ok === false)
			return;

		var view = views[target];
		view.rawLines = normalizeLines(result);

		var lines = trimClearedLines(view, view.rawLines);

		if (view.paused)
			view.pending = lines;
		else
			view.lines = lines;

		// A slow response from the previous tab must not repaint this one.
		if (target === active)
			renderLines();
	});
}

function setPaused(paused) {
	var view = currentView();
	view.paused = paused;
	if (!paused && view.pending.length) {
		view.lines = view.pending;
		view.pending = [];
	}
	updatePauseButton();
	renderLines();
}

function togglePaused() {
	return setPaused(!currentView().paused);
}

function clearLogs() {
	var view = currentView();
	var currentLines = view.paused && view.pending.length
		? view.pending.slice()
		: view.lines.slice();
	var baseline = view.rawLines.length
		? view.rawLines.slice()
		: currentLines;

	if (baseline.length)
		view.clearBaseline = baseline;

	view.lines = [];
	view.pending = [];
	view.followTail = true;
	renderLines();
}

function selectChannel(channel) {
	if (channel === active || !views[channel])
		return;

	active = channel;
	updateTabs();
	updatePauseButton();
	renderLines();
	return refreshLogs(active);
}

function controlButton(label, handler, style) {
	return E('button', {
		'class': 'btn cbi-button cbi-button-%s'.format(style || 'neutral'),
		'click': function(ev) {
			ev.preventDefault();
			return handler();
		}
	}, label);
}

return view.extend({
	load: function() {
		return Promise.resolve({
			ok: true,
			source: 'logread',
			lines: []
		});
	},

	render: function(initial) {
		views.app = newViewState();
		views.app.lines = normalizeLines(initial);
		views.app.rawLines = views.app.lines.slice();
		views.core = newViewState();
		active = 'app';
		window.setTimeout(function() { refreshLogs(active); }, 0);
		poll.add(refreshLogs, 1);

		return E('div', { 'class': 'cbi-map' }, [
			E('h2', {}, _('OxiDNS Logs')),
			E('div', { 'class': 'cbi-map-descr' },
				_('View recent OxiDNS core output or luci-app-oxidns activity from OpenWrt logread. Real-time install, upload and removal progress is shown on the Core page.')),
			E('div', { 'class': 'cbi-section' }, [
				E('ul', { 'class': 'cbi-tabmenu', 'id': 'oxidns-log-tabs' }, [
					E('li', { 'class': tabClass('app'), 'id': 'oxidns-log-tab-app' },
						E('a', {
							'href': '#',
							'click': function(ev) {
								ev.preventDefault();
								return selectChannel('app');
							}
						}, _('App logs'))),
					E('li', { 'class': tabClass('core'), 'id': 'oxidns-log-tab-core' },
						E('a', {
							'href': '#',
							'click': function(ev) {
								ev.preventDefault();
								return selectChannel('core');
							}
						}, _('Core logs')))
				]),
				E('div', {
					'class': 'cbi-button-row',
					'style': 'display: flex; flex-wrap: wrap; gap: .5em; margin-bottom: 1.5em;'
				}, [
					E('button', {
						'id': 'oxidns-log-pause-toggle',
						'class': 'btn cbi-button cbi-button-neutral',
						'click': function(ev) {
							ev.preventDefault();
							return togglePaused();
						}
					}, _('Pause')),
					controlButton(_('Refresh'), refreshLogs, 'action'),
					controlButton(_('Clear'), clearLogs, 'negative')
				]),
				E('pre', {
					'id': 'oxidns-log-lines',
					'scroll': function(ev) {
						currentView().followTail = isNearBottom(ev.target);
					},
					'style': 'min-height: 560px; max-height: 72vh; overflow: auto; margin-top: .25em; padding: 1em; background: #111; color: #ddd; white-space: pre-wrap; overflow-wrap: anywhere;'
				}, views.app.lines.join('\n'))
			])
		]);
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
