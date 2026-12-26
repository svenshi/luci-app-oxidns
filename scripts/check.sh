#!/bin/sh

set -eu

node -e "for (const f of ['htdocs/luci-static/resources/view/oxidns/overview.js','htdocs/luci-static/resources/view/oxidns/core.js','htdocs/luci-static/resources/view/oxidns/config.js','htdocs/luci-static/resources/view/oxidns/override.js','htdocs/luci-static/resources/view/oxidns/logs.js','htdocs/luci-static/resources/view/oxidns/settings.js']) new Function(require('fs').readFileSync(f,'utf8'));"
node -e "for (const f of ['root/usr/share/luci/menu.d/luci-app-oxidns.json','root/usr/share/rpcd/acl.d/luci-app-oxidns.json','root/usr/share/oxidns/targets.json']) JSON.parse(require('fs').readFileSync(f,'utf8'));"
node <<'NODE'
const fs = require('fs');

const required = new Set();
for (const file of [
	'htdocs/luci-static/resources/view/oxidns/overview.js',
	'htdocs/luci-static/resources/view/oxidns/core.js',
	'htdocs/luci-static/resources/view/oxidns/config.js',
	'htdocs/luci-static/resources/view/oxidns/override.js',
	'htdocs/luci-static/resources/view/oxidns/logs.js',
	'htdocs/luci-static/resources/view/oxidns/settings.js',
]) {
	const source = fs.readFileSync(file, 'utf8');
	const re = /_\(\s*(['"])((?:\\.|[^\\])*?)\1\s*\)/g;
	let match;
	while ((match = re.exec(source)))
		required.add(Function(`return ${match[1]}${match[2]}${match[1]}`)());
}

const menu = JSON.parse(fs.readFileSync('root/usr/share/luci/menu.d/luci-app-oxidns.json', 'utf8'));
for (const entry of Object.values(menu)) {
	if (entry.title)
		required.add(entry.title);
}

function poIds(file) {
	const ids = new Set();
	const content = fs.readFileSync(file, 'utf8');
	const re = /^msgid "((?:\\.|[^"\\])*)"$/mg;
	let match;
	while ((match = re.exec(content))) {
		const id = JSON.parse(`"${match[1]}"`);
		if (id)
			ids.add(id);
	}
	return ids;
}

const pot = poIds('po/templates/oxidns.pot');
const zh = poIds('po/zh_Hans/oxidns.po');
const failures = [];
for (const [label, ids] of [['POT', pot], ['zh_Hans PO', zh]]) {
	for (const id of [...required].sort()) {
		if (!ids.has(id))
			failures.push(`${label} missing msgid: ${id}`);
	}
}
for (const id of [...pot].sort()) {
	if (!required.has(id))
		failures.push(`POT stale msgid: ${id}`);
}
if (failures.length) {
	console.error(failures.join('\n'));
	process.exit(1);
}
NODE
node <<'NODE'
const fs = require('fs');
const path = require('path');

// Every uppercase variable referenced in a lib must be declared in that lib
// (local or module-private constant), defined in the entry file, or be one of
// the documented cross-module state variables. This catches accidental
// coupling introduced while moving functions out of the monolith.
const topLevelAssign = /^([A-Z][A-Z0-9_]*)=/gm;
const mainSource = fs.readFileSync('root/usr/libexec/rpcd/luci.oxidns', 'utf8');
const allowedGlobals = new Set();
for (const match of mainSource.matchAll(topLevelAssign))
	allowedGlobals.add(match[1]);
for (const name of [
	'CONFIG_PATH', 'WORKING_DIR', 'SERVICE_NAME', 'CORE_REPOSITORY', 'CORE_BUNDLE',
	'LOG_SYSLOG', 'DOWNLOAD_PROXY', 'GITHUB_TOKEN',
	'DOWNLOAD_ERROR', 'DOWNLOAD_RC',
	'SELECT_TAG', 'SELECT_ASSET_NAME', 'SELECT_URL', 'SELECT_SHA256', 'SELECT_SIZE',
	'CORE_TMP_DIR', 'UPLOAD_PATH', 'RUNTIME_CONFIG_PATH',
])
	allowedGlobals.add(name);

const libDir = 'root/usr/share/oxidns/rpcd/lib';
const failures = [];
for (const file of fs.readdirSync(libDir).filter((name) => name.endsWith('.sh')).sort()) {
	const source = fs.readFileSync(path.join(libDir, file), 'utf8');
	const allowed = new Set(allowedGlobals);
	for (const match of source.matchAll(topLevelAssign))
		allowed.add(match[1]);
	for (const match of source.matchAll(/^[ \t]*local[ \t]+([A-Z][A-Z0-9_ \t]+)/gm)) {
		for (const name of match[1].trim().split(/[ \t]+/))
			allowed.add(name);
	}
	for (const match of source.matchAll(/\$\{?([A-Z][A-Z0-9_]*)\}?/g)) {
		if (!allowed.has(match[1]))
			failures.push(`${file}: undeclared cross-module global ${match[1]}`);
	}
}
if (failures.length) {
	console.error(failures.join('\n'));
	process.exit(1);
}
NODE
for script in scripts/po2lmo.mjs scripts/strip-tar-eof.mjs scripts/write-apk-data-tar.mjs scripts/write-ar-archive.mjs; do
	node --check "$script"
done
LMO_DIR="$(mktemp -d "${TMPDIR:-/tmp}/oxidns-lmo-check.XXXXXX")"
trap 'rm -rf "$LMO_DIR"' EXIT
for locale in zh_Hans ru; do
	po_file="po/$locale/oxidns.po"
	node scripts/po2lmo.mjs "$po_file" "$LMO_DIR/oxidns.$locale.lmo"
	test -s "$LMO_DIR/oxidns.$locale.lmo"
	if command -v msgfmt >/dev/null 2>&1; then
		msgfmt --check "$po_file" -o /dev/null
	fi
done
sh -n root/usr/libexec/rpcd/luci.oxidns
for lib in root/usr/share/oxidns/rpcd/lib/*.sh; do
	sh -n "$lib"
done
sh -n root/etc/init.d/oxidns
sh -n scripts/build-luci-package.sh
sh -n scripts/integration-check.sh
sh -n scripts/service-check.sh
sh -n scripts/release-check.sh
