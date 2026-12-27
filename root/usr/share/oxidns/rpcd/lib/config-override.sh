# rpcd library: UCI-backed overrides of the runtime, log and api sections.
# Sourced by luci.oxidns; never executed directly. The cross-module state
# every lib may use is declared once, in the entry file.
#
# Each override option lives in UCI section oxidns.override, one option per
# key. An option that is unset inherits the base config value, so an empty
# section renders a plain copy of the base. render-runtime-config.sh applies
# the options (it owns the key -> YAML path mapping); this module stages
# them, proves the result with `oxidns check` on a preview rendered by that
# same script from the staged values, and only then commits or reverts UCI.
# Other top-level sections (network, include, plugins) are never modified.
#
# The Override page does not depend on the config file: while it is missing
# the base values are empty, validation runs against the package default
# and a save installs that default first.

uci_override_get() {
	uci -q get "oxidns.override.$1" 2>/dev/null || true
}

# The file the overrides are applied to: the base config, or the package
# default while the base config is missing. Prints nothing when neither is
# readable, which leaves nothing to check the overrides against.
override_base_file() {
	if [ -r "$CONFIG_PATH" ]; then
		printf '%s' "$CONFIG_PATH"
	elif [ -r "$DEFAULT_CONFIG_TEMPLATE" ]; then
		printf '%s' "$DEFAULT_CONFIG_TEMPLATE"
	fi
	return 0
}

# Reads the 15 override values of the request's override document (JSON) as
# key=value lines. `// ""` would drop a false boolean, so values are selected
# on presence and stringified; an absent value becomes an empty line value.
override_values_expr() {
	printf '%s\n' '
		"runtime_worker_threads=" + ((.runtime.worker_threads | select(. != null) | tostring) // ""),
		"log_level=" + ((.log.level | select(. != null) | tostring) // ""),
		"log_file=" + ((.log.file | select(. != null) | tostring) // ""),
		"log_rotation_type=" + ((.log.rotation.type | select(. != null) | tostring) // ""),
		"log_rotation_max_files=" + ((.log.rotation.max_files | select(. != null) | tostring) // ""),
		"api_http_listen=" + ((.api.http.listen | select(. != null) | tostring) // ""),
		"api_http_ssl_cert=" + ((.api.http.ssl.cert | select(. != null) | tostring) // ""),
		"api_http_ssl_key=" + ((.api.http.ssl.key | select(. != null) | tostring) // ""),
		"api_http_ssl_client_ca=" + ((.api.http.ssl.client_ca | select(. != null) | tostring) // ""),
		"api_http_ssl_require_client_cert=" + ((.api.http.ssl.require_client_cert | select(. != null) | tostring) // ""),
		"api_http_auth_username=" + ((.api.http.auth.username | select(. != null) | tostring) // ""),
		"api_http_auth_password=" + ((.api.http.auth.password | select(. != null) | tostring) // ""),
		"api_http_cors_allowed_origins=" + ((.api.http.cors.allowed_origins // []) | join(",")),
		"api_http_webui_root=" + ((.api.http.webui.root | select(. != null) | tostring) // ""),
		"api_http_webui_index=" + ((.api.http.webui.index | select(. != null) | tostring) // "")
	'
}

# The staged override options, one "name=value" per line, held in a file so
# the request's values can be inspected, adjusted and replayed into UCI.
override_state_get() {
	sed -n "s/^$1=//p" "$OVERRIDE_STATE_FILE" | sed -n '1p'
}

override_state_set() {
	local NAME VALUE TMP_FILE
	NAME="$1"
	VALUE="$2"
	TMP_FILE="$OVERRIDE_STATE_FILE.tmp"
	grep -v "^$NAME=" "$OVERRIDE_STATE_FILE" > "$TMP_FILE" || true
	[ -z "$VALUE" ] || printf '%s=%s\n' "$NAME" "$VALUE" >> "$TMP_FILE"
	mv "$TMP_FILE" "$OVERRIDE_STATE_FILE"
}

override_state_count() {
	local COUNT
	COUNT="$(grep -c '=' "$OVERRIDE_STATE_FILE" || true)"
	printf '%s' "${COUNT:-0}"
}

# Replaces the oxidns.override section in the UCI staging area (not committed)
# with the staged options. uci get reflects them, so render-runtime-config.sh
# previews exactly what a commit would produce.
override_state_apply_uci() {
	uci -q revert oxidns.override >/dev/null 2>&1 || true
	uci -q delete oxidns.override >/dev/null 2>&1 || true
	[ -s "$OVERRIDE_STATE_FILE" ] || return 0
	uci -q set oxidns.override=override
	while IFS= read -r LINE; do
		[ -n "$LINE" ] || continue
		uci -q set "oxidns.override.$LINE"
	done < "$OVERRIDE_STATE_FILE"
}

override_discard_staging() {
	uci -q revert oxidns.override >/dev/null 2>&1 || true
}

# Turns the request body into staged UCI options. Prints a JSON error and
# returns 1 on invalid input; the caller must then discard the staging.
override_stage_from_input() {
	local INPUT RUNTIME_JSON LOG_JSON API_JSON DOC_FILE LINE NAME VALUE
	local STORED_USER STORED_PASS BASE_ROTATION
	INPUT="$1"
	if ! command -v yq >/dev/null 2>&1; then
		json_error "yq_unavailable" "yq command not found"
		return 1
	fi
	# Read by the caller for the check as well.
	OVERRIDE_BASE_FILE="$(override_base_file)"
	if [ -z "$OVERRIDE_BASE_FILE" ]; then
		json_error "config_not_found" "configuration file not found and the package default is missing"
		return 1
	fi
	RUNTIME_JSON="$(input_value runtime "$INPUT")"
	LOG_JSON="$(input_value log "$INPUT")"
	API_JSON="$(input_value api "$INPUT")"
	[ -n "$RUNTIME_JSON" ] || RUNTIME_JSON='{}'
	[ -n "$LOG_JSON" ] || LOG_JSON='{}'
	[ -n "$API_JSON" ] || API_JSON='{}'

	DOC_FILE="$(mktemp "$TMP_ROOT/oxidns-override.XXXXXX")"
	printf '{"runtime":%s,"log":%s,"api":%s}\n' "$RUNTIME_JSON" "$LOG_JSON" "$API_JSON" > "$DOC_FILE"
	if ! yq -e '(.runtime | tag) == "!!map" and (.log | tag) == "!!map" and (.api | tag) == "!!map"' "$DOC_FILE" >/dev/null 2>&1; then
		rm -f "$DOC_FILE"
		json_error "invalid_override" "runtime, log and api overrides must be JSON objects"
		return 1
	fi
	OVERRIDE_STATE_FILE="$DOC_FILE.values"
	if ! yq -r "$(override_values_expr)" "$DOC_FILE" > "$OVERRIDE_STATE_FILE" 2>/dev/null; then
		rm -f "$DOC_FILE" "$OVERRIDE_STATE_FILE"
		json_error "invalid_override" "override values must be strings, numbers, booleans or lists of strings"
		return 1
	fi
	rm -f "$DOC_FILE"
	# Exactly one line per option: a value containing a newline would split.
	if [ "$(grep -c '' "$OVERRIDE_STATE_FILE")" -ne 15 ]; then
		rm -f "$OVERRIDE_STATE_FILE"
		json_error "invalid_override" "override values must be single-line strings"
		return 1
	fi
	while IFS= read -r LINE; do
		VALUE="${LINE#*=}"
		if ! safe_single_line_value "$VALUE"; then
			rm -f "$OVERRIDE_STATE_FILE"
			json_error "invalid_override" "override values must be single-line strings"
			return 1
		fi
	done < "$OVERRIDE_STATE_FILE"
	# An empty value means "inherit the base config": only set options remain.
	awk 'index($0, "=") != length($0)' "$OVERRIDE_STATE_FILE" > "$OVERRIDE_STATE_FILE.kept"
	mv "$OVERRIDE_STATE_FILE.kept" "$OVERRIDE_STATE_FILE"

	# The UI never receives the stored API password: keep it when the username
	# is unchanged and no new password was entered.
	STORED_USER="$(uci_override_get api_http_auth_username)"
	STORED_PASS="$(uci_override_get api_http_auth_password)"
	if [ -z "$(override_state_get api_http_auth_password)" ] &&
		[ -n "$STORED_PASS" ] &&
		[ "$(override_state_get api_http_auth_username)" = "$STORED_USER" ]; then
		override_state_set api_http_auth_password "$STORED_PASS"
	fi
	if [ -z "$(override_state_get api_http_auth_username)" ]; then
		# Basic auth cannot be configured without a user.
		if [ -n "$(override_state_get api_http_auth_password)" ]; then
			rm -f "$OVERRIDE_STATE_FILE"
			json_error "invalid_override" "api.http.auth needs a username"
			return 1
		fi
	fi
	# max_files only means something next to a rotation type (the base may
	# provide one); "never" has none.
	BASE_ROTATION="$(yq -r '.log.rotation.type // "never"' "$OVERRIDE_BASE_FILE" 2>/dev/null || printf never)"
	if [ -z "$(override_state_get log_rotation_type)" ] &&
		[ -n "$(override_state_get log_rotation_max_files)" ] &&
		[ "$BASE_ROTATION" = "never" ]; then
		rm -f "$OVERRIDE_STATE_FILE"
		json_error "invalid_override" "log.rotation.max_files needs a rotation type"
		return 1
	fi
	if [ "$(override_state_get log_rotation_type)" = "never" ]; then
		override_state_set log_rotation_max_files ""
	fi
	# The WebUI toggle wins over WebUI path overrides.
	if [ "$WEBUI_ENABLED" != "1" ]; then
		override_state_set api_http_webui_root ""
		override_state_set api_http_webui_index ""
	fi
	override_state_apply_uci
}

override_invalid_output() {
	local CODE OUTPUT
	CODE="$1"
	OUTPUT="$2"
	override_discard_staging
	json_error "$CODE" "$OUTPUT"
	return 1
}

emit_config_override_read() {
	local MTIME PASSWORD_SET API_PASSWORD_SET BASE_JSON
	local V_WORKER_THREADS V_LOG_LEVEL V_LOG_FILE V_ROT_TYPE V_ROT_MAX V_LISTEN
	local V_SSL_CERT V_SSL_KEY V_SSL_CA V_SSL_REQUIRE V_AUTH_USER V_AUTH_PASS V_CORS V_WEBUI_ROOT V_WEBUI_INDEX
	load_settings
	if ! command -v yq >/dev/null 2>&1; then
		json_error "yq_unavailable" "yq command not found"
		return 1
	fi
	MTIME="$(stat_mtime "$UCI_CONFIG_FILE")"
	PASSWORD_SET=0
	V_WORKER_THREADS="$(uci_override_get runtime_worker_threads)"
	V_LOG_LEVEL="$(uci_override_get log_level)"
	V_LOG_FILE="$(uci_override_get log_file)"
	V_ROT_TYPE="$(uci_override_get log_rotation_type)"
	V_ROT_MAX="$(uci_override_get log_rotation_max_files)"
	V_LISTEN="$(uci_override_get api_http_listen)"
	V_SSL_CERT="$(uci_override_get api_http_ssl_cert)"
	V_SSL_KEY="$(uci_override_get api_http_ssl_key)"
	V_SSL_CA="$(uci_override_get api_http_ssl_client_ca)"
	V_SSL_REQUIRE="$(uci_override_get api_http_ssl_require_client_cert)"
	V_AUTH_USER="$(uci_override_get api_http_auth_username)"
	V_AUTH_PASS="$(uci_override_get api_http_auth_password)"
	V_CORS="$(uci_override_get api_http_cors_allowed_origins)"
	V_WEBUI_ROOT="$(uci_override_get api_http_webui_root)"
	V_WEBUI_INDEX="$(uci_override_get api_http_webui_index)"
	[ -z "$V_AUTH_PASS" ] || PASSWORD_SET=1
	# Without a base config there is nothing to show or to inherit.
	BASE_JSON='{}'
	API_PASSWORD_SET=0
	if [ -r "$CONFIG_PATH" ]; then
		BASE_JSON="$(yq -o=json -I=0 '(.api.http = ((.api.http | select(tag == "!!str") | { "listen": . }) // .api.http)) | {"runtime": (.runtime // {}), "log": (.log // {}), "api": ((.api // {}) | del(.http.auth.password))}' "$CONFIG_PATH" 2>/dev/null)" ||
			BASE_JSON='{}'
		if [ "$(yq -o=json -I=0 '((.api.http.auth.password // "") != "")' "$CONFIG_PATH" 2>/dev/null)" = "true" ]; then
			API_PASSWORD_SET=1
		fi
	fi

	# "override": the raw option values, all strings, "" meaning inherit.
	# "base": the same three sections of the base config, typed, for placeholders.
	printf '{"ok":true,"path":'
	json_string "$UCI_CONFIG_FILE"
	printf ',"mtime":'
	json_string "$MTIME"
	printf ',"webui_enabled":'
	json_bool "$WEBUI_ENABLED"
	printf ',"override_count":'
	json_string "$(override_option_count)"
	printf ',"override":{"runtime":{"worker_threads":'
	json_string "$V_WORKER_THREADS"
	printf '},"log":{"level":'
	json_string "$V_LOG_LEVEL"
	printf ',"file":'
	json_string "$V_LOG_FILE"
	printf ',"rotation":{"type":'
	json_string "$V_ROT_TYPE"
	printf ',"max_files":'
	json_string "$V_ROT_MAX"
	printf '}},"api":{"http":{"listen":'
	json_string "$V_LISTEN"
	printf ',"ssl":{"cert":'
	json_string "$V_SSL_CERT"
	printf ',"key":'
	json_string "$V_SSL_KEY"
	printf ',"client_ca":'
	json_string "$V_SSL_CA"
	printf ',"require_client_cert":'
	json_string "$V_SSL_REQUIRE"
	printf '},"auth":{"username":'
	json_string "$V_AUTH_USER"
	printf ',"password":""},"cors":{"allowed_origins":'
	json_string "$V_CORS"
	printf '},"webui":{"root":'
	json_string "$V_WEBUI_ROOT"
	printf ',"index":'
	json_string "$V_WEBUI_INDEX"
	printf '}}}}'
	printf ',"override_password_set":'
	json_bool "$PASSWORD_SET"
	printf ',"base":'
	printf '%s' "$BASE_JSON"
	printf ',"api_password_set":'
	json_bool "$API_PASSWORD_SET"
	printf '}\n'
}

emit_config_override_validate() {
	local INPUT OUTPUT OVERRIDE_STATE_FILE OVERRIDE_BASE_FILE
	INPUT="$(cat)"
	load_settings
	trap 'override_discard_staging' EXIT
	override_stage_from_input "$INPUT" || return 1
	if OUTPUT="$(validate_config_file "$OVERRIDE_BASE_FILE")"; then
		override_discard_staging
		printf '{"ok":true,"message":'
		json_string "${OUTPUT:-configuration is valid}"
		printf '}\n'
	else
		override_invalid_output "config_invalid" "$OUTPUT"
	fi
}

emit_config_override_save() {
	local INPUT BASE_MTIME RESTART OUTPUT RESTART_STATUS MESSAGE OVERRIDE_STATE_FILE OVERRIDE_BASE_FILE
	local INSTALL_RC
	INPUT="$(cat)"
	BASE_MTIME="$(input_value base_mtime "$INPUT")"
	RESTART="$(input_value restart "$INPUT")"
	load_settings
	if [ -n "$BASE_MTIME" ] && [ "$BASE_MTIME" != "$(stat_mtime "$UCI_CONFIG_FILE")" ]; then
		json_error "config_conflict" "override configuration changed since it was loaded"
		return 1
	fi
	# A missing base config is restored from the package default first, as a
	# core install does, so saving does not depend on the file either.
	INSTALL_RC=0
	install_default_config_if_missing || INSTALL_RC=$?
	case "$INSTALL_RC" in
		0|1) ;;
		2)
			json_error "default_config_missing" "the default configuration template is missing"
			return 1
			;;
		*)
			json_error "default_config_failed" "failed to install the default configuration"
			return 1
			;;
	esac
	# From here on an unexpected exit must not leave staged options behind.
	trap 'override_discard_staging' EXIT
	override_stage_from_input "$INPUT" || return 1
	if ! OUTPUT="$(validate_config_file "$CONFIG_PATH")"; then
		override_invalid_output "config_invalid" "$OUTPUT"
		return 1
	fi
	if ! uci -q commit oxidns; then
		override_invalid_output "override_commit_failed" "failed to commit oxidns override options"
		return 1
	fi
	# The service renders the runtime config again when it starts; this keeps
	# the file current for status and for anyone inspecting it.
	if ! "$RENDER_CONFIG" "$CONFIG_PATH" >/dev/null 2>&1; then
		syslog_service_event "runtime config render failed after saving overrides; the service will retry at start"
	fi
	MESSAGE="overrides saved"
	if ! restart_service_after_save "$RESTART" overrides; then
		return 1
	fi
	if [ "$RESTART_STATUS" = "requested" ]; then
		MESSAGE="overrides saved and service restarted"
	fi
	if [ "$INSTALL_RC" = "0" ]; then
		MESSAGE="$MESSAGE; the missing configuration file was restored from the package default"
	fi
	printf '{"ok":true,"path":'
	json_string "$UCI_CONFIG_FILE"
	printf ',"mtime":'
	json_string "$(stat_mtime "$UCI_CONFIG_FILE")"
	printf ',"override_count":'
	json_string "$(override_option_count)"
	printf ',"restart":'
	json_string "$RESTART_STATUS"
	printf ',"message":'
	json_string "$MESSAGE"
	printf '}\n'
}
