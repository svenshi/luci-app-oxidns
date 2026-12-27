#!/bin/sh

set -eu

# The frontend contract gate asks the entry script for its `list`; it must
# load the in-tree libraries for that.
OXIDNS_LIB_DIR="$PWD/root/usr/share/oxidns/rpcd/lib"
export OXIDNS_LIB_DIR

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
	for (const id of [...ids].sort()) {
		if (!required.has(id))
			failures.push(`${label} stale msgid: ${id}`);
	}
}
if (failures.length) {
	console.error(failures.join('\n'));
	process.exit(1);
}
NODE
node <<'NODE'
const fs = require('fs');
const path = require('path');
const { execFileSync } = require('child_process');

// Frontend/backend contract: every rpc helper a view uses is declared in that
// view (view files do not share scope), its method exists in the backend's
// `list`, and its positional params match the published signature.
const list = JSON.parse(execFileSync('sh', ['root/usr/libexec/rpcd/luci.oxidns', 'list'], { encoding: 'utf8' }));
const viewDir = 'htdocs/luci-static/resources/view/oxidns';
const failures = [];
for (const file of fs.readdirSync(viewDir).filter((name) => name.endsWith('.js')).sort()) {
	const source = fs.readFileSync(path.join(viewDir, file), 'utf8');
	const declared = new Set();
	const signatures = [];
	for (const match of source.matchAll(/rpc\.declare\(\{([\s\S]*?)\}\)/g)) {
		const body = match[1];
		const method = (body.match(/method:\s*'([a-z_]+)'/) || [])[1];
		const params = (((body.match(/params:\s*\[([^\]]*)\]/) || [])[1] || '').match(/'[^']*'/g) || []).map((s) => s.replace(/'/g, ''));
		signatures.push({ method, params });
	}
	for (const match of source.matchAll(/var\s+(call[A-Za-z0-9_]*)\s*=|function\s+(call[A-Z][A-Za-z0-9_]*)\s*\(/g))
		declared.add(match[1] || match[2]);
	for (const match of source.matchAll(/\b(call[A-Z][A-Za-z0-9_]*)\b/g)) {
		if (!declared.has(match[1]))
			failures.push(`${file}: rpc helper ${match[1]} is used but not declared in this view`);
	}
	for (const { method, params } of signatures) {
		if (!(method in list)) {
			failures.push(`${file}: rpc method ${method} is not published by the backend`);
			continue;
		}
		const signature = Object.keys(list[method]);
		if (JSON.stringify(signature) !== JSON.stringify(params))
			failures.push(`${file}: ${method} params [${params}] differ from the backend signature [${signature}]`);
	}
}
if (failures.length) {
	console.error(failures.join('\n'));
	process.exit(1);
}
NODE
node <<'NODE'
const fs = require('fs');

// targets.json (schema 2) lists the bundles published per target; "full"
// exists everywhere and is the default.
const targets = JSON.parse(fs.readFileSync('root/usr/share/oxidns/targets.json', 'utf8'));
if (targets.schema_version !== 2) {
	console.error('targets.json: schema_version must be 2');
	process.exit(1);
}
const failures = [];
for (const target of targets.targets) {
	if (!Array.isArray(target.bundles) || !target.bundles.includes('full'))
		failures.push(`targets.json: ${target.rust_target} must list bundles including full`);
	for (const bundle of target.bundles || [])
		if (!['full', 'standard', 'minimal'].includes(bundle))
			failures.push(`targets.json: ${target.rust_target} lists unknown bundle ${bundle}`);
}
// The override library and the render script must agree on the option names.
const overrideLib = fs.readFileSync('root/usr/share/oxidns/rpcd/lib/config-override.sh', 'utf8');
const renderScript = fs.readFileSync('root/usr/share/oxidns/render-runtime-config.sh', 'utf8');
const overrideKeys = [...overrideLib.matchAll(/"([a-z_]+)=" \+/g)].map((m) => m[1]);
if (overrideKeys.length !== 15) {
	console.error(`config-override.sh: expected 15 override options, found ${overrideKeys.length}`);
	process.exit(1);
}
for (const key of overrideKeys)
	if (!renderScript.includes(`uci_get_override ${key})`))
		failures.push(`render-runtime-config.sh does not read override option ${key}`);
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
