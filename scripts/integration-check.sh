#!/bin/sh

set -eu

# Tests drive the entry script from the checkout; point it at the in-tree libs.
OXIDNS_LIB_DIR="$PWD/root/usr/share/oxidns/rpcd/lib"
export OXIDNS_LIB_DIR
command -v yq >/dev/null 2>&1 || {
	printf 'yq is required for integration checks\n' >&2
	exit 1
}

json_ok() {
	node -e "const v=JSON.parse(require('fs').readFileSync(0,'utf8')); if (!($1)) process.exit(1);"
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

# redact.sh: the two formerly duplicated redaction awk blocks now share one
# implementation. Verify tokens are removed from a redacted stream.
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

# Minimal jsonfilter double for select_release_asset's three asset columns.
cat > "$LIB_TEST_DIR/jsonfilter" <<'EOF'
#!/usr/bin/env node
const fs = require('fs');
const args = process.argv.slice(2);
let file, expr;
for (let i = 0; i < args.length; i++) {
	if (args[i] === '-i') file = args[++i];
	else if (args[i] === '-e') expr = args[++i];
}
const data = JSON.parse(fs.readFileSync(file, 'utf8'));
let values;
if (expr === '@.tag_name') values = [data.tag_name];
else if (expr.startsWith('@.assets[*].'))
	values = (data.assets || []).map(a => a[expr.slice('@.assets[*].'.length)]).filter(v => v !== undefined);
else process.exit(1);
for (const v of values) console.log(String(v));
process.exit(values.length ? 0 : 1);
EOF
chmod 755 "$LIB_TEST_DIR/jsonfilter"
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

cat > "$LIB_TEST_DIR/full.yaml" <<'EOF'
api:
  http:
    listen: ":9199"
    webui:
      root: "./webui"
EOF
WEBUI_DIR=/usr/share/oxidns/webui sh -c '
	. "$1"
	default_api_listen() { printf "0.0.0.0:9199"; }
	. "$2"
	write_openwrt_default_config "$3" "$4"
' sh "$LIB_DIR/status.sh" "$LIB_DIR/core-install.sh" "$LIB_TEST_DIR/full.yaml" "$LIB_TEST_DIR/full.openwrt.yaml"
grep -q '    listen: "0.0.0.0:9199"' "$LIB_TEST_DIR/full.openwrt.yaml"
grep -q '      root: "/usr/share/oxidns/webui"' "$LIB_TEST_DIR/full.openwrt.yaml"
yq -e '.api.http.listen == "0.0.0.0:9199" and .api.http.webui.root == "/usr/share/oxidns/webui"' "$LIB_TEST_DIR/full.openwrt.yaml" >/dev/null
cat > "$LIB_TEST_DIR/minimal.yaml" <<'EOF'
# api:
#   http:
#     listen: ":9199"
#     webui:
#       root: "./webui"
EOF
WRITE_CONFIG_RC=0
WEBUI_DIR=/usr/share/oxidns/webui sh -c '
	. "$1"
	default_api_listen() { printf "0.0.0.0:9199"; }
	. "$2"
	write_openwrt_default_config "$3" "$4"
' sh "$LIB_DIR/status.sh" "$LIB_DIR/core-install.sh" "$LIB_TEST_DIR/minimal.yaml" "$LIB_TEST_DIR/minimal.openwrt.yaml" || WRITE_CONFIG_RC=$?
test "$WRITE_CONFIG_RC" -eq 42

PATH_RESULT="$(
	sh -c '
		. "$1"
		for p in /etc/oxidns/config.yaml /etc/passwd; do
			if valid_config_path_setting "$p"; then printf "%s accept\n" "$p"; else printf "%s reject\n" "$p"; fi
		done
		for p in /var/lib/oxidns /var; do
			if valid_working_dir_setting "$p"; then printf "%s accept\n" "$p"; else printf "%s reject\n" "$p"; fi
		done
	' sh "$LIB_DIR/paths.sh"
)"
printf '%s\n' "$PATH_RESULT" | grep -q '^/etc/oxidns/config.yaml accept$'
printf '%s\n' "$PATH_RESULT" | grep -q '^/etc/passwd reject$'
printf '%s\n' "$PATH_RESULT" | grep -q '^/var/lib/oxidns accept$'
printf '%s\n' "$PATH_RESULT" | grep -q '^/var reject$'

cat > "$LIB_TEST_DIR/listen.yaml" <<'EOF'
api:
  http:
    listen: "127.0.0.1:9199"
EOF
LISTEN_RESULT="$(CONFIG_PATH="$LIB_TEST_DIR/listen.yaml" sh -c '. "$1"; config_api_listen' sh "$LIB_DIR/yaml.sh")"
test "$LISTEN_RESULT" = '127.0.0.1:9199'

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
printf '%s' '{"limit":"20","channel":"app"}' | root/usr/libexec/rpcd/luci.oxidns call logs_recent |
	json_ok "v.ok === true && v.source === 'logread' && v.component === 'app' && Array.isArray(v.lines)"

LIB_MISSING_RC=0
LIB_MISSING_OUT="$(OXIDNS_LIB_DIR="$LIB_TEST_DIR/nonexistent" root/usr/libexec/rpcd/luci.oxidns list 2>&1)" || LIB_MISSING_RC=$?
test "$LIB_MISSING_RC" -ne 0
printf '%s\n' "$LIB_MISSING_OUT" | node -e 'const v=JSON.parse(require("fs").readFileSync(0,"utf8")); if (v.code !== "lib_missing") process.exit(1);'
rm -rf "$LIB_TEST_DIR"

# Global log/api override: values live in UCI oxidns.override and the runtime
# config is generated at /var/oxidns/config.yaml (redirected via env in tests).
OVERRIDE_TEST_DIR="$(mktemp -d "${TMPDIR:-/tmp}/oxidns-override-test.XXXXXX")"
mkdir "$OVERRIDE_TEST_DIR/bin"
cat > "$OVERRIDE_TEST_DIR/config.yaml" <<'EOF'
runtime:
  worker_threads: 4
# base api comment
api:
  http: "127.0.0.1:9088"
log:
  level: info
# plugins comment
plugins:
  - tag: main
EOF
cat > "$OVERRIDE_TEST_DIR/uci-state" <<EOF
oxidns.main.config_path=$OVERRIDE_TEST_DIR/config.yaml
oxidns.override=override
oxidns.override.runtime_worker_threads=2
oxidns.override.log_level=info
oxidns.override.api_http_listen=:9199
oxidns.override.api_http_auth_username=admin
oxidns.override.api_http_auth_password=secret-password
EOF
cat > "$OVERRIDE_TEST_DIR/bin/uci" <<'EOF'
#!/bin/sh
set -eu
[ "${1:-}" = "-q" ] && shift
CMD="${1:-}"
shift || true
STATE="${FAKE_UCI_STATE:?}"
case "$CMD" in
	get)
		KEY="${1:-}"
		[ -f "$STATE" ] || exit 1
		grep -F "$KEY=" "$STATE" | tail -n 1 | sed 's/^[^=]*=//' || exit 1
		;;
	set)
		ASSIGNMENT="${1:-}"
		KEY="${ASSIGNMENT%%=*}"
		TMP_STATE="$STATE.tmp"
		if [ -f "$STATE" ]; then
			grep -F -v "$KEY=" "$STATE" > "$TMP_STATE" || true
		else
			: > "$TMP_STATE"
		fi
		printf '%s\n' "$ASSIGNMENT" >> "$TMP_STATE"
		mv "$TMP_STATE" "$STATE"
		;;
	delete)
		KEY="${1:-}"
		TMP_STATE="$STATE.tmp"
		if [ -f "$STATE" ]; then
			grep -F -v "$KEY=" "$STATE" > "$TMP_STATE" || true
			grep -F -v "$KEY." "$STATE" >> "$TMP_STATE" || true
			mv "$TMP_STATE" "$STATE"
		fi
		;;
	commit) exit 0 ;;
	*) exit 1 ;;
esac
EOF
cat > "$OVERRIDE_TEST_DIR/bin/jsonfilter" <<'EOF'
#!/usr/bin/env node
const fs = require('fs');
const expr = process.argv[process.argv.indexOf('-e') + 1] || '';
const key = expr.replace(/^@\./, '');
if (!/^[a-z_]+$/.test(key)) process.exit(1);
const data = JSON.parse(fs.readFileSync(0, 'utf8'));
if (data[key] === undefined) process.exit(1);
console.log(typeof data[key] === 'string' ? data[key] : JSON.stringify(data[key]));
EOF
cat > "$OVERRIDE_TEST_DIR/bin/oxidns" <<'EOF'
#!/bin/sh
exit 0
EOF
chmod 755 "$OVERRIDE_TEST_DIR/bin/uci" "$OVERRIDE_TEST_DIR/bin/jsonfilter" "$OVERRIDE_TEST_DIR/bin/oxidns"
override_call() {
	(
		export PATH="$OVERRIDE_TEST_DIR/bin:$PATH"
		export FAKE_UCI_STATE="$OVERRIDE_TEST_DIR/uci-state"
		export OXIDNS_BIN="$OVERRIDE_TEST_DIR/bin/oxidns"
		export RENDER_CONFIG="$PWD/root/usr/share/oxidns/render-runtime-config.sh"
		export RUNTIME_CONFIG_PATH="$OVERRIDE_TEST_DIR/runtime.yaml"
		export CONFIG_PATH="$OVERRIDE_TEST_DIR/config.yaml"
		export WORKING_DIR="$OVERRIDE_TEST_DIR"
		export TMP_ROOT="$OVERRIDE_TEST_DIR"
		export UCI_CONFIG_FILE="$OVERRIDE_TEST_DIR/uci-state"
		"$@"
	)
}
OVERRIDE_READ="$(override_call sh -c '
	load_settings() { :; }
	. "$1"
	. "$2"
	. "$3"
	emit_config_override_read
' sh "$LIB_DIR/json.sh" "$LIB_DIR/fs.sh" "$LIB_DIR/config-override.sh")"
printf '%s\n' "$OVERRIDE_READ" | node -e 'const v=JSON.parse(require("fs").readFileSync(0,"utf8")); if (!v.ok || v.runtime.worker_threads !== 2 || v.log.level !== "info" || v.api.http.listen !== ":9199" || v.api.http.auth.password !== "" || v.api_auth_password_set !== true || JSON.stringify(v).includes("secret-password")) process.exit(1);'
OVERRIDE_SAVE="$(override_call sh -c '
	load_settings() { :; }
	. "$1"
	. "$2"
	. "$3"
	printf "%s" "$4" | emit_config_override_save
' sh "$LIB_DIR/json.sh" "$LIB_DIR/fs.sh" "$LIB_DIR/config-override.sh" \
	'{"runtime":"{\"worker_threads\":4}","log":"{\"level\":\"debug\",\"rotation\":{\"type\":\"daily\",\"max_files\":7}}","api":"{\"http\":{\"listen\":\"0.0.0.0:9199\",\"auth\":{\"type\":\"basic\",\"username\":\"admin\",\"password\":\"\"},\"cors\":{\"allowed_origins\":[\"http://a.example\",\"http://b.example\"]}}}","base_mtime":"","restart":"false"}')"
printf '%s\n' "$OVERRIDE_SAVE" | json_ok "v.ok === true && v.path.endsWith('/runtime.yaml')"
grep -Fqx 'oxidns.override.runtime_worker_threads=4' "$OVERRIDE_TEST_DIR/uci-state"
grep -Fqx 'oxidns.override.log_level=debug' "$OVERRIDE_TEST_DIR/uci-state"
grep -Fqx 'oxidns.override.log_rotation_max_files=7' "$OVERRIDE_TEST_DIR/uci-state"
grep -Fqx 'oxidns.override.api_http_auth_password=secret-password' "$OVERRIDE_TEST_DIR/uci-state"
grep -Fqx 'oxidns.override.api_http_cors_allowed_origins=http://a.example,http://b.example' "$OVERRIDE_TEST_DIR/uci-state"
yq -e '.runtime.worker_threads == 4 and .plugins[0].tag == "main" and .log.level == "debug" and .log.rotation.type == "daily" and .log.rotation.max_files == 7 and .api.http.listen == "0.0.0.0:9199" and .api.http.auth.password == "secret-password" and (.api.http.cors.allowed_origins | length) == 2' "$OVERRIDE_TEST_DIR/runtime.yaml" >/dev/null
grep -q '# plugins comment' "$OVERRIDE_TEST_DIR/runtime.yaml"
yq -e '.log.level == "info" and .api.http == "127.0.0.1:9088"' "$OVERRIDE_TEST_DIR/config.yaml" >/dev/null
rm -rf "$OVERRIDE_TEST_DIR"

INIT_STUB_DIR="$(mktemp -d "${TMPDIR:-/tmp}/oxidns-init-stub.XXXXXX")"
printf '#!/bin/sh\nsleep 30\n' > "$INIT_STUB_DIR/oxidns"
: > "$INIT_STUB_DIR/config.yaml"
chmod 755 "$INIT_STUB_DIR/oxidns"
# Drive start_service from the real init script and record the procd params it sets.
printf '%s\n' \
	'set -eu' \
	'PROCD_ARGS="'"$INIT_STUB_DIR"'/procd-args"' \
	'config_load() { :; }' \
	'config_get() { case "$1" in CONFIG_PATH) CONFIG_PATH="'"$INIT_STUB_DIR"'/config.yaml" ;; WORKING_DIR) WORKING_DIR="'"$INIT_STUB_DIR"'" ;; esac; }' \
	'config_get_bool() { eval "$1=\$FAKE_UCI_VALUE"; }' \
	'procd_open_instance() { :; }' \
	'procd_close_instance() { :; }' \
	'procd_set_param() { printf "%s\n" "$*" >> "$PROCD_ARGS"; }' \
	'. "'"$PWD"'/root/etc/init.d/oxidns"' \
	'PROG="'"$INIT_STUB_DIR"'/oxidns"' \
	'WEBUI_DIR="'"$INIT_STUB_DIR"'/share/webui"' \
	'start_service' > "$INIT_STUB_DIR/drive.sh"
INIT_STUB_ARGS="$INIT_STUB_DIR/procd-args"
cat > "$INIT_STUB_DIR/render-config" <<EOF
#!/bin/sh
cp "$INIT_STUB_DIR/config.yaml" "\$RUNTIME_CONFIG_PATH"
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
rm -rf "$INIT_STUB_DIR"

scripts/check.sh
scripts/service-check.sh

root/usr/libexec/rpcd/luci.oxidns list | json_ok "'status' in v && 'core_install' in v && 'core_reinstall' in v && 'core_upload_install' in v && 'core_progress' in v && 'core_remove' in v && 'logs_recent' in v && 'config_override_read' in v && 'config_override_save' in v && 'settings_read' in v && !('config_basic_read' in v) && !('config_basic_save' in v)"
root/usr/libexec/rpcd/luci.oxidns call status | json_ok "v.ok === true && v.core && v.core.installed === false && v.webui && v.webui.installed === false && typeof v.webui.url === 'string' && typeof v.webui.local_only === 'boolean' && typeof v.webui.wildcard === 'boolean' && !('api' in v) && !('api_base_url' in v) && !('package' in v) && !('package_manager' in v)"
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
rm -rf "$TARGET_FAKE_BIN"
rm -f "$TARGET_CASES"
root/usr/libexec/rpcd/luci.oxidns call core_progress | json_ok "v.ok === true && typeof v.text === 'string'"
root/usr/libexec/rpcd/luci.oxidns call core_reinstall | json_ok "v.ok === false && v.code === 'core_not_installed'"
printf '%s' '{"path":"/etc/passwd"}' | root/usr/libexec/rpcd/luci.oxidns call core_upload_install | json_ok "v.ok === false && v.code === 'invalid_upload_path'"
LOCK_TEST_DIR="$(mktemp -d "${TMPDIR:-/tmp}/oxidns-lock-test.XXXXXX")"
mkdir -p "$LOCK_TEST_DIR/luci-oxidns/core-operation.lock"
printf '%s\n' "$$" > "$LOCK_TEST_DIR/luci-oxidns/core-operation.lock/pid"
TMPDIR="$LOCK_TEST_DIR" root/usr/libexec/rpcd/luci.oxidns call core_reinstall | json_ok "v.ok === false && v.code === 'core_operation_busy'"
rm -rf "$LOCK_TEST_DIR"
node -e "const acl=JSON.parse(require('fs').readFileSync('root/usr/share/rpcd/acl.d/luci-app-oxidns.json','utf8'))['luci-app-oxidns']; const read=acl.read.ubus['luci.oxidns']; const write=acl.write.ubus['luci.oxidns']; if (read.includes('config_validate') || !write.includes('config_validate') || !read.includes('config_override_read') || !write.includes('config_override_save')) process.exit(1);"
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
ln -s /etc/passwd "$UNSAFE_DIR/oxidns"
tar -czf "$UNSAFE_UPLOAD" -C "$UNSAFE_DIR" oxidns 2>/dev/null
assert_unsafe_upload_rejected "$UNSAFE_UPLOAD"
rm -f "$UNSAFE_UPLOAD" "$UNSAFE_DIR/oxidns"
mkfifo "$UNSAFE_DIR/oxidns"
tar -czf "$UNSAFE_UPLOAD" -C "$UNSAFE_DIR" oxidns 2>/dev/null
assert_unsafe_upload_rejected "$UNSAFE_UPLOAD"
rm -f "$UNSAFE_UPLOAD"
rm -rf "$UNSAFE_DIR"
printf '%s' '{"content":""}' | root/usr/libexec/rpcd/luci.oxidns call config_validate | json_ok "v.ok === false && v.code === 'missing_content'"
root/usr/libexec/rpcd/luci.oxidns call config_read | json_ok "v.ok === false && v.code === 'config_not_found'"
root/usr/libexec/rpcd/luci.oxidns call settings_read | json_ok "v.ok === true && v.log_syslog === true && v.core_repository === 'svenshi/oxidns' && v.core_bundle === 'full' && v.download_proxy === '' && v.github_token === '' && v.download_proxy_set === false && v.github_token_set === false && !('api_base_url' in v)"
FAKE_UCI_DIR="$(mktemp -d "${TMPDIR:-/tmp}/oxidns-fake-uci.XXXXXX")"
FAKE_UCI_STATE="$FAKE_UCI_DIR/state"
cat > "$FAKE_UCI_DIR/uci" <<'EOF'
#!/bin/sh
set -eu
[ "${1:-}" = "-q" ] && shift
CMD="${1:-}"
shift || true
STATE="${FAKE_UCI_STATE:?}"
case "$CMD" in
	get)
		KEY="${1:-}"
		[ -f "$STATE" ] || exit 1
		grep -F "$KEY=" "$STATE" | tail -n 1 | sed 's/^[^=]*=//' || exit 1
		;;
	set)
		ASSIGNMENT="${1:-}"
		KEY="${ASSIGNMENT%%=*}"
		VALUE="${ASSIGNMENT#*=}"
		TMP_STATE="$STATE.tmp"
		if [ -f "$STATE" ]; then
			grep -F -v "$KEY=" "$STATE" > "$TMP_STATE" || true
		else
			: > "$TMP_STATE"
		fi
		printf '%s=%s\n' "$KEY" "$VALUE" >> "$TMP_STATE"
		mv "$TMP_STATE" "$STATE"
		;;
	delete)
		KEY="${1:-}"
		TMP_STATE="$STATE.tmp"
		if [ -f "$STATE" ]; then
			grep -F -v "$KEY=" "$STATE" > "$TMP_STATE" || true
			mv "$TMP_STATE" "$STATE"
		fi
		;;
	commit)
		exit 0
		;;
	*)
		exit 1
		;;
esac
EOF
	chmod 755 "$FAKE_UCI_DIR/uci"
	PATH="$FAKE_UCI_DIR:$PATH" FAKE_UCI_STATE="$FAKE_UCI_STATE" root/usr/libexec/rpcd/luci.oxidns call settings_read |
		json_ok "v.ok === true && v.log_syslog === true"
	for LOG_SYSLOG_TEST in 0 1 0; do
		printf '{"log_syslog":"%s"}' "$LOG_SYSLOG_TEST" |
			PATH="$FAKE_UCI_DIR:$PATH" FAKE_UCI_STATE="$FAKE_UCI_STATE" root/usr/libexec/rpcd/luci.oxidns call settings_save |
			json_ok "v.ok === true && v.log_syslog === ($LOG_SYSLOG_TEST === 1)"
		PATH="$FAKE_UCI_DIR:$PATH" FAKE_UCI_STATE="$FAKE_UCI_STATE" root/usr/libexec/rpcd/luci.oxidns call settings_read |
			json_ok "v.ok === true && v.log_syslog === ($LOG_SYSLOG_TEST === 1)"
	done
	printf '%s' '{}' |
		PATH="$FAKE_UCI_DIR:$PATH" FAKE_UCI_STATE="$FAKE_UCI_STATE" root/usr/libexec/rpcd/luci.oxidns call settings_save |
		json_ok "v.ok === true && v.log_syslog === false"
	printf '%s' '{"log_syslog":"invalid"}' |
		PATH="$FAKE_UCI_DIR:$PATH" FAKE_UCI_STATE="$FAKE_UCI_STATE" root/usr/libexec/rpcd/luci.oxidns call settings_save |
		json_ok "v.ok === false && v.code === 'invalid_log_syslog'"
	PATH="$FAKE_UCI_DIR:$PATH" FAKE_UCI_STATE="$FAKE_UCI_STATE" root/usr/libexec/rpcd/luci.oxidns call settings_read |
		json_ok "v.ok === true && v.log_syslog === false"
	printf '%s' '{"core_repository":"svenshi/oxidns","core_bundle":"full","config_path":"etc/oxidns/config.yaml","working_dir":"/var/lib/oxidns","download_proxy":"","github_token":""}' |
		PATH="$FAKE_UCI_DIR:$PATH" FAKE_UCI_STATE="$FAKE_UCI_STATE" root/usr/libexec/rpcd/luci.oxidns call settings_save |
		json_ok "v.ok === false && v.code === 'invalid_config_path'"
	printf '%s' '{"core_repository":"svenshi/oxidns","core_bundle":"full","config_path":"/etc/oxidns/config.yaml","working_dir":"/var","download_proxy":"","github_token":""}' |
		PATH="$FAKE_UCI_DIR:$PATH" FAKE_UCI_STATE="$FAKE_UCI_STATE" root/usr/libexec/rpcd/luci.oxidns call settings_save |
		json_ok "v.ok === false && v.code === 'invalid_working_dir'"
	printf '%s' '{"core_repository":"svenshi/oxidns","core_bundle":"full","config_path":"/etc/oxidns/config.yaml","working_dir":"/var/lib/oxidns","download_proxy":"","github_token":""}' |
		PATH="$FAKE_UCI_DIR:$PATH" FAKE_UCI_STATE="$FAKE_UCI_STATE" root/usr/libexec/rpcd/luci.oxidns call settings_save |
		json_ok "v.ok === true && v.core_repository === 'svenshi/oxidns' && v.config_path === '/etc/oxidns/config.yaml' && v.working_dir === '/var/lib/oxidns' && v.download_proxy === '' && v.download_proxy_set === false"
	printf '%s' '{"core_repository":"svenshi/oxidns","core_bundle":"full","config_path":"/etc/oxidns/config.yaml","working_dir":"/var/lib/oxidns","download_proxy":"http://user:pass@example.invalid:8080","github_token":"github-secret-token"}' |
		PATH="$FAKE_UCI_DIR:$PATH" FAKE_UCI_STATE="$FAKE_UCI_STATE" root/usr/libexec/rpcd/luci.oxidns call settings_save |
		json_ok "v.ok === true && v.download_proxy === 'http://user:pass@example.invalid:8080' && v.github_token === '' && v.download_proxy_set === true && v.github_token_set === true && JSON.stringify(v).indexOf('github-secret-token') === -1"
	printf '%s' '{"core_repository":"svenshi/oxidns","core_bundle":"full","config_path":"/etc/oxidns/config.yaml","working_dir":"/var/lib/oxidns","download_proxy":"","github_token":""}' |
		PATH="$FAKE_UCI_DIR:$PATH" FAKE_UCI_STATE="$FAKE_UCI_STATE" root/usr/libexec/rpcd/luci.oxidns call settings_save |
		json_ok "v.ok === true && v.download_proxy_set === true && v.github_token === '' && v.github_token_set === true"
	printf '%s' '{"core_repository":"svenshi/oxidns","core_bundle":"full","config_path":"/etc/oxidns/config.yaml","working_dir":"/var/lib/oxidns","download_proxy":"","github_token":"","clear_download_proxy":"true","clear_github_token":"true"}' |
		PATH="$FAKE_UCI_DIR:$PATH" FAKE_UCI_STATE="$FAKE_UCI_STATE" root/usr/libexec/rpcd/luci.oxidns call settings_save |
		json_ok "v.ok === true && v.download_proxy === '' && v.download_proxy_set === false && v.github_token_set === false"
	cat > "$FAKE_UCI_STATE" <<'EOF'
oxidns.main.core_repository=svenshi/oxidns
oxidns.main.core_bundle=full
oxidns.main.config_path=/etc/oxidns/config.yaml
oxidns.main.working_dir=/var
oxidns.main.download_proxy=
oxidns.main.github_token=
EOF
	REMOVE_PREFLIGHT_DIR="$(mktemp -d "${TMPDIR:-/tmp}/oxidns-remove-preflight.XXXXXX")"
	printf '%s' '{"remove_workdir":"true"}' |
		PATH="$FAKE_UCI_DIR:$PATH" FAKE_UCI_STATE="$FAKE_UCI_STATE" TMPDIR="$REMOVE_PREFLIGHT_DIR" root/usr/libexec/rpcd/luci.oxidns call core_remove |
		json_ok "v.ok === false && v.code === 'unsafe_working_dir'"
	test -f "$REMOVE_PREFLIGHT_DIR/luci-oxidns/core-progress.log"
	! grep -q 'rm -f /usr/bin/oxidns' "$REMOVE_PREFLIGHT_DIR/luci-oxidns/core-progress.log"
	! grep -q 'rm -rf /usr/share/oxidns/webui' "$REMOVE_PREFLIGHT_DIR/luci-oxidns/core-progress.log"
	rm -rf "$REMOVE_PREFLIGHT_DIR"
	rm -rf "$FAKE_UCI_DIR"
printf '%s' '{"limit":"20"}' | root/usr/libexec/rpcd/luci.oxidns call logs_recent | json_ok "v.ok === true && v.source === 'logread' && Array.isArray(v.lines) && !('entries' in v)"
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

DIST_DIR="$(mktemp -d "${TMPDIR:-/tmp}/luci-app-oxidns-dist.XXXXXX")"
scripts/build-luci-package.sh 0.1.0 "$DIST_DIR" >/dev/null
tar_has_member "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.ipk" control.tar.gz
tar_has_member "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.ipk" data.tar.gz
tar_nested_has_member "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.ipk" control.tar.gz postinst
tar_nested_has_member "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.ipk" control.tar.gz postrm
tar_nested_has_member "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.ipk" data.tar.gz etc/init.d/oxidns
for lib in fs json redact paths target yaml settings progress download service archive config-io config-override status logs core-install core-upload core-remove; do
	tar_nested_has_member "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.ipk" data.tar.gz "usr/share/oxidns/rpcd/lib/$lib.sh"
done
tar_has_member "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.apk" .PKGINFO
tar_member_contains "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.apk" .PKGINFO '^arch = noarch$'
tar_member_contains "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.apk" .PKGINFO '^datahash = [0-9a-f][0-9a-f]*$'
tar_member_contains "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.apk" .PKGINFO '^depend = yq$'
apk_data_has_checksum "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.apk"
tar_has_member "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.apk" etc
tar_has_member "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.apk" etc/config
tar_has_member "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.apk" usr/share/luci/menu.d
tar_has_member "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.apk" www/luci-static/resources/view/oxidns
tar_has_member "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.apk" usr/libexec/rpcd/luci.oxidns
for lib in fs json redact paths target yaml settings progress download service archive config-io config-override status logs core-install core-upload core-remove; do
	tar_has_member "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.apk" "usr/share/oxidns/rpcd/lib/$lib.sh"
done
tar_has_member "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.apk" etc/init.d/oxidns
tar_has_member "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.apk" .post-install
tar_has_member "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.apk" .post-upgrade
tar_has_member "$DIST_DIR/luci-app-oxidns_0.1.0-r1_all.apk" .post-deinstall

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
