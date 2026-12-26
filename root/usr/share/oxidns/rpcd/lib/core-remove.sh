# rpcd library: remove the installed core and optionally its config/workdir.
# Sourced by luci.oxidns; never executed directly.
# Cross-module globals (the only allowed implicit contract):
#   load_settings: CONFIG_PATH WORKING_DIR SERVICE_NAME CORE_REPOSITORY CORE_BUNDLE LOG_SYSLOG DOWNLOAD_PROXY GITHUB_TOKEN
#   download:      DOWNLOAD_ERROR DOWNLOAD_RC
#   archive:       SELECT_TAG SELECT_ASSET_NAME SELECT_URL SELECT_SHA256 SELECT_SIZE
#   core ops:      CORE_TMP_DIR UPLOAD_PATH

emit_core_remove_locked() {
	local INPUT REMOVE_CONFIG REMOVE_WORKDIR CONFIG_REMOVED WORKDIR_REMOVED CONFIG_BACKUP INIT UPGRADE_WEBUI_PATH
	INPUT="$(cat)"
	load_settings
	core_progress_reset "remove OxiDNS core"
	REMOVE_CONFIG="$(input_bool remove_config "$INPUT")"
	REMOVE_WORKDIR="$(input_bool remove_workdir "$INPUT")"
	CONFIG_REMOVED=0
	WORKDIR_REMOVED=0
	CONFIG_BACKUP=""

	if [ "$REMOVE_CONFIG" = "1" ] && ! safe_remove_config_path "$CONFIG_PATH"; then
		core_progress_log "error" "refusing unsafe config path: $CONFIG_PATH"
		json_detailed_error "unsafe_config_path" "refusing to delete unsafe configuration path" "remove_config" "config=$CONFIG_PATH"
		return 1
	fi
	if [ "$REMOVE_WORKDIR" = "1" ] && ! safe_remove_working_dir "$WORKING_DIR"; then
		core_progress_log "error" "refusing unsafe working directory: $WORKING_DIR"
		json_detailed_error "unsafe_working_dir" "refusing to delete unsafe working directory" "remove_working_dir" "working_dir=$WORKING_DIR"
		return 1
	fi
	if [ "$REMOVE_WORKDIR" = "1" ] && [ "$REMOVE_CONFIG" != "1" ] && path_is_under "$CONFIG_PATH" "$WORKING_DIR" && [ -e "$CONFIG_PATH" ]; then
		CONFIG_BACKUP="$(mktemp "$TMP_ROOT/oxidns-config-preserve.XXXXXX")"
		core_progress_command "preserve $CONFIG_PATH before removing $WORKING_DIR"
		if cp "$CONFIG_PATH" "$CONFIG_BACKUP" 2>/dev/null; then
			:
		else
			rm -f "$CONFIG_BACKUP"
			CONFIG_BACKUP=""
			core_progress_log "error" "failed to preserve config before removing working directory"
			json_detailed_error "config_preserve_failed" "failed to preserve configuration before removing working directory" "remove_working_dir" "config=$CONFIG_PATH working_dir=$WORKING_DIR"
			return 1
		fi
	fi

	INIT="$(init_script)"
	if [ -x "$INIT" ]; then
		core_progress_command "$INIT stop"
		"$INIT" stop >/dev/null 2>&1 || true
		core_progress_command "$INIT disable"
		"$INIT" disable >/dev/null 2>&1 || true
	fi
	core_progress_command "rm -f $OXIDNS_BIN"
	rm -f "$OXIDNS_BIN"
	core_progress_command "rm -rf $WEBUI_DIR"
	rm -rf "$WEBUI_DIR"
	UPGRADE_WEBUI_PATH="$WORKING_DIR/webui"
	if [ -L "$UPGRADE_WEBUI_PATH" ] && [ "$(readlink "$UPGRADE_WEBUI_PATH")" = "$WEBUI_DIR" ]; then
		core_progress_command "rm -f $UPGRADE_WEBUI_PATH"
		rm -f "$UPGRADE_WEBUI_PATH"
	fi

	if [ "$REMOVE_CONFIG" = "1" ]; then
		core_progress_command "rm -f $CONFIG_PATH"
		rm -f "$CONFIG_PATH"
		CONFIG_REMOVED=1
	fi
	if [ "$REMOVE_WORKDIR" = "1" ]; then
		core_progress_command "rm -rf $WORKING_DIR"
		rm -rf "$WORKING_DIR"
		WORKDIR_REMOVED=1
	fi
	if [ -n "$CONFIG_BACKUP" ] && [ -f "$CONFIG_BACKUP" ]; then
		core_progress_command "restore preserved config to $CONFIG_PATH"
		mkdir -p "$(dirname "$CONFIG_PATH")"
		mv "$CONFIG_BACKUP" "$CONFIG_PATH"
	fi
	core_progress_log "success" "core removed"
	printf '{"ok":true,"action":"remove","binary_path":'
	json_string "$OXIDNS_BIN"
	printf ',"webui_path":'
	json_string "$WEBUI_DIR"
	printf ',"config_path":'
	json_string "$CONFIG_PATH"
	printf ',"working_dir":'
	json_string "$WORKING_DIR"
	printf ',"config_removed":'
	json_bool "$CONFIG_REMOVED"
	printf ',"working_dir_removed":'
	json_bool "$WORKDIR_REMOVED"
	printf ',"config_preserved":'
	if [ "$CONFIG_REMOVED" = "1" ]; then json_bool 0; else json_bool 1; fi
	printf ',"working_dir_preserved":'
	if [ "$WORKDIR_REMOVED" = "1" ]; then json_bool 0; else json_bool 1; fi
	printf '}\n'
}

emit_core_remove() {
	run_with_core_lock emit_core_remove_locked
}
