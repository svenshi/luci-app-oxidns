# rpcd library: configuration read/validate/save and conflict handling.
# Sourced by luci.oxidns; never executed directly. The cross-module state
# every lib may use is declared once, in the entry file.

# Installs the package's default configuration when the base config does not
# exist yet. The template lives under /usr/share and is copied, never moved,
# so package upgrades cannot touch /etc/oxidns/config.yaml.
#   0 installed, 1 a config already exists, 2 template missing, 3 copy failed
install_default_config_if_missing() {
	if [ -e "$CONFIG_PATH" ]; then
		return 1
	fi
	if [ ! -r "$DEFAULT_CONFIG_TEMPLATE" ]; then
		return 2
	fi
	mkdir -p "$(dirname "$CONFIG_PATH")" || return 3
	cp "$DEFAULT_CONFIG_TEMPLATE" "$CONFIG_PATH" || return 3
	return 0
}

# Runs `oxidns check` on what would actually run for a base config: the base
# merged with the UCI overrides by the same renderer the init script uses.
# Prints the checker output. Writes nothing outside TMP_ROOT.
validate_config_file() {
	local FILE RUNTIME_PREVIEW OUTPUT
	FILE="$1"
	load_settings
	if [ ! -x "$OXIDNS_BIN" ]; then
		printf 'oxidns binary not found or not executable: %s' "$OXIDNS_BIN"
		return 1
	fi
	mkdir -p "$WORKING_DIR"
	if [ -x "$RENDER_CONFIG" ] && command -v yq >/dev/null 2>&1; then
		RUNTIME_PREVIEW="$(mktemp "$TMP_ROOT/oxidns-runtime-check.XXXXXX")"
		if ! RUNTIME_CONFIG_PATH="$RUNTIME_PREVIEW" RUNTIME_META_PATH="$RUNTIME_PREVIEW.meta" \
			"$RENDER_CONFIG" "$FILE" >/dev/null 2>&1; then
			rm -f "$RUNTIME_PREVIEW" "$RUNTIME_PREVIEW.meta"
			printf 'failed to render runtime config'
			return 1
		fi
		if OUTPUT="$("$OXIDNS_BIN" check -c "$RUNTIME_PREVIEW" -d "$WORKING_DIR" 2>&1)"; then
			rm -f "$RUNTIME_PREVIEW" "$RUNTIME_PREVIEW.meta"
			printf '%s' "$OUTPUT"
			return 0
		fi
		rm -f "$RUNTIME_PREVIEW" "$RUNTIME_PREVIEW.meta"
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
	printf ',"override_count":'
	json_string "$(override_option_count)"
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

	MESSAGE="configuration saved"
	if ! restart_service_after_save "$RESTART" configuration; then
		return 1
	fi
	if [ "$RESTART_STATUS" = "requested" ]; then
		MESSAGE="configuration saved and service restarted"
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
