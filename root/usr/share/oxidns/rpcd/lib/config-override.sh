# rpcd library: targeted overrides of the global log/api YAML sections.
# Sourced by luci.oxidns; never executed directly. Other top-level sections
# (runtime, network, include, plugins) are left untouched by design.
# Cross-module globals (the only allowed implicit contract):
#   load_settings: CONFIG_PATH WORKING_DIR SERVICE_NAME CORE_REPOSITORY CORE_BUNDLE LOG_SYSLOG DOWNLOAD_PROXY GITHUB_TOKEN
#   download:      DOWNLOAD_ERROR DOWNLOAD_RC
#   archive:       SELECT_TAG SELECT_ASSET_NAME SELECT_URL SELECT_SHA256 SELECT_SIZE
#   core ops:      CORE_TMP_DIR UPLOAD_PATH

emit_config_override_read() {
	local OUTPUT MTIME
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
	MTIME="$(stat_mtime "$CONFIG_PATH")"
	# Never echo the API basic-auth password to the UI; report whether one is set.
	CONFIG_PATH="$CONFIG_PATH" MTIME="$MTIME" \
		yq -o=json '
			{
				"ok": true,
				"path": strenv(CONFIG_PATH),
				"mtime": strenv(MTIME),
				"log": (.log // {}),
				"api_auth_password_set": ((.api.http.auth.password // "") != ""),
				"api": (if (.api.http.auth.password // "") != "" then .api | .http.auth.password = "" else (.api // {}) end)
			}
		' "$CONFIG_PATH"
}

emit_config_override_save() {
	local INPUT LOG_JSON API_JSON BASE_MTIME RESTART TMP_FILE OUTPUT
	local OVERRIDE_FILE ORIG_FILE OVERRIDE_RC RESTART_STATUS MESSAGE INIT SERVICE_OUT MSG
	load_settings
	INPUT="$(cat)"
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
	if [ -n "$BASE_MTIME" ] && [ "$BASE_MTIME" != "$(stat_mtime "$CONFIG_PATH")" ]; then
		json_error "config_conflict" "configuration file changed since it was loaded"
		return 1
	fi

	[ -n "$LOG_JSON" ] || LOG_JSON='{}'
	[ -n "$API_JSON" ] || API_JSON='{}'
	OVERRIDE_FILE="$(mktemp "$TMP_ROOT/oxidns-override.XXXXXX")"
	printf '{"log":%s,"api":%s}\n' "$LOG_JSON" "$API_JSON" > "$OVERRIDE_FILE"
	if ! yq -e '(.log | tag == "!!map") and (.api | tag == "!!map")' "$OVERRIDE_FILE" >/dev/null 2>&1; then
		rm -f "$OVERRIDE_FILE"
		json_error "invalid_override" "log and api overrides must be JSON objects"
		return 1
	fi

	TMP_FILE="$(mktemp "$TMP_ROOT/oxidns-config.XXXXXX")"
	ORIG_FILE="$(mktemp "$TMP_ROOT/oxidns-config-orig.XXXXXX")"
	cp "$CONFIG_PATH" "$TMP_FILE"
	cp "$CONFIG_PATH" "$ORIG_FILE"
	OVERRIDE_FILE_PATH="$OVERRIDE_FILE" \
		yq -i 'del(.log, .api) | .log = (load(strenv(OVERRIDE_FILE_PATH)) | .log) | .api = (load(strenv(OVERRIDE_FILE_PATH)) | .api)' "$TMP_FILE"
	OVERRIDE_RC="$?"
	rm -f "$OVERRIDE_FILE"
	if [ "$OVERRIDE_RC" -ne 0 ]; then
		rm -f "$TMP_FILE" "$ORIG_FILE"
		json_error "invalid_override" "failed to apply log and api overrides"
		return 1
	fi
	# The UI never receives the stored API password. Keep it when the username
	# is unchanged and the password field was left blank.
	ORIG_FILE_PATH="$ORIG_FILE" \
		yq -i '
			(load(strenv(ORIG_FILE_PATH))) as $orig |
			if (.api.http.auth.password // "") == "" and
				($orig.api.http.auth.password // "") != "" and
				(.api.http.auth.username // "") == ($orig.api.http.auth.username // "")
			then .api.http.auth.password = $orig.api.http.auth.password
			else . end
		' "$TMP_FILE" || {
		rm -f "$TMP_FILE" "$ORIG_FILE"
		json_error "invalid_override" "failed to preserve API password"
		return 1
	}
	rm -f "$ORIG_FILE"

	if ! OUTPUT="$(validate_config_file "$TMP_FILE")"; then
		rm -f "$TMP_FILE"
		json_error "config_invalid" "$OUTPUT"
		return 1
	fi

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
