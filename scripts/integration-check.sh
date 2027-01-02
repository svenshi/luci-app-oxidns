#!/bin/sh

set -eu

# Git Bash (MSYS) rewrites path-like environment values on the way to native
# programs such as yq.exe; keep them verbatim. No effect on other hosts.
export MSYS2_ENV_CONV_EXCL='*'

# Tests drive the entry script from the checkout; point it at the in-tree libs.
OXIDNS_LIB_DIR="$PWD/root/usr/share/oxidns/rpcd/lib"
export OXIDNS_LIB_DIR
command -v yq >/dev/null 2>&1 || {
	printf 'yq is required for integration checks\n' >&2
	exit 1
}

json_ok() {
	node -e "const s=require('fs').readFileSync(0,'utf8'); const v=JSON.parse(s); if (!($1)) { console.error('unexpected reply: ' + s.trim()); process.exit(1); }"
}

tar_has_member() {
	tar -tzf "$1" | awk -v member="$2" '
		{
			path = $0;
			sub(/^\.\//, "", path);
			sub(/\/$/, "", path);
			if (path == member)
				found = 1;
		}
		END { exit found ? 0 : 1 }
	'
}

tar_member_contains() {
	tar -xOzf "$1" "$2" 2>/dev/null | grep -q "$3"
}

# Greps the uncompressed content of a tar member that is a tar.gz itself
# (the control.tar.gz inside an ipk).
tar_nested_member_contains() {
	outer="$1"
	inner="$2"
	pattern="$3"
	nested="$(mktemp "${TMPDIR:-/tmp}/luci-app-oxidns-nested.XXXXXX")"
	if ! tar -xOf "$outer" "$inner" > "$nested" 2>/dev/null; then
		rm -f "$nested"
		return 1
	fi
	if tar -xOzf "$nested" 2>/dev/null | grep -q "$pattern"; then
		rm -f "$nested"
		return 0
	fi
	rm -f "$nested"
	return 1
}

# Prints one member of a tar.gz that is itself a member of an ipk.
tar_nested_member_text() {
	outer="$1"
	inner="$2"
	member="$3"
	nested="$(mktemp "${TMPDIR:-/tmp}/luci-app-oxidns-nested.XXXXXX")"
	if ! tar -xOf "$outer" "$inner" > "$nested" 2>/dev/null &&
		! tar -xOf "$outer" "./$inner" > "$nested" 2>/dev/null; then
		rm -f "$nested"
		return 1
	fi
	# GNU tar keeps the ./ prefix of members created from a directory.
	if ! tar -xOzf "$nested" "$member" 2>/dev/null && ! tar -xOzf "$nested" "./$member" 2>/dev/null; then
		rc=1
	else
		rc=0
	fi
	rm -f "$nested"
	return "$rc"
}

# Succeeds when the postinst on stdin runs the migration before installing the
# package default, so a migrated config wins over the default.
postinst_installs_default_after_migration() {
	awk '/migrate-legacy-config-path\.sh/ { migrate = NR } /install-default-config\.sh/ { install = NR } END { exit (migrate && install && migrate < install) ? 0 : 1 }'
}

apk_data_has_checksum() {
	gzip -dc "$1" | grep -q 'APK-TOOLS.checksum.SHA1='
}

tar_nested_has_member() {
	outer="$1"
	inner="$2"
	member="$3"
	nested="$(mktemp "${TMPDIR:-/tmp}/luci-app-oxidns-nested.XXXXXX")"
	if ! tar -xOf "$outer" "$inner" > "$nested" 2>/dev/null &&
		! tar -xOf "$outer" "./$inner" > "$nested" 2>/dev/null; then
		rm -f "$nested"
		return 1
	fi

	if tar -tzf "$nested" | awk -v member="$member" '
		{
			path = $0;
			sub(/^\.\//, "", path);
			if (path == member)
				found = 1;
		}
		END { exit found ? 0 : 1 }
	'; then
		rm -f "$nested"
		return 0
	fi

	rm -f "$nested"
	return 1
}

assert_unsafe_upload_rejected() {
	upload="$1"
	printf '{"path":"%s"}' "$upload" |
		root/usr/libexec/rpcd/luci.oxidns call core_upload_install |
		json_ok "v.ok === false && v.code === 'uploaded_archive_unsafe'"
}

# Hosts such as Git Bash cannot create symlinks (ln -s copies instead); the
# link-related archive checks are skipped there and run on Linux CI.
SYMLINK_PROBE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/oxidns-symlink-probe.XXXXXX")"
printf 'x\n' > "$SYMLINK_PROBE_DIR/target"
ln -s "$SYMLINK_PROBE_DIR/target" "$SYMLINK_PROBE_DIR/link" 2>/dev/null || true
if [ -L "$SYMLINK_PROBE_DIR/link" ]; then
	SYMLINKS_WORK=1
else
	SYMLINKS_WORK=0
fi
rm -rf "$SYMLINK_PROBE_DIR"

# jsonfilter double for hosts without OpenWrt's jsonfilter. Supports the
# -i, -e, -t and -q flags and @.a.b / @.a[*] expressions used by the backend.
write_jsonfilter_double() {
	cat > "$1" <<'EOF'
#!/usr/bin/env node
const fs = require('fs');
const args = process.argv.slice(2);
let file = null, exprs = [], typeOut = false;
for (let i = 0; i < args.length; i++) {
	if (args[i] === '-i') file = args[++i];
	else if (args[i] === '-e') exprs.push(args[++i]);
	else if (args[i] === '-t') typeOut = true;
	else if (args[i] === '-q' || args[i] === '-s') { /* accepted, ignored */ }
	else { console.error('unexpected jsonfilter argument: ' + args[i]); process.exit(1); }
}
const data = JSON.parse(fs.readFileSync(file === null ? 0 : file, 'utf8'));
function get(obj, path) {
	if (path.length === 0) return [obj];
	const [head, ...rest] = path;
	if (head === '*') return Array.isArray(obj) ? obj.flatMap(v => get(v, rest)) : [];
	if (obj === null || typeof obj !== 'object' || !(head in obj)) return [];
	return get(obj[head], rest);
}
const out = [];
for (const expr of exprs) {
	if (expr !== '@' && !expr.startsWith('@.')) process.exit(1);
	const path = expr === '@' ? [] : expr.slice(2).replace(/\[\*\]/g, '.*').split('.').filter(Boolean);
	const values = get(data, path).filter(v => v !== undefined);
	if (!values.length) process.exit(1);
	for (const v of values)
		out.push(typeOut ? (v === null ? 'null' : Array.isArray(v) ? 'array' : typeof v)
			: (typeof v === 'string' ? v : JSON.stringify(v)));
}
console.log(out.join('\n'));
EOF
	chmod 755 "$1"
}

# Builds a stored (uncompressed) zip from name=file pairs: mkzip out.zip name=file ...
write_mkzip_helper() {
	cat > "$1" <<'EOF'
const fs = require('fs');
const [out, ...pairs] = process.argv.slice(2);
const table = new Int32Array(256).map((_, n) => {
	let c = n;
	for (let k = 0; k < 8; k++) c = (c & 1) ? (0xEDB88320 ^ (c >>> 1)) : (c >>> 1);
	return c;
});
const crc32 = buf => {
	let c = -1;
	for (const b of buf) c = table[(c ^ b) & 0xFF] ^ (c >>> 8);
	return (c ^ -1) >>> 0;
};
const chunks = [], central = [];
let offset = 0;
for (const pair of pairs) {
	const eq = pair.indexOf('=');
	const name = Buffer.from(pair.slice(0, eq));
	const data = fs.readFileSync(pair.slice(eq + 1));
	const crc = crc32(data);
	const local = Buffer.alloc(30);
	local.writeUInt32LE(0x04034b50, 0); local.writeUInt16LE(20, 4); local.writeUInt16LE(0, 6);
	local.writeUInt16LE(0, 10); local.writeUInt16LE(0, 12); local.writeUInt32LE(crc, 14);
	local.writeUInt32LE(data.length, 18); local.writeUInt32LE(data.length, 22);
	local.writeUInt16LE(name.length, 26); local.writeUInt16LE(0, 28);
	chunks.push(local, name, data);
	const cen = Buffer.alloc(46);
	cen.writeUInt32LE(0x02014b50, 0); cen.writeUInt16LE(20, 4); cen.writeUInt16LE(20, 6);
	cen.writeUInt16LE(0, 10); cen.writeUInt16LE(0, 12); cen.writeUInt16LE(0, 14);
	cen.writeUInt32LE(crc, 16); cen.writeUInt32LE(data.length, 20); cen.writeUInt32LE(data.length, 24);
	cen.writeUInt16LE(name.length, 28); cen.writeUInt32LE(0, 38); cen.writeUInt32LE(offset, 42);
	central.push(Buffer.concat([cen, name]));
	offset += local.length + name.length + data.length;
}
const centralBuf = Buffer.concat(central);
const end = Buffer.alloc(22);
end.writeUInt32LE(0x06054b50, 0); end.writeUInt16LE(pairs.length, 8); end.writeUInt16LE(pairs.length, 10);
end.writeUInt32LE(centralBuf.length, 12); end.writeUInt32LE(offset, 16);
fs.writeFileSync(out, Buffer.concat([...chunks, centralBuf, end]));
EOF
}

# redact.sh: tokens and URL credentials must never reach the progress log.
REDACTED="$(
	. "$PWD/root/usr/share/oxidns/rpcd/lib/redact.sh"
	GITHUB_TOKEN='github-secret-token'
	DOWNLOAD_PROXY='http://user:pass@example.invalid:8080'
	printf '%s\n' "token=$GITHUB_TOKEN proxy=$DOWNLOAD_PROXY" | redact_stream
)"
printf '%s\n' "$REDACTED" | grep -q '\[redacted\]'
case "$REDACTED" in
	*github-secret-token*|*example.invalid*) exit 1 ;;
esac
REDACTED_URL="$(printf '%s\n' 'curl: (1) https://user:pass@example.invalid:8443/web.tar.gz failed; see http://plain.example/x' | sh -c '. "$1"; GITHUB_TOKEN=""; DOWNLOAD_PROXY=""; redact_stream' sh "$PWD/root/usr/share/oxidns/rpcd/lib/redact.sh")"
printf '%s\n' "$REDACTED_URL" | grep -q 'https://\[redacted\]@example.invalid:8443/web.tar.gz'
printf '%s\n' "$REDACTED_URL" | grep -q 'http://plain.example/x'
case "$REDACTED_URL" in
	*user:pass*) exit 1 ;;
esac

# Lib-level checks: with the backend split, individual helpers can be sourced
# and tested without driving the whole ubus entry point.
LIB_DIR="$PWD/root/usr/share/oxidns/rpcd/lib"
LIB_TEST_DIR="$(mktemp -d "${TMPDIR:-/tmp}/oxidns-lib-test.XXXXXX")"

# The progress log must go through the same redaction as error details.
PROGRESS_REDACT_OUT="$(
	TMP_ROOT="$LIB_TEST_DIR" sh -c '
		. "$1"
		. "$2"
		GITHUB_TOKEN=github-secret-token
		core_progress_log info "token=github-secret-token"
		cat "$3"
	' sh "$LIB_DIR/redact.sh" "$LIB_DIR/progress.sh" "$LIB_TEST_DIR/luci-oxidns/core-progress.log"
)"
printf '%s\n' "$PROGRESS_REDACT_OUT" | grep -q '\[redacted\]'
case "$PROGRESS_REDACT_OUT" in
	*github-secret-token*) exit 1 ;;
esac

bundle_name() {
	sh -c '. "$1"; asset_name_for_bundle "$2" "$3"' sh "$LIB_DIR/archive.sh" "$1" "$2"
}
test "$(bundle_name full x86_64-unknown-linux-musl)" = 'oxidns-x86_64-unknown-linux-musl.tar.gz'
test "$(bundle_name standard x86_64-unknown-linux-musl)" = 'oxidns-standard-x86_64-unknown-linux-musl.tar.gz'
test "$(bundle_name minimal aarch64-unknown-linux-musl)" = 'oxidns-minimal-aarch64-unknown-linux-musl.tar.gz'

# targets.json (schema 2) lists the bundles published per target; anything
# missing from the contract file means "every bundle".
bundles_for() {
	TARGETS_FILE="$1" sh -c '. "$1"; bundles_for_rust_target "$2"' sh "$LIB_DIR/target.sh" "$2"
}
test "$(bundles_for "$PWD/root/usr/share/oxidns/targets.json" x86_64-unknown-linux-musl)" = 'full standard minimal'
test "$(bundles_for "$PWD/root/usr/share/oxidns/targets.json" aarch64-unknown-linux-musl)" = 'full standard minimal'
test "$(bundles_for "$PWD/root/usr/share/oxidns/targets.json" i686-unknown-linux-musl)" = 'full'
test "$(bundles_for "$PWD/root/usr/share/oxidns/targets.json" riscv64-unknown-linux-musl)" = 'full standard minimal'
printf '{"schema_version":1,"targets":[{"rust_target":"x86_64-unknown-linux-musl","uname_arches":["x86_64"]}]}\n' > "$LIB_TEST_DIR/targets-v1.json"
test "$(bundles_for "$LIB_TEST_DIR/targets-v1.json" x86_64-unknown-linux-musl)" = 'full standard minimal'

write_jsonfilter_double "$LIB_TEST_DIR/jsonfilter"
DIGEST_A="$(node -e 'process.stdout.write("a".repeat(64))')"
DIGEST_B="$(node -e 'process.stdout.write("b".repeat(64))')"
cat > "$LIB_TEST_DIR/release.json" <<EOF
{"tag_name":"v1.2.3","assets":[
{"name":"oxidns-x86_64-unknown-linux-musl.tar.gz","browser_download_url":"https://example.invalid/full.tar.gz","digest":"sha256:$DIGEST_A","size":100},
{"name":"oxidns-minimal-x86_64-unknown-linux-musl.tar.gz","browser_download_url":"https://example.invalid/min.tar.gz","digest":"sha256:$DIGEST_B","size":50}
]}
EOF
SELECT_RESULT="$(
	PATH="$LIB_TEST_DIR:$PATH" TMP_ROOT="$LIB_TEST_DIR" sh -c '
		. "$1"
		select_release_asset "$2" oxidns-x86_64-unknown-linux-musl.tar.gz || exit 7
		printf "%s|%s|%s|%s|%s\n" "$SELECT_TAG" "$SELECT_ASSET_NAME" "$SELECT_URL" "$SELECT_SHA256" "$SELECT_SIZE"
	' sh "$LIB_DIR/archive.sh" "$LIB_TEST_DIR/release.json"
)"
test "$SELECT_RESULT" = "v1.2.3|oxidns-x86_64-unknown-linux-musl.tar.gz|https://example.invalid/full.tar.gz|$DIGEST_A|100"
SELECT_MISS_RC=0
PATH="$LIB_TEST_DIR:$PATH" TMP_ROOT="$LIB_TEST_DIR" sh -c '
	. "$1"
	select_release_asset "$2" does-not-exist.tar.gz
' sh "$LIB_DIR/archive.sh" "$LIB_TEST_DIR/release.json" || SELECT_MISS_RC=$?
test "$SELECT_MISS_RC" -ne 0

PATH_RESULT="$(
	sh -c '
		. "$1"
		for p in /var/lib/oxidns /var; do
			if valid_working_dir_setting "$p"; then printf "%s accept\n" "$p"; else printf "%s reject\n" "$p"; fi
		done
	' sh "$LIB_DIR/paths.sh"
)"
printf '%s\n' "$PATH_RESULT" | grep -q '^/var/lib/oxidns accept$'
printf '%s\n' "$PATH_RESULT" | grep -q '^/var reject$'

# Runtime metadata: render-runtime-config.sh writes key=value lines next to
# the runtime config; status and the init script read them instead of YAML.
printf 'api_listen=192.168.1.5:9199\nwebui_root=\n' > "$LIB_TEST_DIR/runtime.meta"
META_RESULT="$(RUNTIME_META_PATH="$LIB_TEST_DIR/runtime.meta" sh -c '. "$1"; printf "[%s][%s][%s]" "$(runtime_meta_value api_listen)" "$(runtime_meta_value webui_root)" "$(runtime_meta_value missing)"' sh "$LIB_DIR/yaml.sh")"
test "$META_RESULT" = '[192.168.1.5:9199][][]'
META_RESULT="$(RUNTIME_META_PATH="$LIB_TEST_DIR/missing.meta" sh -c '. "$1"; printf "[%s]" "$(runtime_meta_value api_listen)"' sh "$LIB_DIR/yaml.sh")"
test "$META_RESULT" = '[]'
URL_RESULT="$(sh -c '
	. "$1"
	printf "%s %s %s %s\n" "$(webui_url_for_listen "0.0.0.0:9199")" "$(webui_url_for_listen "192.168.1.5:9199")" "$(webui_url_for_listen "[::]:9199")" "$(webui_url_for_listen "127.0.0.1:9199")"
' sh "$LIB_DIR/yaml.sh")"
test "$URL_RESULT" = 'http://127.0.0.1:9199/ http://192.168.1.5:9199/ http://127.0.0.1:9199/ http://127.0.0.1:9199/'

# Log channels: "core" is oxidns[pid]:, "app" is luci-app-oxidns (with or
# without pid). The old core pattern also matched the app tag; these
# assertions pin down the fixed, separated behaviour.
cat > "$LIB_TEST_DIR/logread" <<'EOF'
#!/bin/sh
printf '%s\n' \
	'Jan  1 00:00:00 OpenWrt oxidns[123]: 2026-01-01T00:00:00+00:00 INFO oxidns::app: core line' \
	'Jan  1 00:00:01 OpenWrt luci-app-oxidns[456]: service restart succeeded' \
	'Jan  1 00:00:02 OpenWrt luci-app-oxidns: service start ignored: OxiDNS core is not installed'
EOF
chmod 755 "$LIB_TEST_DIR/logread"
read_channel() {
	PATH="$LIB_TEST_DIR:$PATH" TMP_ROOT="$LIB_TEST_DIR" sh -c '
		. "$1"
		read_logread_logs 20 "$2" "$3"
		cat "$2"
	' sh "$LIB_DIR/logs.sh" "$LIB_TEST_DIR/channel.log" "$1"
}
CORE_CHANNEL="$(read_channel core)"
printf '%s\n' "$CORE_CHANNEL" | grep -q 'core line'
! printf '%s\n' "$CORE_CHANNEL" | grep -q 'service restart succeeded'
! printf '%s\n' "$CORE_CHANNEL" | grep -q 'service start ignored'
APP_CHANNEL="$(read_channel app)"
printf '%s\n' "$APP_CHANNEL" | grep -q 'service restart succeeded'
printf '%s\n' "$APP_CHANNEL" | grep -q 'service start ignored'
! printf '%s\n' "$APP_CHANNEL" | grep -q 'core line'
DEFAULT_CHANNEL="$(PATH="$LIB_TEST_DIR:$PATH" TMP_ROOT="$LIB_TEST_DIR" sh -c '
	. "$1"
	read_logread_logs 20 "$2"
	cat "$2"
' sh "$LIB_DIR/logs.sh" "$LIB_TEST_DIR/channel.log")"
printf '%s\n' "$DEFAULT_CHANNEL" | grep -q 'core line'
! printf '%s\n' "$DEFAULT_CHANNEL" | grep -q 'service restart succeeded'

LIB_MISSING_RC=0
LIB_MISSING_OUT="$(OXIDNS_LIB_DIR="$LIB_TEST_DIR/nonexistent" root/usr/libexec/rpcd/luci.oxidns list 2>&1)" || LIB_MISSING_RC=$?
test "$LIB_MISSING_RC" -ne 0
printf '%s\n' "$LIB_MISSING_OUT" | node -e 'const v=JSON.parse(require("fs").readFileSync(0,"utf8")); if (v.code !== "lib_missing") process.exit(1);'

# Archive safety helpers shared by core and WebUI archives.
mkdir -p "$LIB_TEST_DIR/archive-ok/sub" "$LIB_TEST_DIR/archive-bad" "$LIB_TEST_DIR/archive-link"
printf 'ok\n' > "$LIB_TEST_DIR/archive-ok/index.html"
printf 'ok\n' > "$LIB_TEST_DIR/archive-ok/sub/app.js"
ln -s /etc/passwd "$LIB_TEST_DIR/archive-bad/passwd"
tar -czf "$LIB_TEST_DIR/archive-ok.tar.gz" -C "$LIB_TEST_DIR/archive-ok" index.html sub
tar -czf "$LIB_TEST_DIR/archive-link.tar.gz" -C "$LIB_TEST_DIR/archive-bad" passwd
printf '../escape\n' > "$LIB_TEST_DIR/escape.txt"
if tar -czf "$LIB_TEST_DIR/archive-parent.tar.gz" -C "$LIB_TEST_DIR" --transform 's|^|../|' escape.txt 2>/dev/null; then
	ARCHIVE_PARENT="$LIB_TEST_DIR/archive-parent.tar.gz"
else
	ARCHIVE_PARENT=""
fi
write_mkzip_helper "$LIB_TEST_DIR/mkzip.js"
# Relative paths: the helper is a native node process on every host.
(cd "$LIB_TEST_DIR" && node mkzip.js webui.zip "dist/index.html=archive-ok/index.html" "dist/app.js=archive-ok/sub/app.js" && node mkzip.js bad.zip "../escape=escape.txt")
archive_safe() {
	TMP_ROOT="$LIB_TEST_DIR" sh -c '. "$1"; . "$2"; validate_safe_archive "$3"' sh "$LIB_DIR/progress.sh" "$LIB_DIR/archive.sh" "$2" >/dev/null 2>&1
}
archive_safe tar "$LIB_TEST_DIR/archive-ok.tar.gz"
if [ "$SYMLINKS_WORK" = 1 ]; then
	! archive_safe tar "$LIB_TEST_DIR/archive-link.tar.gz"
else
	printf 'symlink archive check skipped: this host cannot create symlinks\n'
fi
if [ -n "$ARCHIVE_PARENT" ]; then
	! archive_safe tar "$ARCHIVE_PARENT"
fi
if command -v unzip >/dev/null 2>&1; then
	zip_safe() {
		TMP_ROOT="$LIB_TEST_DIR" sh -c '. "$1"; validate_safe_zip "$2"; printf "%s" "$?"' sh "$LIB_DIR/archive.sh" "$1"
	}
	test "$(zip_safe "$LIB_TEST_DIR/webui.zip")" = "0"
	test "$(zip_safe "$LIB_TEST_DIR/bad.zip")" = "1"
fi
rm -rf "$LIB_TEST_DIR"

scripts/check.sh
scripts/service-check.sh

root/usr/libexec/rpcd/luci.oxidns list | json_ok "'status' in v && 'core_install' in v && 'core_reinstall' in v && 'core_upload_install' in v && 'core_progress' in v && 'core_remove' in v && 'logs_recent' in v && 'config_override_read' in v && 'config_override_validate' in v && 'config_override_save' in v && 'settings_read' in v && 'settings_save' in v && 'webui_install' in v && !('config_basic_read' in v) && !('config_basic_save' in v)"
root/usr/libexec/rpcd/luci.oxidns call status | json_ok "v.ok === true && v.core && v.core.installed === false && v.core.bundle_mismatch === false && v.webui && v.webui.installed === false && v.webui.enabled === true && v.webui.source === 'official' && v.webui.custom_url_set === false && typeof v.webui.url === 'string' && typeof v.webui.local_only === 'boolean' && typeof v.webui.wildcard === 'boolean' && v.override_count === 0 && !('api' in v) && !('api_base_url' in v) && !('package' in v) && !('package_manager' in v)"
# With a rendered runtime config, the WebUI link follows its metadata.
STATUS_META_DIR="$(mktemp -d "${TMPDIR:-/tmp}/oxidns-status-meta.XXXXXX")"
printf 'api_listen=192.168.1.5:9199\nwebui_root=/usr/share/oxidns/webui\n' > "$STATUS_META_DIR/runtime.yaml.meta"
OXIDNS_RUNTIME_CONFIG_PATH="$STATUS_META_DIR/runtime.yaml" root/usr/libexec/rpcd/luci.oxidns call status |
	json_ok "v.ok === true && v.webui.listen === '192.168.1.5:9199' && v.webui.url === 'http://192.168.1.5:9199/' && v.webui.local_only === false && v.webui.wildcard === false"
printf 'api_listen=0.0.0.0:9199\nwebui_root=\n' > "$STATUS_META_DIR/runtime.yaml.meta"
OXIDNS_RUNTIME_CONFIG_PATH="$STATUS_META_DIR/runtime.yaml" root/usr/libexec/rpcd/luci.oxidns call status |
	json_ok "v.ok === true && v.webui.listen === '0.0.0.0:9199' && v.webui.url === 'http://127.0.0.1:9199/' && v.webui.wildcard === true"
rm -rf "$STATUS_META_DIR"
TARGET_FAKE_BIN="$(mktemp -d "${TMPDIR:-/tmp}/oxidns-target-fake-bin.XXXXXX")"
TARGET_CASES="$(mktemp "${TMPDIR:-/tmp}/oxidns-target-cases.XXXXXX")"
cat > "$TARGET_FAKE_BIN/uname" <<'EOF'
#!/bin/sh
if [ "${1:-}" = "-m" ]; then
	printf '%s\n' "${FAKE_UNAME_M:?}"
	exit 0
fi
exec /usr/bin/uname "$@"
EOF
chmod 755 "$TARGET_FAKE_BIN/uname"
node -e "const data=JSON.parse(require('fs').readFileSync('root/usr/share/oxidns/targets.json','utf8')); for (const target of data.targets) for (const arch of target.uname_arches) console.log(arch + ' ' + target.rust_target);" > "$TARGET_CASES"
while read -r TARGET_ARCH TARGET_RUST; do
	PATH="$TARGET_FAKE_BIN:$PATH" FAKE_UNAME_M="$TARGET_ARCH" OXIDNS_TARGETS_FILE="$PWD/root/usr/share/oxidns/targets.json" \
		root/usr/libexec/rpcd/luci.oxidns call status |
		json_ok "v.ok === true && v.core && v.core.target === '$TARGET_RUST'"
done < "$TARGET_CASES"
rm -f "$TARGET_CASES"
# Per-arch bundle options come from targets.json through settings_read.
PATH="$TARGET_FAKE_BIN:$PATH" FAKE_UNAME_M="i686" OXIDNS_TARGETS_FILE="$PWD/root/usr/share/oxidns/targets.json" root/usr/libexec/rpcd/luci.oxidns call settings_read |
	json_ok "v.ok === true && JSON.stringify(v.available_bundles) === '[\"full\"]' && !('config_path' in v) && v.webui_enabled === true && v.webui_source === 'official' && v.webui_url === '' && v.installed_bundle === '' && v.bundle_mismatch === false"
PATH="$TARGET_FAKE_BIN:$PATH" FAKE_UNAME_M="aarch64" OXIDNS_TARGETS_FILE="$PWD/root/usr/share/oxidns/targets.json" root/usr/libexec/rpcd/luci.oxidns call settings_read |
	json_ok "v.ok === true && JSON.stringify(v.available_bundles) === '[\"full\",\"standard\",\"minimal\"]'"
root/usr/libexec/rpcd/luci.oxidns call core_progress | json_ok "v.ok === true && typeof v.text === 'string'"
root/usr/libexec/rpcd/luci.oxidns call core_reinstall | json_ok "v.ok === false && v.code === 'core_not_installed'"
root/usr/libexec/rpcd/luci.oxidns call webui_install | json_ok "v.ok === false && v.code === 'webui_source_official'"
printf '%s' '{"path":"/etc/passwd"}' | root/usr/libexec/rpcd/luci.oxidns call core_upload_install | json_ok "v.ok === false && v.code === 'invalid_upload_path'"
LOCK_TEST_DIR="$(mktemp -d "${TMPDIR:-/tmp}/oxidns-lock-test.XXXXXX")"
mkdir -p "$LOCK_TEST_DIR/luci-oxidns/core-operation.lock"
printf '%s\n' "$$" > "$LOCK_TEST_DIR/luci-oxidns/core-operation.lock/pid"
TMPDIR="$LOCK_TEST_DIR" root/usr/libexec/rpcd/luci.oxidns call core_reinstall | json_ok "v.ok === false && v.code === 'core_operation_busy'"
TMPDIR="$LOCK_TEST_DIR" root/usr/libexec/rpcd/luci.oxidns call webui_install | json_ok "v.ok === false && v.code === 'core_operation_busy'"
rm -rf "$LOCK_TEST_DIR"
node -e "const acl=JSON.parse(require('fs').readFileSync('root/usr/share/rpcd/acl.d/luci-app-oxidns.json','utf8'))['luci-app-oxidns']; const read=acl.read.ubus['luci.oxidns']; const write=acl.write.ubus['luci.oxidns']; if (read.includes('config_validate') || !write.includes('config_validate') || !read.includes('config_override_read') || !write.includes('config_override_save') || !write.includes('config_override_validate') || read.includes('webui_install') || !write.includes('webui_install')) process.exit(1);"
# Every method the entry dispatches is covered by the ACL, and every declared
# rpc method in the frontend has a matching signature in `list`.
node <<'NODE'
const fs = require('fs');
const acl = JSON.parse(fs.readFileSync('root/usr/share/rpcd/acl.d/luci-app-oxidns.json', 'utf8'))['luci-app-oxidns'];
const granted = new Set([...acl.read.ubus['luci.oxidns'], ...acl.write.ubus['luci.oxidns']]);
const entry = fs.readFileSync('root/usr/libexec/rpcd/luci.oxidns', 'utf8');
const dispatch = entry.slice(entry.indexOf('case "${2:-}" in'));
const methods = [...dispatch.matchAll(/^\t{3}([a-z_]+)\)\n\t{4}(?:emit_|run_)/gm)].map((m) => m[1]);
if (methods.length !== 21 || methods.some((m) => !granted.has(m))) {
	console.error(methods.join(','));
	process.exit(1);
}
NODE
JSON_ESCAPED="$(printf '%s\n' 'listen: "127.0.0.1:9199"' | awk 'BEGIN { ORS = "" } { if (NR > 1) printf "\\n"; for (i = 1; i <= length($0); i++) { c = substr($0, i, 1); if (c == "\\") printf "\\\\"; else if (c == "\"") printf "\\\""; else if (c == "\t") printf "\\t"; else if (c == "\r") printf "\\r"; else printf "%s", c; } }')"
test "$JSON_ESCAPED" = 'listen: \"127.0.0.1:9199\"'
PROGRESS_TEST_DIR="$(mktemp -d "${TMPDIR:-/tmp}/oxidns-progress-test.XXXXXX")"
printf 'original' > "$PROGRESS_TEST_DIR/target"
mkdir "$PROGRESS_TEST_DIR/luci-oxidns"
ln -s "$PROGRESS_TEST_DIR/target" "$PROGRESS_TEST_DIR/luci-oxidns/core-progress.log"
TMPDIR="$PROGRESS_TEST_DIR" root/usr/libexec/rpcd/luci.oxidns call core_reinstall >/dev/null 2>&1 || true
test "$(cat "$PROGRESS_TEST_DIR/target")" = "original"
rm -rf "$PROGRESS_TEST_DIR"
UNSAFE_UPLOAD="$(mktemp "/tmp/oxidns-core-upload-unsafe.XXXXXX")"
UNSAFE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/oxidns-core-upload-unsafe-dir.XXXXXX")"
rm -f "$UNSAFE_UPLOAD"
if [ "$SYMLINKS_WORK" = 1 ]; then
	ln -s /etc/passwd "$UNSAFE_DIR/oxidns"
	tar -czf "$UNSAFE_UPLOAD" -C "$UNSAFE_DIR" oxidns 2>/dev/null
	assert_unsafe_upload_rejected "$UNSAFE_UPLOAD"
	rm -f "$UNSAFE_UPLOAD" "$UNSAFE_DIR/oxidns"
	mkfifo "$UNSAFE_DIR/oxidns"
	tar -czf "$UNSAFE_UPLOAD" -C "$UNSAFE_DIR" oxidns 2>/dev/null
	assert_unsafe_upload_rejected "$UNSAFE_UPLOAD"
else
	printf 'link/fifo upload archive checks skipped: this host cannot create symlinks\n'
fi
rm -f "$UNSAFE_UPLOAD"
rm -rf "$UNSAFE_DIR"
printf '%s' '{"content":""}' | root/usr/libexec/rpcd/luci.oxidns call config_validate | json_ok "v.ok === false && v.code === 'missing_content'"
root/usr/libexec/rpcd/luci.oxidns call config_read | json_ok "v.ok === false && v.code === 'config_not_found'"
# Without a config file the Override page still loads: the base values are empty.
root/usr/libexec/rpcd/luci.oxidns call config_override_read | json_ok "v.ok === true && JSON.stringify(v.base) === '{}' && v.api_password_set === false && v.override_password_set === false && v.override_count === '0'"
root/usr/libexec/rpcd/luci.oxidns call settings_read | json_ok "v.ok === true && v.log_syslog === true && v.core_repository === 'svenshi/oxidns' && v.core_bundle === 'full' && v.download_proxy === '' && v.github_token === '' && v.download_proxy_set === false && v.github_token_set === false && Array.isArray(v.available_bundles) && !('api_base_url' in v) && !('config_path' in v)"
printf '%s' '{"limit":"20"}' | root/usr/libexec/rpcd/luci.oxidns call logs_recent | json_ok "v.ok === true && v.source === 'logread' && Array.isArray(v.lines) && !('entries' in v)"

# Backend with a uci double that models libuci's staging area (set/delete are
# invisible to commit/revert until committed), a jsonfilter double, and the
# system paths redirected to a scratch directory.
BACKEND_DIR="$(mktemp -d "${TMPDIR:-/tmp}/oxidns-backend.XXXXXX")"
mkdir "$BACKEND_DIR/bin" "$BACKEND_DIR/work" "$BACKEND_DIR/tmp"
cat > "$BACKEND_DIR/bin/uci" <<'EOF'
#!/bin/sh
set -eu
[ "${1:-}" = "-q" ] && shift
CMD="${1:-}"
shift || true
STATE="${FAKE_UCI_STATE:?}"
STAGE="$STATE.stage"
[ -f "$STATE" ] || : > "$STATE"
[ -f "$STAGE" ] || : > "$STAGE"

# Staged lines are "key=value" for set and "-key" for delete; the last one wins.
# Deleting a section (pkg.sec) hides its options (pkg.sec.opt) as well.
lookup() {
	found=0
	result=""
	while IFS= read -r line; do
		case "$line" in
			-*)
				deleted="${line#-}"
				case "$1" in
					"$deleted"|"$deleted".*) found=0 ;;
				esac
				;;
			"$1="*) result="${line#*=}"; found=1 ;;
		esac
	done < "$STAGE"
	if [ "$found" = 1 ]; then
		printf '%s' "$result"
		return 0
	fi
	result="$(awk -v k="$1" 'index($0, k "=") == 1 { line = $0 } END { print line }' "$STATE")"
	[ -n "$result" ] || return 1
	printf '%s' "${result#*=}"
}

remove_key() {
	awk -v k="$2" 'index($0, k "=") != 1' "$1" > "$1.tmp"
	mv "$1.tmp" "$1"
}

# A deleted section takes its options with it.
remove_tree() {
	awk -v k="$2" 'index($0, k "=") != 1 && index($0, k ".") != 1' "$1" > "$1.tmp"
	mv "$1.tmp" "$1"
}

apply_stage() {
	while IFS= read -r line; do
		[ -n "$line" ] || continue
		case "$line" in
			-*) remove_tree "$1" "${line#-}" ;;
			*) remove_key "$1" "${line%%=*}"; printf '%s\n' "$line" >> "$1" ;;
		esac
	done < "$STAGE"
}

case "$CMD" in
	get) lookup "${1:?}" ;;
	set) printf '%s\n' "${1:?}" >> "$STAGE" ;;
	delete) printf -- '-%s\n' "${1:?}" >> "$STAGE" ;;
	revert)
		awk -v p="${1:?}" '
			{
				key = $0
				if (substr(key, 1, 1) == "-") key = substr(key, 2)
				pos = index(key, "=")
				if (pos > 0) key = substr(key, 1, pos - 1)
				if (key != p && index(key, p ".") != 1)
					print
			}
		' "$STAGE" > "$STAGE.tmp"
		mv "$STAGE.tmp" "$STAGE"
		;;
	commit)
		apply_stage "$STATE"
		: > "$STAGE"
		;;
	show)
		MERGED="$(mktemp)"
		cp "$STATE" "$MERGED"
		apply_stage "$MERGED"
		awk -v p="${1:?}" 'index($0, p "=") == 1 || index($0, p ".") == 1' "$MERGED"
		rm -f "$MERGED"
		;;
	*) exit 1 ;;
esac
EOF
write_jsonfilter_double "$BACKEND_DIR/bin/jsonfilter"
# Fake core: reports a build and fails `check` for the one value it knows is wrong.
cat > "$BACKEND_DIR/bin/oxidns" <<'EOF'
#!/bin/sh
case "${1:-}" in
	build-info)
		printf '{"version":"0.1.0","bundle":"full","target":"x86_64-unknown-linux-musl","enabled_features":["webui"]}\n'
		;;
	check)
		CONFIG=""
		while [ $# -gt 0 ]; do
			case "$1" in
				-c) CONFIG="$2"; shift ;;
			esac
			shift
		done
		if grep -q 'worker_threads: 0$' "$CONFIG"; then
			printf 'runtime.worker_threads must be greater than 0\n'
			exit 1
		fi
		printf 'configuration is valid\n'
		;;
	*) exit 1 ;;
esac
EOF
# Accepts any upload as an ELF binary and records what the backend passed to curl.
cat > "$BACKEND_DIR/bin/hexdump" <<'EOF'
#!/bin/sh
cat >/dev/null
printf '7f454c46'
EOF
cat > "$BACKEND_DIR/bin/curl" <<'EOF'
#!/bin/sh
printf '%s\n' "$@" > "${FAKE_CURL_ARGS:?}"
[ "${FAKE_CURL_FAIL:-0}" != "1" ] || exit 22
OUT=""
while [ $# -gt 0 ]; do
	if [ "$1" = "-o" ]; then
		OUT="$2"
		break
	fi
	shift
done
[ -n "$OUT" ] || exit 2
cp "${FAKE_CURL_SOURCE:?}" "$OUT"
EOF
chmod 755 "$BACKEND_DIR/bin/"*
cp "$BACKEND_DIR/bin/oxidns" "$BACKEND_DIR/oxidns.upload"
export FAKE_UCI_STATE="$BACKEND_DIR/uci-state"
export OXIDNS_BIN="$BACKEND_DIR/bin/oxidns"
export OXIDNS_CONFIG_PATH="$BACKEND_DIR/config.yaml"
export OXIDNS_DEFAULT_CONFIG_TEMPLATE="$PWD/root/usr/share/oxidns/config.default.yaml"
export OXIDNS_WEBUI_DIR="$BACKEND_DIR/webui"
export OXIDNS_UCI_CONFIG="$BACKEND_DIR/uci-state"
export OXIDNS_RENDER_CONFIG="$PWD/root/usr/share/oxidns/render-runtime-config.sh"
export OXIDNS_RUNTIME_CONFIG_PATH="$BACKEND_DIR/runtime.yaml"
export OXIDNS_TARGETS_FILE="$PWD/root/usr/share/oxidns/targets.json"
ORIG_TMPDIR="${TMPDIR:-}"
export TMPDIR="$BACKEND_DIR/tmp"
export FAKE_CURL_ARGS="$BACKEND_DIR/curl-args"
export FAKE_CURL_SOURCE="$BACKEND_DIR/webui.tar.gz"
backend() {
	PATH="$BACKEND_DIR/bin:$PATH" root/usr/libexec/rpcd/luci.oxidns "$@"
}
: > "$FAKE_UCI_STATE"
cat > "$FAKE_UCI_STATE" <<EOF
oxidns.main.core_repository=svenshi/oxidns
oxidns.main.core_bundle=full
oxidns.main.working_dir=$BACKEND_DIR/work
oxidns.main.download_proxy=
oxidns.main.github_token=
EOF
backend call settings_read | json_ok "v.ok === true && v.log_syslog === true"
for LOG_SYSLOG_TEST in 0 1 0; do
	printf '{"log_syslog":"%s"}' "$LOG_SYSLOG_TEST" | backend call settings_save |
		json_ok "v.ok === true && v.log_syslog === ($LOG_SYSLOG_TEST === 1) && v.restart === 'not_requested'"
	backend call settings_read |
		json_ok "v.ok === true && v.log_syslog === ($LOG_SYSLOG_TEST === 1)"
done
printf '%s' '{}' | backend call settings_save |
	json_ok "v.ok === true && v.log_syslog === false && v.webui_enabled === true"
# A partial save keeps the fields it did not send: an install that follows
# must not fall back to the default working directory.
printf '%s' '{"webui_source":"official"}' | backend call settings_save |
	json_ok "v.ok === true && v.working_dir.endsWith('/work') && v.core_bundle === 'full' && v.core_repository === 'svenshi/oxidns'"
grep -Fqx "oxidns.main.working_dir=$BACKEND_DIR/work" "$FAKE_UCI_STATE"
printf '%s' '{"log_syslog":"invalid"}' | backend call settings_save |
	json_ok "v.ok === false && v.code === 'invalid_log_syslog'"
backend call settings_read | json_ok "v.ok === true && v.log_syslog === false"
# config_path is no longer a setting: it is ignored and never stored.
printf '%s' '{"core_repository":"svenshi/oxidns","core_bundle":"full","config_path":"/opt/oxidns/config.yaml","working_dir":"/var","download_proxy":"","github_token":""}' |
	backend call settings_save | json_ok "v.ok === false && v.code === 'invalid_working_dir'"
printf '%s' '{"core_repository":"svenshi/oxidns","core_bundle":"full","config_path":"/opt/oxidns/config.yaml","working_dir":"/var/lib/oxidns","download_proxy":"","github_token":""}' |
	backend call settings_save |
	json_ok "v.ok === true && v.core_repository === 'svenshi/oxidns' && v.working_dir === '/var/lib/oxidns' && v.download_proxy === '' && v.download_proxy_set === false && !('config_path' in v)"
! grep -q '^oxidns.main.config_path=' "$FAKE_UCI_STATE"
# WebUI toggle and source.
printf '%s' '{"webui_enabled":true,"core_bundle":"minimal"}' | backend call settings_save |
	json_ok "v.ok === false && v.code === 'invalid_webui_bundle'"
printf '%s' '{"webui_enabled":false,"core_bundle":"minimal"}' | backend call settings_save |
	json_ok "v.ok === true && v.webui_enabled === false && v.core_bundle === 'minimal'"
grep -Fqx 'oxidns.main.webui_enabled=0' "$FAKE_UCI_STATE"
printf '%s' '{"webui_enabled":true,"core_bundle":"full","webui_source":"custom"}' | backend call settings_save |
	json_ok "v.ok === false && v.code === 'invalid_webui_url'"
printf '%s' '{"webui_enabled":true,"webui_source":"custom","core_bundle":"full","webui_url":"ftp://example.invalid/web.tar.gz"}' | backend call settings_save |
	json_ok "v.ok === false && v.code === 'invalid_webui_url'"
printf '%s' '{"webui_enabled":true,"webui_source":"custom","core_bundle":"full","webui_url":"https://example.invalid/web with space.tar.gz"}' | backend call settings_save |
	json_ok "v.ok === false && v.code === 'invalid_webui_url'"
printf '%s' '{"webui_enabled":true,"core_bundle":"full","webui_source":"builtin"}' | backend call settings_save |
	json_ok "v.ok === false && v.code === 'invalid_webui_source'"
! grep -q '^oxidns.main.webui_url=' "$FAKE_UCI_STATE"
printf '%s' '{"webui_enabled":true,"webui_source":"custom","core_bundle":"full","webui_url":"https://example.invalid/web.tar.gz"}' | backend call settings_save |
	json_ok "v.ok === true && v.webui_enabled === true && v.webui_source === 'custom' && v.webui_url === 'https://example.invalid/web.tar.gz'"
grep -Fqx 'oxidns.main.webui_source=custom' "$FAKE_UCI_STATE"
grep -Fqx 'oxidns.main.webui_url=https://example.invalid/web.tar.gz' "$FAKE_UCI_STATE"
# Switching back to the official source keeps the stored address for later.
printf '%s' '{"webui_source":"official","webui_url":""}' | backend call settings_save |
	json_ok "v.ok === true && v.webui_source === 'official' && v.webui_url === 'https://example.invalid/web.tar.gz'"
# The bundle must exist for the device architecture (i686 publishes only full).
# The fake core reports bundle "full", so another bundle is a mismatch.
printf '%s' '{"core_bundle":"standard"}' | backend call settings_save |
	json_ok "v.ok === true && v.core_bundle === 'standard' && v.installed_bundle === 'full' && v.bundle_mismatch === true"
printf '%s' '{"core_bundle":"standard"}' |
	PATH="$BACKEND_DIR/bin:$TARGET_FAKE_BIN:$PATH" FAKE_UNAME_M="i686" root/usr/libexec/rpcd/luci.oxidns call settings_save |
	json_ok "v.ok === false && v.code === 'bundle_unavailable_for_target'"
printf '%s' '{"core_bundle":"minimal","webui_enabled":false}' |
	PATH="$BACKEND_DIR/bin:$TARGET_FAKE_BIN:$PATH" FAKE_UNAME_M="i686" root/usr/libexec/rpcd/luci.oxidns call settings_save |
	json_ok "v.ok === false && v.code === 'bundle_unavailable_for_target'"
PATH="$BACKEND_DIR/bin:$TARGET_FAKE_BIN:$PATH" FAKE_UNAME_M="i686" sh -c 'printf "%s" "{\"core_bundle\":\"full\"}" | "$1" call settings_save' sh "$PWD/root/usr/libexec/rpcd/luci.oxidns" |
	json_ok "v.ok === true && v.core_bundle === 'full' && v.installed_bundle === 'full' && v.bundle_mismatch === false && JSON.stringify(v.available_bundles) === '[\"full\"]'"
backend call status </dev/null | json_ok "v.ok === true && v.core.bundle_mismatch === false && v.core.bundle === 'full'"
rm -rf "$TARGET_FAKE_BIN"
# Save & Restart: settings are committed first; a restart that cannot run is
# reported without undoing them (the test host has no init script).
printf '%s' '{"restart":true,"working_dir":"/var/lib/oxidns"}' | backend call settings_save |
	json_ok "v.ok === false && v.code === 'service_unavailable'"
grep -Fqx 'oxidns.main.working_dir=/var/lib/oxidns' "$FAKE_UCI_STATE"
printf '%s' '{"core_repository":"svenshi/oxidns","core_bundle":"full","working_dir":"/var/lib/oxidns","download_proxy":"http://user:pass@example.invalid:8080","github_token":"github-secret-token"}' |
	backend call settings_save |
	json_ok "v.ok === true && v.download_proxy === 'http://user:pass@example.invalid:8080' && v.github_token === '' && v.download_proxy_set === true && v.github_token_set === true && JSON.stringify(v).indexOf('github-secret-token') === -1"
printf '%s' '{"core_repository":"svenshi/oxidns","core_bundle":"full","working_dir":"/var/lib/oxidns","download_proxy":"","github_token":""}' |
	backend call settings_save |
	json_ok "v.ok === true && v.download_proxy_set === true && v.github_token === '' && v.github_token_set === true"
printf '%s' '{"core_repository":"svenshi/oxidns","core_bundle":"full","working_dir":"/var/lib/oxidns","download_proxy":"","github_token":"","clear_download_proxy":"true","clear_github_token":"true"}' |
	backend call settings_save |
	json_ok "v.ok === true && v.download_proxy === '' && v.download_proxy_set === false && v.github_token_set === false"
cat > "$FAKE_UCI_STATE" <<EOF
oxidns.main.core_repository=svenshi/oxidns
oxidns.main.core_bundle=full
oxidns.main.working_dir=/var
oxidns.main.download_proxy=
oxidns.main.github_token=
EOF
REMOVE_PREFLIGHT_DIR="$BACKEND_DIR/remove"
mkdir -p "$REMOVE_PREFLIGHT_DIR"
printf '%s' '{"remove_workdir":"true"}' |
	TMPDIR="$REMOVE_PREFLIGHT_DIR" backend call core_remove |
	json_ok "v.ok === false && v.code === 'unsafe_working_dir'"
test -f "$REMOVE_PREFLIGHT_DIR/luci-oxidns/core-progress.log"
! grep -q 'rm -f /usr/bin/oxidns' "$REMOVE_PREFLIGHT_DIR/luci-oxidns/core-progress.log"
! grep -q 'rm -rf /usr/share/oxidns/webui' "$REMOVE_PREFLIGHT_DIR/luci-oxidns/core-progress.log"
rm -rf "$REMOVE_PREFLIGHT_DIR"

# Overrides: per-key UCI options, empty means inherit the base config, and
# the result is proven with `oxidns check` on a preview rendered by the same
# script the init script uses before anything is committed.
cat > "$FAKE_UCI_STATE" <<EOF
oxidns.main.core_repository=svenshi/oxidns
oxidns.main.core_bundle=full
oxidns.main.working_dir=$BACKEND_DIR/work
oxidns.main.webui_enabled=1
oxidns.main.webui_source=official
oxidns.override=override
oxidns.override.runtime_worker_threads=2
oxidns.override.api_http_auth_username=admin
oxidns.override.api_http_auth_password=secret-password
EOF
cat > "$BACKEND_DIR/config.yaml" <<'EOF'
runtime:
  worker_threads: 4
# base api comment
api:
  http: "127.0.0.1:9088"
log:
  level: info
  rotation:
    type: daily
    max_files: 3
# plugins comment
plugins:
  - tag: main
EOF
backend call config_override_read > "$BACKEND_DIR/override-read.json" </dev/null
node -e "const v=JSON.parse(require('fs').readFileSync(process.argv[1],'utf8')); if (!(v.ok && v.override.runtime.worker_threads === '2' && v.override.api.http.auth.username === 'admin' && v.override.api.http.auth.password === '' && v.override_password_set === true && v.override_count === '3' && v.base.runtime.worker_threads === 4 && v.base.api.http.listen === '127.0.0.1:9088' && v.base.log.rotation.max_files === 3 && v.api_password_set === false && v.webui_enabled === true && v.mtime.length > 0 && JSON.stringify(v).indexOf('secret-password') === -1)) { console.error(JSON.stringify(v)); process.exit(1); }" "$BACKEND_DIR/override-read.json"
OVERRIDE_MTIME="$(node -e "console.log(JSON.parse(require('fs').readFileSync(process.argv[1],'utf8')).mtime)" "$BACKEND_DIR/override-read.json")"
override_save() {
	# override_save RUNTIME_JSON LOG_JSON API_JSON [extra json fields]
	printf '{"runtime":"%s","log":"%s","api":"%s","base_mtime":"%s"%s}' "$1" "$2" "$3" "${OVERRIDE_MTIME}" "${4:-}" | backend call config_override_save
}
# Only runtime is overridden: log/api come from the base untouched and the
# string shorthand for api.http survives.
override_save '{\"worker_threads\":8}' '{}' '{}' |
	json_ok "v.ok === true && v.restart === 'not_requested' && v.override_count === '1' && v.path.endsWith('uci-state')"
grep -Fqx 'oxidns.override.runtime_worker_threads=8' "$FAKE_UCI_STATE"
! grep -q '^oxidns.override.api_http_auth' "$FAKE_UCI_STATE"
yq -e '.runtime.worker_threads == 8 and .plugins[0].tag == "main" and .log.level == "info" and .log.rotation.type == "daily" and .log.rotation.max_files == 3 and .api.http == "127.0.0.1:9088"' "$BACKEND_DIR/runtime.yaml" >/dev/null
grep -q '# plugins comment' "$BACKEND_DIR/runtime.yaml"
yq -e '.runtime.worker_threads == 4 and .log.level == "info" and .api.http == "127.0.0.1:9088"' "$BACKEND_DIR/config.yaml" >/dev/null
test "$(sed -n 's/^api_listen=//p' "$BACKEND_DIR/runtime.yaml.meta")" = '127.0.0.1:9088'
OVERRIDE_MTIME="$(backend call config_override_read </dev/null | node -e "console.log(JSON.parse(require('fs').readFileSync(0,'utf8')).mtime)")"
# Every key kind at once, including a false boolean and a CORS list.
override_save '{\"worker_threads\":\"3\"}' '{\"level\":\"debug\",\"rotation\":{\"type\":\"weekly\",\"max_files\":7}}' '{\"http\":{\"listen\":\"0.0.0.0:9199\",\"ssl\":{\"client_ca\":\"/etc/oxidns/ca.pem\",\"require_client_cert\":false},\"auth\":{\"type\":\"basic\",\"username\":\"admin\",\"password\":\"s3cret\"},\"cors\":{\"allowed_origins\":[\"http://a.example\",\"http://b.example\"]},\"webui\":{\"index\":\"home.html\"}}}' |
	json_ok "v.ok === true && v.override_count === '11'"
grep -Fqx 'oxidns.override.runtime_worker_threads=3' "$FAKE_UCI_STATE"
grep -Fqx 'oxidns.override.log_level=debug' "$FAKE_UCI_STATE"
grep -Fqx 'oxidns.override.log_rotation_type=weekly' "$FAKE_UCI_STATE"
grep -Fqx 'oxidns.override.log_rotation_max_files=7' "$FAKE_UCI_STATE"
grep -Fqx 'oxidns.override.api_http_listen=0.0.0.0:9199' "$FAKE_UCI_STATE"
grep -Fqx 'oxidns.override.api_http_ssl_client_ca=/etc/oxidns/ca.pem' "$FAKE_UCI_STATE"
grep -Fqx 'oxidns.override.api_http_ssl_require_client_cert=false' "$FAKE_UCI_STATE"
grep -Fqx 'oxidns.override.api_http_auth_password=s3cret' "$FAKE_UCI_STATE"
grep -Fqx 'oxidns.override.api_http_cors_allowed_origins=http://a.example,http://b.example' "$FAKE_UCI_STATE"
grep -Fqx 'oxidns.override.api_http_webui_index=home.html' "$FAKE_UCI_STATE"
yq -e '.runtime.worker_threads == 3 and .log.level == "debug" and .log.rotation.type == "weekly" and .log.rotation.max_files == 7 and .api.http.listen == "0.0.0.0:9199" and .api.http.ssl.client_ca == "/etc/oxidns/ca.pem" and .api.http.ssl.require_client_cert == false and .api.http.auth.type == "basic" and .api.http.auth.username == "admin" and .api.http.auth.password == "s3cret" and (.api.http.cors.allowed_origins | length) == 2 and .api.http.webui.index == "home.html"' "$BACKEND_DIR/runtime.yaml" >/dev/null
test "$(sed -n 's/^api_listen=//p' "$BACKEND_DIR/runtime.yaml.meta")" = '0.0.0.0:9199'
OVERRIDE_MTIME="$(backend call config_override_read </dev/null | node -e "console.log(JSON.parse(require('fs').readFileSync(0,'utf8')).mtime)")"
# A blank password keeps the stored one while the username is unchanged.
override_save '{}' '{}' '{\"http\":{\"auth\":{\"username\":\"admin\",\"password\":\"\"}}}' | json_ok "v.ok === true && v.override_count === '2'"
grep -Fqx 'oxidns.override.api_http_auth_password=s3cret' "$FAKE_UCI_STATE"
yq -e '.api.http.auth.password == "s3cret"' "$BACKEND_DIR/runtime.yaml" >/dev/null
OVERRIDE_MTIME="$(backend call config_override_read </dev/null | node -e "console.log(JSON.parse(require('fs').readFileSync(0,'utf8')).mtime)")"
# "never" drops max_files instead of inheriting one.
override_save '{}' '{\"rotation\":{\"type\":\"never\",\"max_files\":5}}' '{}' | json_ok "v.ok === true"
grep -Fqx 'oxidns.override.log_rotation_type=never' "$FAKE_UCI_STATE"
! grep -q '^oxidns.override.log_rotation_max_files=' "$FAKE_UCI_STATE"
yq -e '.log.rotation.type == "never" and .log.rotation.max_files == null' "$BACKEND_DIR/runtime.yaml" >/dev/null
OVERRIDE_MTIME="$(backend call config_override_read </dev/null | node -e "console.log(JSON.parse(require('fs').readFileSync(0,'utf8')).mtime)")"
# A rejected override leaves UCI and the rendered runtime exactly as they were.
cp "$FAKE_UCI_STATE" "$BACKEND_DIR/uci-state.before"
cp "$BACKEND_DIR/runtime.yaml" "$BACKEND_DIR/runtime.before"
override_save '{\"worker_threads\":0}' '{}' '{}' | json_ok "v.ok === false && v.code === 'config_invalid' && v.message.indexOf('greater than 0') !== -1"
override_save '[1]' '{}' '{}' | json_ok "v.ok === false && v.code === 'invalid_override'"
override_save '{}' '{}' '{\"http\":{\"auth\":{\"password\":\"x\"}}}' | json_ok "v.ok === false && v.code === 'invalid_override'"
override_save '{}' '{}' '{\"http\":{\"cors\":{\"allowed_origins\":\"http://a.example\"}}}' | json_ok "v.ok === false && v.code === 'invalid_override'"
printf '{"runtime":"{}","log":"{}","api":"{}","base_mtime":"2000-01-01T00:00:00Z"}' | backend call config_override_save |
	json_ok "v.ok === false && v.code === 'config_conflict'"
cmp "$FAKE_UCI_STATE" "$BACKEND_DIR/uci-state.before"
test ! -s "$FAKE_UCI_STATE.stage"
cmp "$BACKEND_DIR/runtime.yaml" "$BACKEND_DIR/runtime.before"
# Validate is a dry run of the same path.
printf '{"runtime":"{\\"worker_threads\\":5}","log":"{}","api":"{}"}' | backend call config_override_validate |
	json_ok "v.ok === true && v.message === 'configuration is valid'"
cmp "$FAKE_UCI_STATE" "$BACKEND_DIR/uci-state.before"
test ! -s "$FAKE_UCI_STATE.stage"
printf '{"runtime":"{\\"worker_threads\\":0}","log":"{}","api":"{}"}' | backend call config_override_validate |
	json_ok "v.ok === false && v.code === 'config_invalid'"
cmp "$FAKE_UCI_STATE" "$BACKEND_DIR/uci-state.before"
# With the WebUI disabled, WebUI path overrides are dropped and the webui block removed.
sed -i 's/^oxidns.main.webui_enabled=1$/oxidns.main.webui_enabled=0/' "$FAKE_UCI_STATE"
OVERRIDE_MTIME="$(backend call config_override_read </dev/null | node -e "console.log(JSON.parse(require('fs').readFileSync(0,'utf8')).mtime)")"
override_save '{}' '{}' '{\"http\":{\"listen\":\"127.0.0.1:9199\",\"webui\":{\"root\":\"/opt/web\"}}}' | json_ok "v.ok === true"
grep -Fqx 'oxidns.override.api_http_listen=127.0.0.1:9199' "$FAKE_UCI_STATE"
! grep -q '^oxidns.override.api_http_webui_' "$FAKE_UCI_STATE"
yq -e '.api.http.listen == "127.0.0.1:9199" and .api.http.webui == null' "$BACKEND_DIR/runtime.yaml" >/dev/null
test "$(sed -n 's/^webui_root=//p' "$BACKEND_DIR/runtime.yaml.meta")" = ''
backend call status </dev/null | json_ok "v.ok === true && v.webui.enabled === false && v.override_count === 1 && v.core.bundle_mismatch === false"
sed -i 's/^oxidns.main.webui_enabled=0$/oxidns.main.webui_enabled=1/' "$FAKE_UCI_STATE"
OVERRIDE_MTIME="$(backend call config_override_read </dev/null | node -e "console.log(JSON.parse(require('fs').readFileSync(0,'utf8')).mtime)")"
override_save '{}' '{}' '{}' | json_ok "v.ok === true && v.override_count === '0'"
! grep -q '^oxidns.override' "$FAKE_UCI_STATE"
yq -e '.api.http == "127.0.0.1:9088" and .runtime.worker_threads == 4' "$BACKEND_DIR/runtime.yaml" >/dev/null

# The Override page does not depend on the config file: while it is missing
# the page still loads, Validate checks against the package default without
# writing it, and Save installs that default first.
rm -f "$BACKEND_DIR/config.yaml"
backend call config_override_read </dev/null |
	json_ok "v.ok === true && JSON.stringify(v.base) === '{}' && v.api_password_set === false && v.override_count === '0'"
printf '{"runtime":"{\\"worker_threads\\":2}","log":"{}","api":"{}"}' | backend call config_override_validate |
	json_ok "v.ok === true && v.message === 'configuration is valid'"
test ! -e "$BACKEND_DIR/config.yaml"
! grep -q '^oxidns.override' "$FAKE_UCI_STATE"
OVERRIDE_MTIME="$(backend call config_override_read </dev/null | node -e "console.log(JSON.parse(require('fs').readFileSync(0,'utf8')).mtime)")"
override_save '{\"worker_threads\":2}' '{}' '{}' |
	json_ok "v.ok === true && v.override_count === '1' && v.message.indexOf('restored from the package default') !== -1"
cmp "$BACKEND_DIR/config.yaml" "$PWD/root/usr/share/oxidns/config.default.yaml"
grep -Fqx 'oxidns.override.runtime_worker_threads=2' "$FAKE_UCI_STATE"
yq -e '.runtime.worker_threads == 2' "$BACKEND_DIR/runtime.yaml" >/dev/null
# Without the package default either there is nothing to check against, and
# nothing is written or committed.
rm -f "$BACKEND_DIR/config.yaml"
OVERRIDE_MTIME="$(backend call config_override_read </dev/null | node -e "console.log(JSON.parse(require('fs').readFileSync(0,'utf8')).mtime)")"
( export OXIDNS_DEFAULT_CONFIG_TEMPLATE="$BACKEND_DIR/missing.yaml"; printf '%s' '{"runtime":"{}","log":"{}","api":"{}"}' | backend call config_override_validate ) |
	json_ok "v.ok === false && v.code === 'config_not_found'"
( export OXIDNS_DEFAULT_CONFIG_TEMPLATE="$BACKEND_DIR/missing.yaml"; override_save '{}' '{}' '{}' ) |
	json_ok "v.ok === false && v.code === 'default_config_missing'"
test ! -e "$BACKEND_DIR/config.yaml"
grep -Fqx 'oxidns.override.runtime_worker_threads=2' "$FAKE_UCI_STATE"
OVERRIDE_MTIME="$(backend call config_override_read </dev/null | node -e "console.log(JSON.parse(require('fs').readFileSync(0,'utf8')).mtime)")"
override_save '{}' '{}' '{}' | json_ok "v.ok === true && v.override_count === '0'"

# Default config and WebUI files through the upload install path.
printf '# user config\nlog:\n  level: warn\n' > "$BACKEND_DIR/config.yaml"
mkdir -p "$BACKEND_DIR/release/oxidns/webui" "$BACKEND_DIR/release/oxidns/docs"
printf 'official-ui\n' > "$BACKEND_DIR/release/oxidns/webui/index.html"
printf 'docs\n' > "$BACKEND_DIR/release/oxidns/docs/readme.txt"
printf '# upstream example\n' > "$BACKEND_DIR/release/oxidns/config.yaml"
cp "$BACKEND_DIR/oxidns.upload" "$BACKEND_DIR/release/oxidns/oxidns"
tar -czf "$BACKEND_DIR/release.tar.gz" -C "$BACKEND_DIR/release/oxidns" oxidns webui docs config.yaml
new_upload() {
	UPLOAD_PATH="$(mktemp "/tmp/oxidns-core-upload-integration.XXXXXX")"
	rm -f "$UPLOAD_PATH"
}
upload_count() {
	find /tmp -maxdepth 1 -name 'oxidns-core-upload-integration.*' 2>/dev/null | wc -l | tr -d ' '
}
# Uploads left by an aborted earlier run must not count.
find /tmp -maxdepth 1 -name 'oxidns-core-upload-integration.*' -exec rm -rf {} +
test "$(upload_count)" = 0
upload_archive() {
	# upload_archive ARCHIVE → installs ARCHIVE through core_upload_install
	new_upload
	cp "$1" "$UPLOAD_PATH"
	chmod 600 "$UPLOAD_PATH"
	printf '{"path":"%s"}' "$UPLOAD_PATH" | backend call core_upload_install
}
upload_archive "$BACKEND_DIR/release.tar.gz" |
	json_ok "v.ok === true && v.kind === 'archive' && v.webui_installed === true && v.bundle === 'full' && v.config_check.ok === true && v.service_restart === 'not_requested'"
test "$(cat "$BACKEND_DIR/config.yaml")" = '# user config
log:
  level: warn'
test "$(cat "$BACKEND_DIR/webui/index.html")" = 'official-ui'
test "$(cat "$BACKEND_DIR/work/config.yaml.example")" = '# upstream example'
# Successful installs consume the upload.
test "$(upload_count)" = 0
# Missing base config: the package template is installed, not the archive's example.
rm -f "$BACKEND_DIR/config.yaml"
upload_archive "$BACKEND_DIR/release.tar.gz" | json_ok "v.ok === true"
cmp "$BACKEND_DIR/config.yaml" "$PWD/root/usr/share/oxidns/config.default.yaml"
# A raw binary has no WebUI: the installed one is left alone.
new_upload
cp "$BACKEND_DIR/oxidns.upload" "$UPLOAD_PATH"
printf '{"path":"%s"}' "$UPLOAD_PATH" | backend call core_upload_install |
	json_ok "v.ok === true && v.kind === 'binary' && v.webui_installed === false && v.config_check.ok === true"
test "$(cat "$BACKEND_DIR/webui/index.html")" = 'official-ui'
# WebUI disabled: nothing is installed into the WebUI directory.
printf '%s' '{"webui_enabled":false}' | backend call settings_save | json_ok "v.ok === true"
rm -rf "$BACKEND_DIR/webui"
upload_archive "$BACKEND_DIR/release.tar.gz" | json_ok "v.ok === true && v.webui_installed === false"
test ! -e "$BACKEND_DIR/webui"
# Custom WebUI source: the archive's webui/ is ignored and the configured
# address is downloaded without the GitHub token, even when one is set.
mkdir -p "$BACKEND_DIR/custom/dist/assets"
printf 'custom-ui\n' > "$BACKEND_DIR/custom/dist/index.html"
printf 'app.js\n' > "$BACKEND_DIR/custom/dist/assets/app.js"
tar -czf "$FAKE_CURL_SOURCE" -C "$BACKEND_DIR/custom" dist
printf '%s' '{"webui_enabled":true,"webui_source":"custom","webui_url":"https://user:pass@example.invalid/web.tar.gz","github_token":"github-secret-token"}' |
	backend call settings_save | json_ok "v.ok === true && v.webui_source === 'custom'"
upload_archive "$BACKEND_DIR/release.tar.gz" |
	json_ok "v.ok === true && v.webui_installed === true"
test "$(cat "$BACKEND_DIR/webui/index.html")" = 'custom-ui'
test "$(cat "$BACKEND_DIR/webui/assets/app.js")" = 'app.js'
test ! -e "$BACKEND_DIR/webui/dist"
! grep -q 'Authorization' "$FAKE_CURL_ARGS"
grep -q 'github-secret-token' "$FAKE_UCI_STATE"
! grep -rq 'github-secret-token' "$BACKEND_DIR/tmp/luci-oxidns/core-progress.log"
! grep -rq 'user:pass' "$BACKEND_DIR/tmp/luci-oxidns/core-progress.log"
grep -q 'https://\[redacted\]@example.invalid/web.tar.gz' "$BACKEND_DIR/tmp/luci-oxidns/core-progress.log"
# A failed custom download aborts the whole install before anything changes.
cp "$BACKEND_DIR/bin/oxidns" "$BACKEND_DIR/oxidns.before"
rm -rf "$BACKEND_DIR/webui"
new_upload
cp "$BACKEND_DIR/release.tar.gz" "$UPLOAD_PATH"
printf '{"path":"%s"}' "$UPLOAD_PATH" | FAKE_CURL_FAIL=1 PATH="$BACKEND_DIR/bin:$PATH" root/usr/libexec/rpcd/luci.oxidns call core_upload_install |
	json_ok "v.ok === false && v.code === 'webui_download_failed'"
test ! -e "$UPLOAD_PATH"
cmp "$BACKEND_DIR/bin/oxidns" "$BACKEND_DIR/oxidns.before"
test ! -e "$BACKEND_DIR/webui"
# webui_install replaces the files on its own; no service restart involved.
webui_install_archive() {
	# webui_install_archive ARCHIVE [curl env]
	cp "$1" "$FAKE_CURL_SOURCE"
	printf '{}' | FAKE_CURL_FAIL="${2:-0}" PATH="$BACKEND_DIR/bin:$PATH" root/usr/libexec/rpcd/luci.oxidns call webui_install
}
printf 'custom-ui-2\n' > "$BACKEND_DIR/custom/dist/index.html"
tar -czf "$BACKEND_DIR/custom.tar.gz" -C "$BACKEND_DIR/custom" dist
webui_install_archive "$BACKEND_DIR/custom.tar.gz" | json_ok "v.ok === true && v.webui_path.endsWith('/webui')"
test "$(cat "$BACKEND_DIR/webui/index.html")" = 'custom-ui-2'
webui_install_archive "$BACKEND_DIR/custom.tar.gz" 1 | json_ok "v.ok === false && v.code === 'webui_download_failed'"
test "$(cat "$BACKEND_DIR/webui/index.html")" = 'custom-ui-2'
mkdir -p "$BACKEND_DIR/flat"
printf 'flat-ui\n' > "$BACKEND_DIR/flat/index.html"
tar -czf "$BACKEND_DIR/flat.tar.gz" -C "$BACKEND_DIR/flat" index.html
webui_install_archive "$BACKEND_DIR/flat.tar.gz" | json_ok "v.ok === true"
test "$(cat "$BACKEND_DIR/webui/index.html")" = 'flat-ui'
# Invalid archives: parent references, links, no index.html, not an archive.
tar_has_parent_member() {
	tar -tzf "$1" 2>/dev/null | grep -q '\.\.'
}
mkdir -p "$BACKEND_DIR/escape/dist"
printf 'x\n' > "$BACKEND_DIR/escape/dist/index.html"
printf 'x\n' > "$BACKEND_DIR/escape/secret.txt"
if tar -czf "$BACKEND_DIR/escape.tar.gz" -C "$BACKEND_DIR/escape" --transform 's|^|../|' secret.txt dist 2>/dev/null &&
	tar_has_parent_member "$BACKEND_DIR/escape.tar.gz"; then
	webui_install_archive "$BACKEND_DIR/escape.tar.gz" | json_ok "v.ok === false && v.code === 'webui_archive_invalid'"
else
	printf 'parent-reference archive check skipped: tar cannot build one on this host\n'
fi
mkdir -p "$BACKEND_DIR/link"
if [ "$SYMLINKS_WORK" = 1 ]; then
	ln -s /etc/passwd "$BACKEND_DIR/link/index.html"
	tar -czf "$BACKEND_DIR/link.tar.gz" -C "$BACKEND_DIR/link" index.html
	webui_install_archive "$BACKEND_DIR/link.tar.gz" | json_ok "v.ok === false && v.code === 'webui_archive_invalid'"
fi
mkdir -p "$BACKEND_DIR/noindex/nested"
printf 'x\n' > "$BACKEND_DIR/noindex/nested/page.html"
tar -czf "$BACKEND_DIR/noindex.tar.gz" -C "$BACKEND_DIR/noindex" nested
webui_install_archive "$BACKEND_DIR/noindex.tar.gz" | json_ok "v.ok === false && v.code === 'webui_archive_invalid'"
webui_install_archive "$BACKEND_DIR/release/oxidns/config.yaml" | json_ok "v.ok === false && v.code === 'webui_archive_invalid'"
test "$(cat "$BACKEND_DIR/webui/index.html")" = 'flat-ui'
# zip archives go through unzip (a package dependency, not a busybox applet).
write_mkzip_helper "$BACKEND_DIR/mkzip.js"
if command -v unzip >/dev/null 2>&1; then
	mkdir -p "$BACKEND_DIR/zipdir/dist/assets"
	printf 'zip-ui\n' > "$BACKEND_DIR/zipdir/dist/index.html"
	printf 'app.js\n' > "$BACKEND_DIR/zipdir/dist/assets/app.js"
	(cd "$BACKEND_DIR" && node mkzip.js webui.zip "dist/index.html=zipdir/dist/index.html" "dist/assets/app.js=zipdir/dist/assets/app.js" && node mkzip.js bad.zip "../escape=escape/secret.txt" "index.html=flat/index.html")
	webui_install_archive "$BACKEND_DIR/webui.zip" | json_ok "v.ok === true"
	test "$(cat "$BACKEND_DIR/webui/index.html")" = 'zip-ui'
	test "$(cat "$BACKEND_DIR/webui/assets/app.js")" = 'app.js'
	webui_install_archive "$BACKEND_DIR/bad.zip" | json_ok "v.ok === false && v.code === 'webui_archive_invalid'"
	test "$(cat "$BACKEND_DIR/webui/index.html")" = 'zip-ui'
else
	printf 'zip WebUI archive check skipped: unzip is not installed\n'
fi
# The official source has nothing to download on its own.
printf '%s' '{"webui_source":"official"}' | backend call settings_save | json_ok "v.ok === true"
printf '{}' | backend call webui_install | json_ok "v.ok === false && v.code === 'webui_source_official'"
printf '%s' '{"webui_enabled":false}' | backend call settings_save | json_ok "v.ok === true"
printf '{}' | backend call webui_install | json_ok "v.ok === false && v.code === 'webui_disabled'"
rm -rf "$BACKEND_DIR"
if [ -n "$ORIG_TMPDIR" ]; then
	export TMPDIR="$ORIG_TMPDIR"
else
	unset TMPDIR
fi

# Drive start_service from the real init script and record the procd params it sets.
INIT_STUB_DIR="$(mktemp -d "${TMPDIR:-/tmp}/oxidns-init-stub.XXXXXX")"
printf '#!/bin/sh\nsleep 30\n' > "$INIT_STUB_DIR/oxidns"
: > "$INIT_STUB_DIR/config.yaml"
chmod 755 "$INIT_STUB_DIR/oxidns"
printf '%s\n' \
	'set -eu' \
	'PROCD_ARGS="'"$INIT_STUB_DIR"'/procd-args"' \
	'config_load() { :; }' \
	'config_get() { case "$1" in WORKING_DIR) WORKING_DIR="'"$INIT_STUB_DIR"'" ;; esac; }' \
	'config_get_bool() { eval "$1=\$FAKE_UCI_VALUE"; }' \
	'procd_open_instance() { :; }' \
	'procd_close_instance() { :; }' \
	'procd_set_param() { printf "%s\n" "$*" >> "$PROCD_ARGS"; }' \
	'. "'"$PWD"'/root/etc/init.d/oxidns"' \
	'PROG="'"$INIT_STUB_DIR"'/oxidns"' \
	'WEBUI_DIR="'"$INIT_STUB_DIR"'/share/webui"' \
	'CONFIG_PATH="'"$INIT_STUB_DIR"'/config.yaml"' \
	'start_service' > "$INIT_STUB_DIR/drive.sh"
INIT_STUB_ARGS="$INIT_STUB_DIR/procd-args"
# Stand-in for render-runtime-config.sh: copies the base and writes the
# metadata the way the real script does.
cat > "$INIT_STUB_DIR/render-config" <<EOF
#!/bin/sh
set -eu
cp "$INIT_STUB_DIR/config.yaml" "\$RUNTIME_CONFIG_PATH"
yq -r '"api_listen=" + ((.api.http | select(tag == "!!str")) // .api.http.listen // ""), "webui_root=" + (.api.http.webui.root // "")' "$INIT_STUB_DIR/config.yaml" > "\$RUNTIME_META_PATH"
EOF
chmod 755 "$INIT_STUB_DIR/render-config"
export OXIDNS_RENDER_CONFIG="$INIT_STUB_DIR/render-config"
export OXIDNS_RUNTIME_CONFIG_PATH="$INIT_STUB_DIR/runtime.yaml"
init_log_destination_args() {
	: > "$INIT_STUB_ARGS"
	FAKE_UCI_VALUE="$1" /bin/sh "$INIT_STUB_DIR/drive.sh"
}
init_log_destination_args 1
grep -qx 'stdout 1' "$INIT_STUB_ARGS"
grep -qx 'stderr 1' "$INIT_STUB_ARGS"
init_log_destination_args 0
grep -qx 'stdout 0' "$INIT_STUB_ARGS"
grep -qx 'stderr 0' "$INIT_STUB_ARGS"

INIT_WEBUI_PATH="$INIT_STUB_DIR/webui"
INIT_WEBUI_ROOT="$INIT_STUB_DIR/share/webui"
if [ "$SYMLINKS_WORK" = 1 ]; then
mkdir -p "$INIT_WEBUI_ROOT"
printf 'old-served-ui\n' > "$INIT_WEBUI_ROOT/index.html"
printf 'api:\n  http:\n    listen: ":9199"\n    webui:\n      root: "%s"\n' "$INIT_WEBUI_ROOT" > "$INIT_STUB_DIR/config.yaml"
init_log_destination_args 1
test "$(readlink "$INIT_WEBUI_PATH")" = "$INIT_WEBUI_ROOT"
test "$(cat "$INIT_WEBUI_PATH/index.html")" = old-served-ui

# Replacing the symlink target, as the core updater does, keeps both paths in sync.
mv "$INIT_WEBUI_ROOT" "$INIT_STUB_DIR/share/previous-webui"
mkdir "$INIT_WEBUI_ROOT"
printf 'new-served-ui\n' > "$INIT_WEBUI_ROOT/index.html"
init_log_destination_args 1
test "$(readlink "$INIT_WEBUI_PATH")" = "$INIT_WEBUI_ROOT"
test "$(cat "$INIT_WEBUI_PATH/index.html")" = new-served-ui

# An affected device can already have a separate WebUI tree in its working directory.
rm "$INIT_WEBUI_PATH"
mkdir "$INIT_WEBUI_PATH"
printf 'previously-misplaced-ui\n' > "$INIT_WEBUI_PATH/index.html"
init_log_destination_args 1
test "$(readlink "$INIT_WEBUI_PATH")" = "$INIT_WEBUI_ROOT"
test "$(cat "$INIT_STUB_DIR"/webui-backup.*/webui/index.html)" = previously-misplaced-ui

# Respect a custom WebUI root and leave its working-directory files in place.
rm "$INIT_WEBUI_PATH"
mkdir "$INIT_WEBUI_PATH"
printf 'custom-ui\n' > "$INIT_WEBUI_PATH/index.html"
printf 'api:\n  http:\n    webui:\n      root: "./webui"\n' > "$INIT_STUB_DIR/config.yaml"
init_log_destination_args 1
test ! -L "$INIT_WEBUI_PATH"
test "$(cat "$INIT_WEBUI_PATH/index.html")" = custom-ui
else
# Without real symlinks only the metadata lookup can be exercised.
mkdir -p "$INIT_WEBUI_ROOT"
printf 'old-served-ui\n' > "$INIT_WEBUI_ROOT/index.html"
printf 'api:\n  http:\n    listen: ":9199"\n    webui:\n      root: "%s"\n' "$INIT_WEBUI_ROOT" > "$INIT_STUB_DIR/config.yaml"
init_log_destination_args 1
test "$(sed -n 's/^webui_root=//p' "$INIT_STUB_DIR/runtime.yaml.meta")" = "$INIT_WEBUI_ROOT"
printf 'api:\n  http:\n    webui:\n      root: "./webui"\n' > "$INIT_STUB_DIR/config.yaml"
init_log_destination_args 1
test "$(sed -n 's/^webui_root=//p' "$INIT_STUB_DIR/runtime.yaml.meta")" = './webui'
printf 'init WebUI symlink checks skipped: this host cannot create symlinks\n'
fi
rm -rf "$INIT_STUB_DIR"

SERVICE_LOG_DIR="$(mktemp -d "${TMPDIR:-/tmp}/oxidns-service-log-test.XXXXXX")"
# Records only the last argument, which is the message passed after `-t <tag>`.
cat > "$SERVICE_LOG_DIR/logger" <<'EOF'
#!/bin/sh
for last; do :; done
printf '%s\n' "$last" >> "$FAKE_LOGGER_OUT"
EOF
chmod 755 "$SERVICE_LOG_DIR/logger"
assert_service_event() {
	: > "$SERVICE_LOG_DIR/events.log"
	printf '%s' '{}' |
		PATH="$SERVICE_LOG_DIR:$PATH" FAKE_LOGGER_OUT="$SERVICE_LOG_DIR/events.log" \
		root/usr/libexec/rpcd/luci.oxidns call "service_$1" |
		json_ok "v.ok === false && v.code === '$2'"
	test "$(cat "$SERVICE_LOG_DIR/events.log")" = "$3"
}
assert_service_event start core_not_installed "service start ignored: OxiDNS core is not installed"
assert_service_event stop service_unavailable "service stop failed: init script not found: /etc/init.d/oxidns"
rm -rf "$SERVICE_LOG_DIR"

# Upgrade helper for the retired config_path setting, run from postinst.
MIGRATE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/oxidns-migrate.XXXXXX")"
mkdir "$MIGRATE_DIR/bin"
cat > "$MIGRATE_DIR/bin/uci" <<'EOF'
#!/bin/sh
set -eu
[ "${1:-}" = "-q" ] && shift
case "${1:-}" in
	get) grep -F "$2=" "$FAKE_UCI_STATE" | tail -n 1 | sed 's/^[^=]*=//' ;;
	delete)
		grep -F -v "$2=" "$FAKE_UCI_STATE" > "$FAKE_UCI_STATE.tmp" || true
		mv "$FAKE_UCI_STATE.tmp" "$FAKE_UCI_STATE"
		;;
	commit) exit 0 ;;
	*) exit 1 ;;
esac
EOF
chmod 755 "$MIGRATE_DIR/bin/uci"
run_migrate() {
	PATH="$MIGRATE_DIR/bin:$PATH" FAKE_UCI_STATE="$MIGRATE_DIR/uci" OXIDNS_CONFIG_PATH="$MIGRATE_DIR/config.yaml" \
		sh root/usr/share/oxidns/migrate-legacy-config-path.sh
}
printf 'legacy config\n' > "$MIGRATE_DIR/legacy.yaml"
printf 'oxidns.main.config_path=%s\noxidns.main.working_dir=/var/lib/oxidns\n' "$MIGRATE_DIR/legacy.yaml" > "$MIGRATE_DIR/uci"
run_migrate
test "$(cat "$MIGRATE_DIR/config.yaml")" = 'legacy config'
test "$(cat "$MIGRATE_DIR/legacy.yaml")" = 'legacy config'
! grep -q 'config_path' "$MIGRATE_DIR/uci"
grep -q 'oxidns.main.working_dir=/var/lib/oxidns' "$MIGRATE_DIR/uci"
# Nothing left to migrate, a relative path, an already present config and a
# missing legacy file all end with the option dropped and nothing copied.
rm -f "$MIGRATE_DIR/config.yaml"
run_migrate
test ! -e "$MIGRATE_DIR/config.yaml"
printf 'oxidns.main.config_path=etc/oxidns/config.yaml\n' > "$MIGRATE_DIR/uci"
run_migrate
test ! -e "$MIGRATE_DIR/config.yaml"
test ! -s "$MIGRATE_DIR/uci"
printf 'current config\n' > "$MIGRATE_DIR/config.yaml"
printf 'oxidns.main.config_path=%s\n' "$MIGRATE_DIR/legacy.yaml" > "$MIGRATE_DIR/uci"
run_migrate
test "$(cat "$MIGRATE_DIR/config.yaml")" = 'current config'
printf 'oxidns.main.config_path=%s\n' "$MIGRATE_DIR/missing.yaml" > "$MIGRATE_DIR/uci"
run_migrate
test ! -s "$MIGRATE_DIR/uci"
rm -rf "$MIGRATE_DIR"

# Default config helper, also run from postinst: the package template is
# copied only while the config is missing; an existing file is never touched.
DEFAULT_DIR="$(mktemp -d "${TMPDIR:-/tmp}/oxidns-default-config.XXXXXX")"
run_install_default() {
	OXIDNS_CONFIG_PATH="$DEFAULT_DIR/etc/oxidns/config.yaml" OXIDNS_DEFAULT_CONFIG_TEMPLATE="$PWD/root/usr/share/oxidns/config.default.yaml" \
		sh root/usr/share/oxidns/install-default-config.sh
}
run_install_default
cmp "$DEFAULT_DIR/etc/oxidns/config.yaml" "$PWD/root/usr/share/oxidns/config.default.yaml"
printf 'user config\n' > "$DEFAULT_DIR/etc/oxidns/config.yaml"
run_install_default
test "$(cat "$DEFAULT_DIR/etc/oxidns/config.yaml")" = 'user config'
rm "$DEFAULT_DIR/etc/oxidns/config.yaml"
OXIDNS_CONFIG_PATH="$DEFAULT_DIR/etc/oxidns/config.yaml" OXIDNS_DEFAULT_CONFIG_TEMPLATE="$DEFAULT_DIR/missing.yaml" \
	sh root/usr/share/oxidns/install-default-config.sh
test ! -e "$DEFAULT_DIR/etc/oxidns/config.yaml"
rm -rf "$DEFAULT_DIR"

DIST_DIR="$(mktemp -d "${TMPDIR:-/tmp}/luci-app-oxidns-dist.XXXXXX")"
scripts/build-luci-package.sh 0.1.0 "$DIST_DIR" >/dev/null
tar_has_member "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.ipk" control.tar.gz
tar_has_member "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.ipk" data.tar.gz
tar_nested_has_member "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.ipk" control.tar.gz postinst
tar_nested_has_member "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.ipk" control.tar.gz postrm
tar_nested_has_member "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.ipk" control.tar.gz conffiles
tar_nested_member_contains "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.ipk" control.tar.gz '^/etc/config/oxidns$'
tar_nested_member_contains "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.ipk" control.tar.gz 'migrate-legacy-config-path.sh'
tar_nested_member_contains "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.ipk" control.tar.gz 'install-default-config.sh'
tar_nested_member_contains "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.ipk" control.tar.gz '^Depends: .*unzip$'
# Both packaging paths carry the same upgrade migration, default config install and cache refresh.
node -e "const fs=require('fs');const makefile=fs.readFileSync('Makefile','utf8');for (const needle of ['+unzip','/etc/config/oxidns','migrate-legacy-config-path.sh','install-default-config.sh','rm -f /tmp/luci-indexcache*']) if (!makefile.includes(needle)) { console.error('Makefile lacks: ' + needle); process.exit(1); }"
tar_nested_has_member "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.ipk" data.tar.gz etc/init.d/oxidns
tar_nested_has_member "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.ipk" data.tar.gz usr/share/oxidns/config.default.yaml
tar_nested_has_member "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.ipk" data.tar.gz usr/share/oxidns/migrate-legacy-config-path.sh
tar_nested_has_member "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.ipk" data.tar.gz usr/share/oxidns/install-default-config.sh
# The migration runs before the default is installed, so a migrated config wins.
tar_nested_member_text "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.ipk" control.tar.gz postinst | postinst_installs_default_after_migration
for lib in fs json redact paths target yaml settings progress download service archive config-io config-override status logs webui core-install core-upload core-remove; do
	tar_nested_has_member "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.ipk" data.tar.gz "usr/share/oxidns/rpcd/lib/$lib.sh"
done
tar_has_member "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.apk" .PKGINFO
tar_member_contains "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.apk" .PKGINFO '^arch = noarch$'
tar_member_contains "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.apk" .PKGINFO '^datahash = [0-9a-f][0-9a-f]*$'
tar_member_contains "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.apk" .PKGINFO '^depend = yq$'
tar_member_contains "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.apk" .PKGINFO '^depend = unzip$'
apk_data_has_checksum "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.apk"
tar_has_member "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.apk" etc
tar_has_member "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.apk" etc/config
tar_has_member "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.apk" usr/share/luci/menu.d
tar_has_member "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.apk" www/luci-static/resources/view/oxidns
tar_has_member "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.apk" usr/libexec/rpcd/luci.oxidns
tar_has_member "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.apk" usr/share/oxidns/config.default.yaml
for lib in fs json redact paths target yaml settings progress download service archive config-io config-override status logs webui core-install core-upload core-remove; do
	tar_has_member "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.apk" "usr/share/oxidns/rpcd/lib/$lib.sh"
done
tar_has_member "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.apk" etc/init.d/oxidns
tar_has_member "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.apk" usr/share/oxidns/install-default-config.sh
tar_has_member "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.apk" .post-install
tar_member_contains "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.apk" .post-install 'migrate-legacy-config-path.sh'
tar_member_contains "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.apk" .post-install 'install-default-config.sh'
tar_has_member "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.apk" .post-upgrade
tar_member_contains "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.apk" .post-upgrade 'migrate-legacy-config-path.sh'
tar_member_contains "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.apk" .post-upgrade 'install-default-config.sh'
tar -xOzf "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.apk" .post-install 2>/dev/null | postinst_installs_default_after_migration
tar_has_member "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.apk" .post-deinstall
! tar_member_contains "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.apk" .post-deinstall 'migrate-legacy-config-path.sh'
! tar_member_contains "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.apk" .post-deinstall 'install-default-config.sh'

for locale in zh-cn ru; do
	package="luci-i18n-oxidns-$locale"
	i18n_base="$DIST_DIR/${package}_0.1.0-r1_all"
	lmo="usr/lib/lua/luci/i18n/oxidns.$locale.lmo"
	defaults="etc/uci-defaults/$package"
	tar_has_member "$i18n_base.ipk" control.tar.gz
	tar_has_member "$i18n_base.ipk" data.tar.gz
	tar_nested_has_member "$i18n_base.ipk" control.tar.gz postinst
	tar_nested_has_member "$i18n_base.ipk" data.tar.gz "$lmo"
	tar_nested_has_member "$i18n_base.ipk" data.tar.gz "$defaults"
	tar_has_member "$i18n_base.apk" .PKGINFO
	tar_member_contains "$i18n_base.apk" .PKGINFO '^arch = noarch$'
	tar_member_contains "$i18n_base.apk" .PKGINFO '^datahash = [0-9a-f][0-9a-f]*$'
	apk_data_has_checksum "$i18n_base.apk"
	tar_has_member "$i18n_base.apk" usr/lib/lua/luci/i18n
	tar_has_member "$i18n_base.apk" "$lmo"
	tar_has_member "$i18n_base.apk" "$defaults"
	tar_member_contains "$i18n_base.apk" .post-install "/$defaults"
	tar_member_contains "$i18n_base.apk" .post-upgrade "/$defaults"
done

rm -rf "$DIST_DIR"
