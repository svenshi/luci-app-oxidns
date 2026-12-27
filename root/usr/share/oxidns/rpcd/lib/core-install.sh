# rpcd library: install/reinstall the core from an official GitHub release.
# Sourced by luci.oxidns; never executed directly. CORE_TMP_DIR and the
# SELECT_* outputs are cross-module state declared in the entry file and are
# deliberately not assigned local.

# Shared by release install and upload install. Installs the staged binary
# atomically via a temp file in CORE_TMP_DIR.
install_core_binary() {
	local SRC_BIN
	SRC_BIN="$1"
	core_progress_command "install -m 755 $SRC_BIN $OXIDNS_BIN"
	mkdir -p "$(dirname "$OXIDNS_BIN")" "$WORKING_DIR"
	cp "$SRC_BIN" "$CORE_TMP_DIR/oxidns.new"
	chmod 755 "$CORE_TMP_DIR/oxidns.new"
	mv "$CORE_TMP_DIR/oxidns.new" "$OXIDNS_BIN"
}

# Shared by release install and upload install: installs the default config
# when the base config is missing, then stages the WebUI selected in
# settings. Runs before the service is stopped; every failure here is
# reported as a JSON error and returns 1 with nothing installed changed.
prepare_install_files() {
	local UNPACK_DIR DEFAULT_RC
	UNPACK_DIR="$1"
	if install_default_config_if_missing; then
		core_progress_command "install default config to $CONFIG_PATH"
		core_progress_log "success" "installed default config to $CONFIG_PATH"
	else
		DEFAULT_RC="$?"
		if [ "$DEFAULT_RC" = "2" ]; then
			core_operation_error "default_config_missing" "the default configuration template is missing" "install_files" "template=$DEFAULT_CONFIG_TEMPLATE"
			return 1
		fi
		if [ "$DEFAULT_RC" != "1" ]; then
			core_operation_error "default_config_failed" "failed to install the default configuration" "install_files" "template=$DEFAULT_CONFIG_TEMPLATE"
			return 1
		fi
	fi
	prepare_webui_stage "$CORE_TMP_DIR/webui-stage" "$UNPACK_DIR" || return 1
}

install_core_from_release() {
	local ACTION RELEASE_TARGET REQUEST_BUNDLE RUST_TARGET ASSET_NAME
	local RELEASE_FILE ARCHIVE_FILE UNPACK_DIR RELEASE_URL SELECT_RELEASE_RC SELECT_RELEASE_DETAIL
	local ACTUAL_SHA256 TAR_OUT TAR_DETAIL SERVICE_RESTART SERVICE_WAS_RUNNING
	local INIT SERVICE_OUT MSG CONFIG_CHECK_OK CONFIG_CHECK_OUTPUT WEBUI_INSTALLED
	ACTION="$1"
	RELEASE_TARGET="$2"
	REQUEST_BUNDLE="$3"
	load_settings
	require_download_transport || return 1

	case "$CORE_REPOSITORY" in
		*/*) ;;
		*)
			core_progress_log "error" "invalid core_repository: $CORE_REPOSITORY"
			json_error "invalid_core_repository" "core_repository must use owner/repo format"
			return 1
			;;
	esac

	core_progress_command "uname -m"
	if ! RUST_TARGET="$(detect_rust_target 2>/dev/null)"; then
		core_progress_log "error" "unsupported CPU architecture"
		json_error "unsupported_target" "current CPU architecture does not match a published OxiDNS Linux musl release"
		return 1
	fi
	core_progress_log "info" "target=$RUST_TARGET"
	# Not every target publishes every bundle; targets.json is the contract.
	if ! bundle_available_for_target "$REQUEST_BUNDLE" "$RUST_TARGET"; then
		core_progress_log "error" "bundle $REQUEST_BUNDLE is not published for $RUST_TARGET"
		json_detailed_error "bundle_unavailable_for_target" "the $REQUEST_BUNDLE bundle is not published for $RUST_TARGET" "select_bundle" "target=$RUST_TARGET bundle=$REQUEST_BUNDLE"
		return 1
	fi
	if ! ASSET_NAME="$(asset_name_for_bundle "$REQUEST_BUNDLE" "$RUST_TARGET")"; then
		core_progress_log "error" "unsupported bundle: $REQUEST_BUNDLE"
		json_error "unsupported_core_bundle" "core bundle must be one of full, standard, minimal"
		return 1
	fi
	core_progress_log "info" "repository=$CORE_REPOSITORY bundle=$REQUEST_BUNDLE asset=$ASSET_NAME webui_source=$WEBUI_SOURCE"

	CORE_TMP_DIR="$(mktemp -d "$TMP_ROOT/oxidns-core.XXXXXX")"
	RELEASE_FILE="$CORE_TMP_DIR/release.json"
	ARCHIVE_FILE="$CORE_TMP_DIR/$ASSET_NAME"
	UNPACK_DIR="$CORE_TMP_DIR/unpack"
	RELEASE_URL="$(release_api_url "$CORE_REPOSITORY" "$RELEASE_TARGET")"

	core_progress_log "info" "fetch release metadata: $RELEASE_URL"
	if ! download_file "$RELEASE_URL" "$RELEASE_FILE"; then
		core_operation_error "release_fetch_failed" "failed to fetch OxiDNS release metadata" "download_metadata" "repository=$CORE_REPOSITORY release=$RELEASE_TARGET url=$RELEASE_URL; ${DOWNLOAD_ERROR:-unknown download error}"
		return 1
	fi
	core_progress_command "jsonfilter release metadata for $ASSET_NAME"
	set +e
	select_release_asset "$RELEASE_FILE" "$ASSET_NAME"
	SELECT_RELEASE_RC="$?"
	set -e
	if [ "$SELECT_RELEASE_RC" -ne 0 ]; then
		if [ "$SELECT_RELEASE_RC" -eq 2 ]; then
			SELECT_RELEASE_DETAIL="jsonfilter is not installed or unavailable; wanted asset=$ASSET_NAME repository=$CORE_REPOSITORY release=$RELEASE_TARGET"
		else
			SELECT_RELEASE_DETAIL="wanted asset=$ASSET_NAME repository=$CORE_REPOSITORY release=$RELEASE_TARGET"
		fi
		core_operation_error "release_asset_not_found" "selected OxiDNS release does not contain the required archive" "select_release_asset" "$SELECT_RELEASE_DETAIL"
		return 1
	fi
	core_progress_log "success" "selected release=$SELECT_TAG asset=$SELECT_ASSET_NAME size=${SELECT_SIZE:-unknown}"
	if ! valid_sha256 "$SELECT_SHA256"; then
		core_operation_error "release_digest_missing" "selected OxiDNS release asset does not include a valid SHA256 digest" "verify_release_digest" "asset=$SELECT_ASSET_NAME digest=${SELECT_SHA256:-missing}"
		return 1
	fi
	core_progress_log "info" "download archive: $SELECT_URL"
	if ! download_file "$SELECT_URL" "$ARCHIVE_FILE"; then
		core_operation_error "core_download_failed" "failed to download OxiDNS core archive" "download_archive" "asset=$SELECT_ASSET_NAME url=$SELECT_URL; ${DOWNLOAD_ERROR:-unknown download error}"
		return 1
	fi

	core_progress_command "sha256sum $ARCHIVE_FILE"
	ACTUAL_SHA256="$(sha256_file "$ARCHIVE_FILE" || true)"
	if [ -z "$ACTUAL_SHA256" ] || [ "$ACTUAL_SHA256" != "$SELECT_SHA256" ]; then
		core_operation_error "core_checksum_failed" "OxiDNS core archive SHA256 does not match the release digest" "verify_checksum" "asset=$SELECT_ASSET_NAME expected=$SELECT_SHA256 actual=${ACTUAL_SHA256:-missing}"
		return 1
	fi
	core_progress_log "success" "checksum verified: $ACTUAL_SHA256"
	core_progress_command "tar -tzf $ARCHIVE_FILE"
	if ! validate_safe_archive "$ARCHIVE_FILE"; then
		core_operation_error "core_archive_unsafe" "OxiDNS core archive contains unsafe paths or links" "validate_archive" "asset=$SELECT_ASSET_NAME"
		return 1
	fi

	mkdir -p "$UNPACK_DIR"
	TAR_OUT="$(mktemp "$TMP_ROOT/oxidns-tar.XXXXXX")"
	core_progress_command "tar -xzf $ARCHIVE_FILE -C $UNPACK_DIR"
	if ! tar -xzf "$ARCHIVE_FILE" -C "$UNPACK_DIR" >"$TAR_OUT" 2>&1; then
		TAR_DETAIL="$(read_error_detail_file "$TAR_OUT" 2>/dev/null || true)"
		rm -f "$TAR_OUT"
		core_operation_error "core_unpack_failed" "failed to unpack OxiDNS core archive" "unpack_archive" "${TAR_DETAIL:-tar extraction failed}"
		return 1
	fi
	rm -f "$TAR_OUT"
	if [ ! -f "$UNPACK_DIR/oxidns" ]; then
		core_operation_error "core_archive_invalid" "OxiDNS core archive does not contain an oxidns binary" "install_files" "asset=$SELECT_ASSET_NAME"
		return 1
	fi
	core_progress_log "success" "archive unpacked"

	prepare_install_files "$UNPACK_DIR" || return 1

	SERVICE_RESTART="not_requested"
	SERVICE_WAS_RUNNING=0
	if service_running; then SERVICE_WAS_RUNNING=1; fi
	INIT="$(init_script)"
	if [ "$SERVICE_WAS_RUNNING" = "1" ] && [ -x "$INIT" ]; then
		core_progress_command "$INIT stop"
		SERVICE_OUT="$(mktemp "$TMP_ROOT/oxidns-service.XXXXXX")"
		if ! run_init_action "$INIT" stop >"$SERVICE_OUT" 2>&1; then
			MSG="$(read_error_detail_file "$SERVICE_OUT" 2>/dev/null || true)"
			rm -f "$SERVICE_OUT"
			core_operation_error "service_stop_failed" "core was not replaced because the service could not be stopped" "stop_service" "${MSG:-service stop failed}"
			return 1
		fi
		rm -f "$SERVICE_OUT"
	fi

	install_core_binary "$UNPACK_DIR/oxidns"
	WEBUI_INSTALLED=0
	if [ -n "$WEBUI_STAGED_DIR" ]; then
		install_webui_dir "$WEBUI_STAGED_DIR"
		WEBUI_INSTALLED=1
	fi
	if [ -f "$UNPACK_DIR/config.yaml" ]; then
		core_progress_command "copy config example to $WORKING_DIR/config.yaml.example"
		cp "$UNPACK_DIR/config.yaml" "$WORKING_DIR/config.yaml.example" 2>/dev/null || true
	fi

	CONFIG_CHECK_OK=0
	core_progress_command "$OXIDNS_BIN check -c $CONFIG_PATH -d $WORKING_DIR"
	if CONFIG_CHECK_OUTPUT="$(validate_config_file "$CONFIG_PATH" 2>&1)"; then
		CONFIG_CHECK_OK=1
		core_progress_log "success" "$CONFIG_CHECK_OUTPUT"
	else
		CONFIG_CHECK_OUTPUT="${CONFIG_CHECK_OUTPUT:-configuration check failed}"
		core_progress_log "error" "$CONFIG_CHECK_OUTPUT"
	fi
	if [ "$SERVICE_WAS_RUNNING" = "1" ] && [ -x "$INIT" ]; then
		SERVICE_OUT="$(mktemp "$TMP_ROOT/oxidns-service.XXXXXX")"
		core_progress_command "$INIT start"
		if "$INIT" start >"$SERVICE_OUT" 2>&1; then
			SERVICE_RESTART="requested"
			core_progress_log "success" "service restarted"
		else
			MSG="$(read_error_detail_file "$SERVICE_OUT" 2>/dev/null || true)"
			rm -f "$SERVICE_OUT"
			core_operation_error "service_restart_failed" "core installed, but service restart failed" "restart_service" "${MSG:-service restart failed}"
			return 1
		fi
		rm -f "$SERVICE_OUT"
	fi

	rm -rf "$CORE_TMP_DIR"
	core_progress_log "success" "core $ACTION completed: version=$SELECT_TAG bundle=$REQUEST_BUNDLE target=$RUST_TARGET"
	printf '{"ok":true,"action":'
	json_string "$ACTION"
	printf ',"version":'
	json_string "$SELECT_TAG"
	printf ',"bundle":'
	json_string "$REQUEST_BUNDLE"
	printf ',"target":'
	json_string "$RUST_TARGET"
	printf ',"asset":'
	json_string "$SELECT_ASSET_NAME"
	printf ',"binary_path":'
	json_string "$OXIDNS_BIN"
	printf ',"webui_installed":'
	json_bool "$WEBUI_INSTALLED"
	printf ',"webui_path":'
	json_string "$WEBUI_DIR"
	printf ',"service_restart":'
	json_string "$SERVICE_RESTART"
	printf ',"config_check":{"ok":'
	json_bool "$CONFIG_CHECK_OK"
	printf ',"message":'
	json_string "$CONFIG_CHECK_OUTPUT"
	printf '}}\n'
}

emit_core_install_locked() {
	load_settings
	core_progress_reset "install OxiDNS core"
	if [ -x "$OXIDNS_BIN" ]; then
		core_progress_log "error" "core already installed"
		json_error "core_already_installed" "OxiDNS core is already installed; use repair reinstall instead"
		return 1
	fi
	install_core_from_release install latest "$CORE_BUNDLE"
}

emit_core_install() {
	run_with_core_lock emit_core_install_locked
}

# Repair follows the settings: it reinstalls the current version with the
# configured bundle, which also settles a bundle mismatch and reapplies the
# configured WebUI source.
emit_core_reinstall_locked() {
	local BUILD_JSON CURRENT_VERSION
	load_settings
	core_progress_reset "repair reinstall OxiDNS core"
	BUILD_JSON="$(build_info_json)"
	CURRENT_VERSION="$(json_value_from_string version "$BUILD_JSON")"
	if [ ! -x "$OXIDNS_BIN" ] || [ -z "$CURRENT_VERSION" ]; then
		core_progress_log "error" "core is not installed or cannot report its version"
		json_error "core_not_installed" "OxiDNS core is not installed or cannot report its version"
		return 1
	fi
	core_progress_log "info" "current_version=$CURRENT_VERSION settings_bundle=$CORE_BUNDLE webui_source=$WEBUI_SOURCE"
	install_core_from_release reinstall "$(version_tag "$CURRENT_VERSION")" "$CORE_BUNDLE"
}

emit_core_reinstall() {
	run_with_core_lock emit_core_reinstall_locked
}
