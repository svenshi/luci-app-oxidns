# rpcd library: install/reinstall the core from an official GitHub release.
# Sourced by luci.oxidns; never executed directly.
# CORE_TMP_DIR and the SELECT_* outputs are cross-module globals; they are
# deliberately not declared local.
# Cross-module globals (the only allowed implicit contract):
#   load_settings: CONFIG_PATH WORKING_DIR SERVICE_NAME CORE_REPOSITORY CORE_BUNDLE LOG_SYSLOG DOWNLOAD_PROXY GITHUB_TOKEN
#   download:      DOWNLOAD_ERROR DOWNLOAD_RC
#   archive:       SELECT_TAG SELECT_ASSET_NAME SELECT_URL SELECT_SHA256 SELECT_SIZE
#   core ops:      CORE_TMP_DIR UPLOAD_PATH

write_openwrt_default_config() {
	local SOURCE_FILE OUT_FILE DEFAULT_LISTEN
	SOURCE_FILE="$1"
	OUT_FILE="$2"
	DEFAULT_LISTEN="$(default_api_listen)"
	awk -v default_listen="$DEFAULT_LISTEN" '
		BEGIN {
			top = "";
			second = "";
			third = "";
			listen_done = 0;
			root_done = 0;
		}
		/^[^[:space:]#][^:]*:/ {
			top = $0;
			sub(/:.*/, "", top);
			second = "";
			third = "";
		}
		top == "api" && /^[[:space:]][[:space:]]http:[[:space:]]*$/ {
			second = "http";
			third = "";
			print;
			next;
		}
		top == "api" && second == "http" && /^[[:space:]][[:space:]][[:space:]][[:space:]]webui:[[:space:]]*$/ {
			third = "webui";
			print;
			next;
		}
		top == "api" && second == "http" && /^[[:space:]][[:space:]][[:space:]][[:space:]]listen:[[:space:]]*/ {
			print "    listen: \"" default_listen "\"";
			listen_done = 1;
			next;
		}
		top == "api" && second == "http" && third == "webui" && /^[[:space:]][[:space:]][[:space:]][[:space:]][[:space:]][[:space:]]root:[[:space:]]*/ {
			print "      root: \"/usr/share/oxidns/webui\"";
			root_done = 1;
			next;
		}
		{ print }
		END {
			if (!listen_done || !root_done)
				exit 42;
		}
	' "$SOURCE_FILE" > "$OUT_FILE"
}

core_install_error() {
	local ERROR_CODE ERROR_MESSAGE ERROR_STAGE ERROR_DETAIL
	ERROR_CODE="$1"
	ERROR_MESSAGE="$2"
	ERROR_STAGE="${3:-}"
	ERROR_DETAIL="${4:-}"
	rm -rf "${CORE_TMP_DIR:-}" 2>/dev/null || true
	core_progress_log "error" "$ERROR_CODE: $ERROR_MESSAGE"
	[ -n "$ERROR_STAGE" ] && core_progress_log "error" "stage=$ERROR_STAGE"
	[ -n "$ERROR_DETAIL" ] && core_progress_log "error" "$ERROR_DETAIL"
	json_detailed_error "$ERROR_CODE" "$ERROR_MESSAGE" "$ERROR_STAGE" "$ERROR_DETAIL"
	return 1
}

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

# Shared by release install and upload install. Caller checks for the source
# directory; this function swaps it into place atomically.
install_webui_dir() {
	local WEBUI_SRC WEBUI_TMP
	WEBUI_SRC="$1"
	core_progress_command "copy webui files to $WEBUI_DIR"
	WEBUI_TMP="$CORE_TMP_DIR/webui.new"
	rm -rf "$WEBUI_TMP"
	mkdir -p "$(dirname "$WEBUI_DIR")" "$WEBUI_TMP"
	cp -R "$WEBUI_SRC/." "$WEBUI_TMP/"
	rm -rf "$WEBUI_DIR"
	mv "$WEBUI_TMP" "$WEBUI_DIR"
}

install_core_from_release() {
	local ACTION RELEASE_TARGET REQUEST_BUNDLE RUST_TARGET ASSET_NAME
	local RELEASE_FILE ARCHIVE_FILE UNPACK_DIR RELEASE_URL SELECT_RELEASE_RC SELECT_RELEASE_DETAIL
	local ACTUAL_SHA256 TAR_OUT TAR_DETAIL CONFIG_TMP SERVICE_RESTART SERVICE_WAS_RUNNING
	local INIT SERVICE_OUT MSG CONFIG_CHECK_OK CONFIG_CHECK_OUTPUT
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
	if ! ASSET_NAME="$(asset_name_for_bundle "$REQUEST_BUNDLE" "$RUST_TARGET")"; then
		core_progress_log "error" "unsupported bundle: $REQUEST_BUNDLE"
		json_error "unsupported_core_bundle" "core bundle must be one of full, standard, minimal"
		return 1
	fi
	core_progress_log "info" "repository=$CORE_REPOSITORY bundle=$REQUEST_BUNDLE asset=$ASSET_NAME"

	CORE_TMP_DIR="$(mktemp -d "$TMP_ROOT/oxidns-core.XXXXXX")"
	RELEASE_FILE="$CORE_TMP_DIR/release.json"
	ARCHIVE_FILE="$CORE_TMP_DIR/$ASSET_NAME"
	UNPACK_DIR="$CORE_TMP_DIR/unpack"
	RELEASE_URL="$(release_api_url "$CORE_REPOSITORY" "$RELEASE_TARGET")"

	core_progress_log "info" "fetch release metadata: $RELEASE_URL"
	if ! download_file "$RELEASE_URL" "$RELEASE_FILE"; then
		core_install_error "release_fetch_failed" "failed to fetch OxiDNS release metadata" "download_metadata" "repository=$CORE_REPOSITORY release=$RELEASE_TARGET url=$RELEASE_URL; ${DOWNLOAD_ERROR:-unknown download error}"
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
		core_install_error "release_asset_not_found" "selected OxiDNS release does not contain the required archive" "select_release_asset" "$SELECT_RELEASE_DETAIL"
		return 1
	fi
	core_progress_log "success" "selected release=$SELECT_TAG asset=$SELECT_ASSET_NAME size=${SELECT_SIZE:-unknown}"
	if ! valid_sha256 "$SELECT_SHA256"; then
		core_install_error "release_digest_missing" "selected OxiDNS release asset does not include a valid SHA256 digest" "verify_release_digest" "asset=$SELECT_ASSET_NAME digest=${SELECT_SHA256:-missing}"
		return 1
	fi
	core_progress_log "info" "download archive: $SELECT_URL"
	if ! download_file "$SELECT_URL" "$ARCHIVE_FILE"; then
		core_install_error "core_download_failed" "failed to download OxiDNS core archive" "download_archive" "asset=$SELECT_ASSET_NAME url=$SELECT_URL; ${DOWNLOAD_ERROR:-unknown download error}"
		return 1
	fi

	core_progress_command "sha256sum $ARCHIVE_FILE"
	ACTUAL_SHA256="$(sha256_file "$ARCHIVE_FILE" || true)"
	if [ -z "$ACTUAL_SHA256" ] || [ "$ACTUAL_SHA256" != "$SELECT_SHA256" ]; then
		core_install_error "core_checksum_failed" "OxiDNS core archive SHA256 does not match the release digest" "verify_checksum" "asset=$SELECT_ASSET_NAME expected=$SELECT_SHA256 actual=${ACTUAL_SHA256:-missing}"
		return 1
	fi
	core_progress_log "success" "checksum verified: $ACTUAL_SHA256"
	core_progress_command "tar -tzf $ARCHIVE_FILE"
	if ! validate_safe_archive "$ARCHIVE_FILE"; then
		core_install_error "core_archive_unsafe" "OxiDNS core archive contains unsafe paths or links" "validate_archive" "asset=$SELECT_ASSET_NAME"
		return 1
	fi

	mkdir -p "$UNPACK_DIR"
	TAR_OUT="$(mktemp "$TMP_ROOT/oxidns-tar.XXXXXX")"
	core_progress_command "tar -xzf $ARCHIVE_FILE -C $UNPACK_DIR"
	if ! tar -xzf "$ARCHIVE_FILE" -C "$UNPACK_DIR" >"$TAR_OUT" 2>&1; then
		TAR_DETAIL="$(read_error_detail_file "$TAR_OUT" 2>/dev/null || true)"
		rm -f "$TAR_OUT"
		core_install_error "core_unpack_failed" "failed to unpack OxiDNS core archive" "unpack_archive" "${TAR_DETAIL:-tar extraction failed}"
		return 1
	fi
	rm -f "$TAR_OUT"
	if [ ! -f "$UNPACK_DIR/oxidns" ]; then
		core_install_error "core_archive_invalid" "OxiDNS core archive does not contain an oxidns binary" "install_files" "asset=$SELECT_ASSET_NAME"
		return 1
	fi
	core_progress_log "success" "archive unpacked"

	CONFIG_TMP=""
	if [ ! -e "$CONFIG_PATH" ]; then
		if [ ! -f "$UNPACK_DIR/config.yaml" ]; then
			core_install_error "core_archive_invalid" "OxiDNS core archive does not contain config.yaml" "install_files" "asset=$SELECT_ASSET_NAME"
			return 1
		fi
		CONFIG_TMP="$CORE_TMP_DIR/config.yaml.openwrt"
		core_progress_command "adapt config.yaml for OpenWrt defaults"
		if ! write_openwrt_default_config "$UNPACK_DIR/config.yaml" "$CONFIG_TMP"; then
			core_install_error "default_config_unsupported" "release config.yaml cannot be adapted for OpenWrt defaults" "install_files" "config=$UNPACK_DIR/config.yaml"
			return 1
		fi
	fi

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
			core_install_error "service_stop_failed" "core was not replaced because the service could not be stopped" "stop_service" "${MSG:-service stop failed}"
			return 1
		fi
		rm -f "$SERVICE_OUT"
	fi

	install_core_binary "$UNPACK_DIR/oxidns"
	if [ -d "$UNPACK_DIR/webui" ]; then
		install_webui_dir "$UNPACK_DIR/webui"
	fi

	if [ -n "$CONFIG_TMP" ]; then
		core_progress_command "install default config to $CONFIG_PATH"
		mkdir -p "$(dirname "$CONFIG_PATH")"
		mv "$CONFIG_TMP" "$CONFIG_PATH"
	elif [ -f "$UNPACK_DIR/config.yaml" ]; then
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
			core_install_error "service_restart_failed" "core installed, but service restart failed" "restart_service" "${MSG:-service restart failed}"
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

emit_core_reinstall_locked() {
	local BUILD_JSON CURRENT_VERSION CURRENT_BUNDLE
	load_settings
	core_progress_reset "repair reinstall OxiDNS core"
	BUILD_JSON="$(build_info_json)"
	CURRENT_VERSION="$(json_value_from_string version "$BUILD_JSON")"
	CURRENT_BUNDLE="$(json_value_from_string bundle "$BUILD_JSON")"
	if [ ! -x "$OXIDNS_BIN" ] || [ -z "$CURRENT_VERSION" ]; then
		core_progress_log "error" "core is not installed or cannot report its version"
		json_error "core_not_installed" "OxiDNS core is not installed or cannot report its version"
		return 1
	fi
	core_progress_log "info" "current_version=$CURRENT_VERSION current_bundle=${CURRENT_BUNDLE:-$CORE_BUNDLE}"
	[ -n "$CURRENT_BUNDLE" ] || CURRENT_BUNDLE="$CORE_BUNDLE"
	install_core_from_release reinstall "$(version_tag "$CURRENT_VERSION")" "$CURRENT_BUNDLE"
}

emit_core_reinstall() {
	run_with_core_lock emit_core_reinstall_locked
}
