# rpcd library: configuration read/validate/save and conflict handling.
# Sourced by luci.oxidns; never executed directly.
# Cross-module globals (the only allowed implicit contract):
#   load_settings: CONFIG_PATH WORKING_DIR SERVICE_NAME CORE_REPOSITORY CORE_BUNDLE LOG_SYSLOG DOWNLOAD_PROXY GITHUB_TOKEN
#   download:      DOWNLOAD_ERROR DOWNLOAD_RC
#   archive:       SELECT_TAG SELECT_ASSET_NAME SELECT_URL SELECT_SHA256 SELECT_SIZE
#   core ops:      CORE_TMP_DIR UPLOAD_PATH

validate_config_file() {
	local FILE RENDER_CONFIG RUNTIME_PREVIEW OUTPUT
	FILE="$1"
	load_settings
	if [ ! -x "$OXIDNS_BIN" ]; then
		printf 'oxidns binary not found or not executable: %s' "$OXIDNS_BIN"
		return 1
	fi
	mkdir -p "$WORKING_DIR"
	RENDER_CONFIG="/usr/share/oxidns/render-runtime-config.sh"
	if [ -x "$RENDER_CONFIG" ] && command -v yq >/dev/null 2>&1; then
		# Validate what actually runs: base config + UCI overrides.
		RUNTIME_PREVIEW="$(mktemp "$TMP_ROOT/oxidns-runtime-check.XXXXXX")"
		if ! RUNTIME_CONFIG_PATH="$RUNTIME_PREVIEW" "$RENDER_CONFIG" "$FILE" >/dev/null 2>&1; then
			rm -f "$RUNTIME_PREVIEW"
			printf 'failed to render runtime config'
			return 1
		fi
		if OUTPUT="$("$OXIDNS_BIN" check -c "$RUNTIME_PREVIEW" -d "$WORKING_DIR" 2>&1)"; then
			rm -f "$RUNTIME_PREVIEW"
			printf '%s' "$OUTPUT"
			return 0
		fi
		rm -f "$RUNTIME_PREVIEW"
		printf '%s' "$OUTPUT"
		return 1
	fi
	"$OXIDNS_BIN" check -c "$FILE" -d "$WORKING_DIR" 2>&1
}

emit_config_read() {
	load_settings
	if [ ! -r "$CONFIG_PATH" ]; then
		printf '{"ok":false,"code":"config_not_found","message":"configuration file not found","path":'
		json_string "$CONFIG_PATH"
		printf '}\n'
		return 1
	fi
	printf '{'
	printf '"ok":true,'
	printf '"path":'
	json_string "$CONFIG_PATH"
	printf ',"mtime":'
	json_string "$(stat_mtime "$CONFIG_PATH")"
	printf ',"content":'
	json_file_string "$CONFIG_PATH"
	printf '}\n'
}

emit_config_validate() {
	local INPUT CONTENT TMP_FILE OUTPUT
	INPUT="$(cat)"
	CONTENT="$(input_value content "$INPUT")"
	TMP_FILE="$(mktemp "$TMP_ROOT/oxidns-config.XXXXXX")"
	if input_has_key content "$INPUT"; then
		if [ -z "$CONTENT" ]; then
			rm -f "$TMP_FILE"
			json_error "missing_content" "configuration content is required"
			return 1
		fi
		printf '%s' "$CONTENT" > "$TMP_FILE"
	elif [ -r "$CONFIG_PATH" ]; then
		cp "$CONFIG_PATH" "$TMP_FILE"
	else
		rm -f "$TMP_FILE"
		json_error "config_missing" "no configuration content or file available"
		return 1
	fi
	if OUTPUT="$(validate_config_file "$TMP_FILE")"; then
		rm -f "$TMP_FILE"
		printf '{"ok":true,"message":'
		json_string "${OUTPUT:-configuration is valid}"
		printf '}\n'
	else
		rm -f "$TMP_FILE"
		json_error "config_invalid" "$OUTPUT"
		return 1
	fi
}

emit_config_save() {
	local INPUT CONTENT BASE_MTIME RESTART TMP_FILE OUTPUT RESTART_STATUS MESSAGE
	local INIT SERVICE_OUT MSG
	load_settings
	INPUT="$(cat)"
	CONTENT="$(input_value content "$INPUT")"
	BASE_MTIME="$(input_value base_mtime "$INPUT")"
	RESTART="$(input_value restart "$INPUT")"
	[ -n "$RESTART" ] || RESTART="$(input_value reload "$INPUT")"

	if [ -z "$CONTENT" ]; then
		json_error "missing_content" "configuration content is required"
		return 1
	fi
	if [ -n "$BASE_MTIME" ] && [ -e "$CONFIG_PATH" ] && [ "$BASE_MTIME" != "$(stat_mtime "$CONFIG_PATH")" ]; then
		json_error "config_conflict" "configuration file changed since it was loaded"
		return 1
	fi

	TMP_FILE="$(mktemp "$TMP_ROOT/oxidns-config.XXXXXX")"
	printf '%s' "$CONTENT" > "$TMP_FILE"
	if ! OUTPUT="$(validate_config_file "$TMP_FILE")"; then
		rm -f "$TMP_FILE"
		json_error "config_invalid" "$OUTPUT"
		return 1
	fi

	mkdir -p "$(dirname "$CONFIG_PATH")"
	if [ -e "$CONFIG_PATH" ]; then
		mkdir -p "$WORKING_DIR/config-backups"
		cp "$CONFIG_PATH" "$WORKING_DIR/config-backups/config.yaml.$(date +%Y%m%d%H%M%S)" 2>/dev/null || true
	fi
	mv "$TMP_FILE" "$CONFIG_PATH"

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
	json_string "$CONFIG_PATH"
	printf ',"mtime":'
	json_string "$(stat_mtime "$CONFIG_PATH")"
	printf ',"restart":'
	json_string "$RESTART_STATUS"
	printf ',"message":'
	json_string "$MESSAGE"
	printf '}\n'
}
