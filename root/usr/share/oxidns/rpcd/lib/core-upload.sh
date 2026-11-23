# rpcd library: install the core from an uploaded archive or raw binary.
# Sourced by luci.oxidns; never executed directly.
# UPLOAD_PATH and CORE_TMP_DIR are cross-module globals and are deliberately
# not declared local. Binary/WebUI installation uses the shared helpers from
# core-install.sh so release and upload paths cannot drift apart.
# Cross-module globals (the only allowed implicit contract):
#   load_settings: CONFIG_PATH WORKING_DIR SERVICE_NAME CORE_REPOSITORY CORE_BUNDLE LOG_SYSLOG DOWNLOAD_PROXY GITHUB_TOKEN
#   download:      DOWNLOAD_ERROR DOWNLOAD_RC
#   archive:       SELECT_TAG SELECT_ASSET_NAME SELECT_URL SELECT_SHA256 SELECT_SIZE
#   core ops:      CORE_TMP_DIR UPLOAD_PATH

upload_core_error() {
	local ERROR_CODE ERROR_MESSAGE ERROR_STAGE ERROR_DETAIL
	ERROR_CODE="$1"
	ERROR_MESSAGE="$2"
	ERROR_STAGE="${3:-}"
	ERROR_DETAIL="${4:-}"
	rm -rf "${CORE_TMP_DIR:-}" 2>/dev/null || true
	[ -n "${UPLOAD_PATH:-}" ] && rm -f "$UPLOAD_PATH" 2>/dev/null || true
	core_progress_log "error" "$ERROR_CODE: $ERROR_MESSAGE"
	[ -n "$ERROR_STAGE" ] && core_progress_log "error" "stage=$ERROR_STAGE"
	[ -n "$ERROR_DETAIL" ] && core_progress_log "error" "$ERROR_DETAIL"
	json_detailed_error "$ERROR_CODE" "$ERROR_MESSAGE" "$ERROR_STAGE" "$ERROR_DETAIL"
	return 1
}

valid_upload_path() {
	case "$1" in
		/tmp/oxidns-core-upload-*) return 0 ;;
	esac
	return 1
}

validate_uploaded_binary() {
	local BIN MAGIC CHECK_BIN VALIDATE_RC
	BIN="$1"
	chmod 755 "$BIN"
	if command -v hexdump >/dev/null 2>&1; then
		MAGIC="$(dd if="$BIN" bs=4 count=1 2>/dev/null | hexdump -v -e '1/1 "%02x"')"
		[ "$MAGIC" = "7f454c46" ] || return 1
	elif command -v od >/dev/null 2>&1; then
		MAGIC="$(dd if="$BIN" bs=4 count=1 2>/dev/null | od -An -tx1 | tr -d ' \n')"
		[ "$MAGIC" = "7f454c46" ] || return 1
	fi
	CHECK_BIN="$(dirname "$OXIDNS_BIN")/.oxidns-upload-check.$$"
	mkdir -p "$(dirname "$OXIDNS_BIN")"
	cp "$BIN" "$CHECK_BIN" || return 1
	chmod 755 "$CHECK_BIN"
	set +e
	"$CHECK_BIN" build-info >/dev/null 2>&1
	VALIDATE_RC="$?"
	set -e
	rm -f "$CHECK_BIN"
	[ "$VALIDATE_RC" -eq 0 ]
}

install_uploaded_core_from_unpack() {
	local UPLOAD_KIND UNPACK_DIR HAS_WEBUI CONFIG_CHECK_OK CONFIG_CHECK_OUTPUT SERVICE_RESTART
	local CONFIG_TMP SERVICE_WAS_RUNNING INIT SERVICE_OUT MSG BUILD_JSON VERSION BUNDLE
	UPLOAD_KIND="$1"
	UNPACK_DIR="$2"
	HAS_WEBUI=0
	CONFIG_CHECK_OK=0
	CONFIG_CHECK_OUTPUT=""
	SERVICE_RESTART="not_requested"

	if [ ! -f "$UNPACK_DIR/oxidns" ]; then
		upload_core_error "uploaded_core_invalid" "uploaded archive does not contain an oxidns binary" "validate_uploaded_core" "expected file: oxidns"
		return 1
	fi
	core_progress_command "validate uploaded oxidns binary"
	if ! validate_uploaded_binary "$UNPACK_DIR/oxidns"; then
		upload_core_error "uploaded_core_invalid" "uploaded oxidns binary cannot report build-info" "validate_uploaded_core" "the uploaded binary either is not executable for this target or build-info failed"
		return 1
	fi
	core_progress_log "success" "uploaded binary passed validation"

	CONFIG_TMP=""
	if [ ! -e "$CONFIG_PATH" ] && [ -f "$UNPACK_DIR/config.yaml" ]; then
		CONFIG_TMP="$CORE_TMP_DIR/config.yaml.openwrt"
		core_progress_command "adapt uploaded config.yaml for OpenWrt defaults"
		if ! write_openwrt_default_config "$UNPACK_DIR/config.yaml" "$CONFIG_TMP"; then
			upload_core_error "default_config_unsupported" "uploaded config.yaml cannot be adapted for OpenWrt defaults" "install_files" "config=$UNPACK_DIR/config.yaml"
			return 1
		fi
	fi

	SERVICE_WAS_RUNNING=0
	if service_running; then SERVICE_WAS_RUNNING=1; fi
	INIT="$(init_script)"
	if [ "$SERVICE_WAS_RUNNING" = "1" ] && [ -x "$INIT" ]; then
		core_progress_command "$INIT stop"
		SERVICE_OUT="$(mktemp "$TMP_ROOT/oxidns-service.XXXXXX")"
		if ! run_init_action "$INIT" stop >"$SERVICE_OUT" 2>&1; then
			MSG="$(read_error_detail_file "$SERVICE_OUT" 2>/dev/null || true)"
			rm -f "$SERVICE_OUT"
			upload_core_error "service_stop_failed" "core was not replaced because the service could not be stopped" "stop_service" "${MSG:-service stop failed}"
			return 1
		fi
		rm -f "$SERVICE_OUT"
	fi

	install_core_binary "$UNPACK_DIR/oxidns"
	if [ -d "$UNPACK_DIR/webui" ]; then
		install_webui_dir "$UNPACK_DIR/webui"
		HAS_WEBUI=1
	fi

	if [ -n "$CONFIG_TMP" ]; then
		core_progress_command "install default config to $CONFIG_PATH"
		mkdir -p "$(dirname "$CONFIG_PATH")"
		mv "$CONFIG_TMP" "$CONFIG_PATH"
	elif [ -f "$UNPACK_DIR/config.yaml" ]; then
		core_progress_command "copy config example to $WORKING_DIR/config.yaml.example"
		cp "$UNPACK_DIR/config.yaml" "$WORKING_DIR/config.yaml.example" 2>/dev/null || true
	fi

	if [ -e "$CONFIG_PATH" ]; then
		core_progress_command "$OXIDNS_BIN check -c $CONFIG_PATH -d $WORKING_DIR"
		if CONFIG_CHECK_OUTPUT="$(validate_config_file "$CONFIG_PATH" 2>&1)"; then
			CONFIG_CHECK_OK=1
			core_progress_log "success" "$CONFIG_CHECK_OUTPUT"
		else
			CONFIG_CHECK_OUTPUT="${CONFIG_CHECK_OUTPUT:-configuration check failed}"
			core_progress_log "error" "$CONFIG_CHECK_OUTPUT"
		fi
	else
		CONFIG_CHECK_OUTPUT="configuration file is not installed"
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
			upload_core_error "service_restart_failed" "core installed, but service restart failed" "restart_service" "${MSG:-service restart failed}"
			return 1
		fi
		rm -f "$SERVICE_OUT"
	fi

	BUILD_JSON="$(build_info_json)"
	VERSION="$(json_value_from_string version "$BUILD_JSON")"
	BUNDLE="$(json_value_from_string bundle "$BUILD_JSON")"
	rm -f "$UPLOAD_PATH"
	rm -rf "$CORE_TMP_DIR"
	core_progress_log "success" "uploaded core installed: version=${VERSION:-unknown} bundle=${BUNDLE:-unknown}"
	printf '{"ok":true,"action":"upload_install","kind":'
	json_string "$UPLOAD_KIND"
	printf ',"version":'
	json_string "$VERSION"
	printf ',"bundle":'
	json_string "$BUNDLE"
	printf ',"binary_path":'
	json_string "$OXIDNS_BIN"
	printf ',"webui_installed":'
	json_bool "$HAS_WEBUI"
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

emit_core_upload_install_locked() {
	local INPUT UNPACK_DIR TAR_OUT TAR_DETAIL
	load_settings
	core_progress_reset "install uploaded OxiDNS core"
	INPUT="$(cat)"
	UPLOAD_PATH="$(input_value path "$INPUT")"
	core_progress_log "info" "uploaded_path=${UPLOAD_PATH:-missing}"

	if ! valid_upload_path "$UPLOAD_PATH" || [ ! -f "$UPLOAD_PATH" ]; then
		core_progress_log "error" "invalid upload path"
		json_detailed_error "invalid_upload_path" "uploaded file must be a readable /tmp/oxidns-core-upload-* file" "validate_uploaded_core" "path=${UPLOAD_PATH:-missing}"
		return 1
	fi

	CORE_TMP_DIR="$(mktemp -d "$TMP_ROOT/oxidns-core-upload.XXXXXX")"
	UNPACK_DIR="$CORE_TMP_DIR/unpack"
	mkdir -p "$UNPACK_DIR"

	core_progress_command "tar -tzf $UPLOAD_PATH"
	if tar -tzf "$UPLOAD_PATH" >/dev/null 2>&1; then
		if ! validate_safe_archive "$UPLOAD_PATH"; then
			upload_core_error "uploaded_archive_unsafe" "uploaded archive contains unsafe paths or links" "validate_archive" "archive=$UPLOAD_PATH"
			return 1
		fi
		TAR_OUT="$(mktemp "$TMP_ROOT/oxidns-upload-tar.XXXXXX")"
		core_progress_command "tar -xzf $UPLOAD_PATH -C $UNPACK_DIR"
		if ! tar -xzf "$UPLOAD_PATH" -C "$UNPACK_DIR" >"$TAR_OUT" 2>&1; then
			TAR_DETAIL="$(read_error_detail_file "$TAR_OUT" 2>/dev/null || true)"
			rm -f "$TAR_OUT"
			upload_core_error "uploaded_archive_unpack_failed" "failed to unpack uploaded OxiDNS archive" "unpack_archive" "${TAR_DETAIL:-tar extraction failed}"
			return 1
		fi
		rm -f "$TAR_OUT"
		install_uploaded_core_from_unpack "archive" "$UNPACK_DIR"
		return $?
	fi

	core_progress_command "cp $UPLOAD_PATH $UNPACK_DIR/oxidns"
	cp "$UPLOAD_PATH" "$UNPACK_DIR/oxidns"
	install_uploaded_core_from_unpack "binary" "$UNPACK_DIR"
}

emit_core_upload_install() {
	run_with_core_lock emit_core_upload_install_locked
}
