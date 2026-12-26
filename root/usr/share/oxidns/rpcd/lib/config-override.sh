# rpcd library: UCI-backed overrides of the global log/api YAML sections.
# Sourced by luci.oxidns; never executed directly.
# Overrides live in UCI section oxidns.override; /usr/share/oxidns/
# render-runtime-config.sh applies them to the base config to produce the
# runtime config at /var/oxidns/config.yaml. Other top-level sections
# (runtime, network, include, plugins) are never modified.
# Cross-module globals (the only allowed implicit contract):
#   load_settings: CONFIG_PATH WORKING_DIR SERVICE_NAME CORE_REPOSITORY CORE_BUNDLE LOG_SYSLOG DOWNLOAD_PROXY GITHUB_TOKEN
#   download:      DOWNLOAD_ERROR DOWNLOAD_RC
#   archive:       SELECT_TAG SELECT_ASSET_NAME SELECT_URL SELECT_SHA256 SELECT_SIZE
#   core ops:      CORE_TMP_DIR UPLOAD_PATH

uci_override_value() {
	local EXPR FILE
	EXPR="$1"
	FILE="$2"
	yq -r "$EXPR // \"\"" "$FILE"
}

uci_override_set() {
	local KEY EXPR FILE VALUE
	KEY="$1"
	EXPR="$2"
	FILE="$3"
	VALUE="$(uci_override_value "$EXPR" "$FILE")"
	if [ -n "$VALUE" ]; then
		uci -q set "oxidns.override.$KEY=$VALUE"
	else
		uci -q delete "oxidns.override.$KEY" >/dev/null 2>&1 || true
	fi
}

emit_config_override_read() {
	local MTIME EFFECTIVE_PATH
	load_settings
	if [ ! -r "$CONFIG_PATH" ]; then
		printf '{"ok":false,"code":"config_not_found","message":"configuration file not found","path":'
		json_string "$CONFIG_PATH"
		printf '}\n'
		return 1
	fi
	if ! command -v yq >/dev/null 2>&1; then
		json_error "yq_unavailable" "yq command not found"
		return 1
	fi
	EFFECTIVE_PATH="$CONFIG_PATH"
	if [ -x "$RENDER_CONFIG" ]; then
		if ! "$RENDER_CONFIG" >/dev/null 2>&1; then
			json_error "runtime_render_failed" "failed to render runtime config"
			return 1
		fi
		EFFECTIVE_PATH="${RUNTIME_CONFIG_PATH:-/var/oxidns/config.yaml}"
	fi
	MTIME="$(stat_mtime "$UCI_CONFIG_FILE")"
	# Never echo the API basic-auth password to the UI; report whether one is set.
	CONFIG_PATH="$EFFECTIVE_PATH" MTIME="$MTIME" \
		yq -o=json '
			{
				"ok": true,
				"path": strenv(CONFIG_PATH),
				"mtime": strenv(MTIME),
				"runtime": (.runtime // {}),
				"log": (.log // {}),
				"api_auth_password_set": ((.api.http.auth.password // "") != ""),
				"api": (if (.api.http.auth.password // "") != "" then .api | .http.auth.password = "" else (.api // {}) end)
			}
		' "$EFFECTIVE_PATH"
}

emit_config_override_save() {
	local INPUT RUNTIME_JSON LOG_JSON API_JSON BASE_MTIME RESTART OUTPUT
	local OVERRIDE_FILE PREVIEW_FILE OLD_USER OLD_PASS OLD_PASS_VALUE OLD_KEYS KEY
	local RESTART_STATUS MESSAGE INIT SERVICE_OUT MSG
	load_settings
	INPUT="$(cat)"
	RUNTIME_JSON="$(input_value runtime "$INPUT")"
	LOG_JSON="$(input_value log "$INPUT")"
	API_JSON="$(input_value api "$INPUT")"
	BASE_MTIME="$(input_value base_mtime "$INPUT")"
	RESTART="$(input_value restart "$INPUT")"

	if ! command -v yq >/dev/null 2>&1; then
		json_error "yq_unavailable" "yq command not found"
		return 1
	fi
	if [ ! -r "$CONFIG_PATH" ]; then
		printf '{"ok":false,"code":"config_not_found","message":"configuration file not found","path":'
		json_string "$CONFIG_PATH"
		printf '}\n'
		return 1
	fi
	if [ -n "$BASE_MTIME" ] && [ "$BASE_MTIME" != "$(stat_mtime "$UCI_CONFIG_FILE")" ]; then
		json_error "config_conflict" "override configuration changed since it was loaded"
		return 1
	fi

	[ -n "$RUNTIME_JSON" ] || RUNTIME_JSON='{}'
	[ -n "$LOG_JSON" ] || LOG_JSON='{}'
	[ -n "$API_JSON" ] || API_JSON='{}'
	OVERRIDE_FILE="$(mktemp "$TMP_ROOT/oxidns-override.XXXXXX")"
	printf '{"runtime":%s,"log":%s,"api":%s}\n' "$RUNTIME_JSON" "$LOG_JSON" "$API_JSON" > "$OVERRIDE_FILE"
	if ! yq -e '(.runtime | tag == "!!map") and (.log | tag == "!!map") and (.api | tag == "!!map")' "$OVERRIDE_FILE" >/dev/null 2>&1; then
		rm -f "$OVERRIDE_FILE"
		json_error "invalid_override" "runtime, log and api overrides must be JSON objects"
		return 1
	fi

	# The UI never receives the stored API password. Keep it when the username
	# is unchanged and the password field was left blank.
	OLD_USER="$(uci -q get oxidns.override.api_http_auth_username 2>/dev/null || true)"
	OLD_PASS="$(uci -q get oxidns.override.api_http_auth_password 2>/dev/null || true)"
	if [ -n "$OLD_PASS" ] &&
		[ "$(uci_override_value '.api.http.auth.password' "$OVERRIDE_FILE")" = "" ] &&
		[ "$(uci_override_value '.api.http.auth.username' "$OVERRIDE_FILE")" = "$OLD_USER" ]; then
		OLD_PASS_VALUE="$OLD_PASS" yq -i '.api.http.auth.password = strenv(OLD_PASS_VALUE)' "$OVERRIDE_FILE"
	fi

	# Validate the exact runtime config that would be produced before touching UCI.
	PREVIEW_FILE="$(mktemp "$TMP_ROOT/oxidns-runtime-preview.XXXXXX")"
	if RUNTIME_CONFIG_PATH="$PREVIEW_FILE" "$RENDER_CONFIG" "$CONFIG_PATH" "$OVERRIDE_FILE" >/dev/null 2>&1; then
		if OUTPUT="$("$OXIDNS_BIN" check -c "$PREVIEW_FILE" -d "$WORKING_DIR" 2>&1)"; then
			rm -f "$PREVIEW_FILE"
		else
			rm -f "$PREVIEW_FILE" "$OVERRIDE_FILE"
			json_error "config_invalid" "$OUTPUT"
			return 1
		fi
	else
		rm -f "$PREVIEW_FILE" "$OVERRIDE_FILE"
		json_error "invalid_override" "failed to render runtime config"
		return 1
	fi

	OLD_KEYS=""
	for KEY in runtime_worker_threads log_level log_file log_rotation_type log_rotation_max_files \
		api_http_listen api_http_ssl_cert api_http_ssl_key api_http_ssl_client_ca \
		api_http_ssl_require_client_cert api_http_auth_username api_http_auth_password \
		api_http_cors_allowed_origins api_http_webui_root api_http_webui_index; do
		OLD_KEYS="$OLD_KEYS $KEY=$(uci -q get "oxidns.override.$KEY" 2>/dev/null || true)
"
	done

	uci -q delete oxidns.override >/dev/null 2>&1 || true
	uci -q set oxidns.override=override
	uci_override_set runtime_worker_threads '.runtime.worker_threads' "$OVERRIDE_FILE"
	uci_override_set log_level '.log.level' "$OVERRIDE_FILE"
	uci_override_set log_file '.log.file' "$OVERRIDE_FILE"
	uci_override_set log_rotation_type '.log.rotation.type' "$OVERRIDE_FILE"
	uci_override_set log_rotation_max_files '.log.rotation.max_files' "$OVERRIDE_FILE"
	uci_override_set api_http_listen '.api.http.listen' "$OVERRIDE_FILE"
	uci_override_set api_http_ssl_cert '.api.http.ssl.cert' "$OVERRIDE_FILE"
	uci_override_set api_http_ssl_key '.api.http.ssl.key' "$OVERRIDE_FILE"
	uci_override_set api_http_ssl_client_ca '.api.http.ssl.client_ca' "$OVERRIDE_FILE"
	uci_override_set api_http_ssl_require_client_cert 'if .api.http.ssl.require_client_cert == true then "1" else "" end' "$OVERRIDE_FILE"
	uci_override_set api_http_auth_username '.api.http.auth.username' "$OVERRIDE_FILE"
	uci_override_set api_http_auth_password '.api.http.auth.password' "$OVERRIDE_FILE"
	uci_override_set api_http_cors_allowed_origins '(.api.http.cors.allowed_origins // []) | join(",")' "$OVERRIDE_FILE"
	uci_override_set api_http_webui_root '.api.http.webui.root' "$OVERRIDE_FILE"
	uci_override_set api_http_webui_index '.api.http.webui.index' "$OVERRIDE_FILE"
	rm -f "$OVERRIDE_FILE"

	if ! uci -q commit oxidns || ! "$RENDER_CONFIG" >/dev/null 2>&1; then
		# Restore the previous override section on failure.
		uci -q delete oxidns.override >/dev/null 2>&1 || true
		uci -q set oxidns.override=override
		printf '%s' "$OLD_KEYS" | while IFS='=' read -r KEY VALUE; do
			[ -n "$KEY" ] || continue
			if [ -n "$VALUE" ]; then
				uci -q set "oxidns.override.$KEY=$VALUE"
			fi
		done
		uci -q commit oxidns || true
		"$RENDER_CONFIG" >/dev/null 2>&1 || true
		json_error "override_commit_failed" "failed to save or render override configuration"
		return 1
	fi

	RESTART_STATUS="not_requested"
	MESSAGE="configuration saved"
	if [ "$RESTART" = "true" ] || [ "$RESTART" = "1" ]; then
		INIT="$(init_script)"
		SERVICE_OUT="$(mktemp "$TMP_ROOT/oxidns-service.XXXXXX")"
		if [ ! -x "$INIT" ]; then
			rm -f "$SERVICE_OUT"
			json_error "service_unavailable" "configuration saved, but init script was not found"
			return 1
		fi
		if run_init_action "$INIT" restart >"$SERVICE_OUT" 2>&1; then
			RESTART_STATUS="requested"
			MESSAGE="configuration saved and service restarted"
		else
			MSG="$(read_error_detail_file "$SERVICE_OUT" 2>/dev/null || true)"
			rm -f "$SERVICE_OUT"
			json_error "service_restart_failed" "configuration saved, but service restart failed: ${MSG:-service restart failed}"
			return 1
		fi
		rm -f "$SERVICE_OUT"
	fi

	printf '{"ok":true,"path":'
	json_string "${RUNTIME_CONFIG_PATH:-/var/oxidns/config.yaml}"
	printf ',"mtime":'
	json_string "$(stat_mtime "$UCI_CONFIG_FILE")"
	printf ',"restart":'
	json_string "$RESTART_STATUS"
	printf ',"message":'
	json_string "$MESSAGE"
	printf '}\n'
}
