# rpcd library: UCI-backed settings read/write.
# Sourced by luci.oxidns; never executed directly. The cross-module state
# every lib may use is declared once, in the entry file.
#
# Settings live in oxidns.main. The base config path is fixed and not a
# setting; the WebUI toggle (webui_enabled) only changes the runtime config,
# and webui_source selects where WebUI files come from: "official" (shipped
# inside the core archive) or "custom" (downloaded from webui_url).

uci_get() {
	local KEY DEFAULT
	KEY="$1"
	DEFAULT="$2"
	if command -v uci >/dev/null 2>&1; then
		uci -q get "$UCI_PACKAGE.$UCI_SECTION.$KEY" 2>/dev/null || printf '%s' "$DEFAULT"
	else
		printf '%s' "$DEFAULT"
	fi
}

load_settings() {
	SERVICE_NAME="$DEFAULT_SERVICE_NAME"
	WORKING_DIR="$(uci_get working_dir "$DEFAULT_WORKING_DIR")"
	CORE_REPOSITORY="$(uci_get core_repository "$DEFAULT_CORE_REPOSITORY")"
	CORE_BUNDLE="$(uci_get core_bundle "$DEFAULT_CORE_BUNDLE")"
	LOG_SYSLOG="$(uci_get log_syslog 1)"
	case "$LOG_SYSLOG" in
		0|off|false|no) LOG_SYSLOG=0 ;;
		*) LOG_SYSLOG=1 ;;
	esac
	DOWNLOAD_PROXY="$(uci_get download_proxy '')"
	GITHUB_TOKEN="$(uci_get github_token '')"
	WEBUI_ENABLED=1
	case "$(uci_get webui_enabled 1)" in
		0|off|false|no) WEBUI_ENABLED=0 ;;
	esac
	WEBUI_SOURCE="$(uci_get webui_source "$DEFAULT_WEBUI_SOURCE")"
	case "$WEBUI_SOURCE" in
		custom) WEBUI_SOURCE=custom ;;
		*) WEBUI_SOURCE="$DEFAULT_WEBUI_SOURCE" ;;
	esac
	WEBUI_CUSTOM_URL="$(uci_get webui_url '')"
}

settings_value() {
	local KEY INPUT VALUE
	KEY="$1"
	INPUT="$2"
	VALUE="$(input_value "$KEY" "$INPUT")"
	if ! safe_single_line_value "$VALUE"; then
		return 1
	fi
	printf '%s' "$VALUE"
}

# Custom WebUI download address: an http(s) URL without whitespace or control
# characters and at most 2048 bytes.
valid_webui_url() {
	local URL
	URL="$1"
	case "$URL" in
		http://*|https://*) ;;
		*) return 1 ;;
	esac
	[ "${#URL}" -le 2048 ] || return 1
	if printf '%s' "$URL" | grep -q '[[:space:][:cntrl:]]'; then
		return 1
	fi
	return 0
}

# The settings fields shared by settings_read and the settings_save reply.
# Prints everything after the opening brace.
emit_settings_fields() {
	local TOKEN_SET PROXY_SET INSTALLED_BUNDLE BUILD_JSON RUST_TARGET BUNDLE_MISMATCH
	TOKEN_SET=0
	PROXY_SET=0
	BUNDLE_MISMATCH=0
	if [ -n "$GITHUB_TOKEN" ]; then TOKEN_SET=1; fi
	if [ -n "$DOWNLOAD_PROXY" ]; then PROXY_SET=1; fi
	INSTALLED_BUNDLE="$(json_value_from_string bundle "$(build_info_json)")"
	if bundle_is_mismatched "$INSTALLED_BUNDLE" "$CORE_BUNDLE"; then BUNDLE_MISMATCH=1; fi
	RUST_TARGET="$(detect_rust_target 2>/dev/null || true)"
	printf '"ok":true,'
	json_field_string core_repository "$CORE_REPOSITORY"
	printf ','
	json_field_string core_bundle "$CORE_BUNDLE"
	printf ','
	json_field_string working_dir "$WORKING_DIR"
	printf ',"log_syslog":'
	json_bool "$LOG_SYSLOG"
	printf ','
	json_field_string download_proxy "$DOWNLOAD_PROXY"
	printf ','
	json_field_string github_token ''
	printf ',"download_proxy_set":'
	json_bool "$PROXY_SET"
	printf ',"github_token_set":'
	json_bool "$TOKEN_SET"
	printf ',"webui_enabled":'
	json_bool "$WEBUI_ENABLED"
	printf ','
	json_field_string webui_source "$WEBUI_SOURCE"
	printf ','
	json_field_string webui_url "$WEBUI_CUSTOM_URL"
	printf ',"installed_bundle":'
	json_string "$INSTALLED_BUNDLE"
	printf ',"bundle_mismatch":'
	json_bool "$BUNDLE_MISMATCH"
	printf ',"available_bundles":'
	if [ -n "$RUST_TARGET" ]; then
		# Word splitting is intended: one array element per bundle name.
		json_string_array $(bundles_for_rust_target "$RUST_TARGET")
	else
		json_string_array full standard minimal
	fi
}

emit_settings_read() {
	load_settings
	printf '{'
	emit_settings_fields
	printf '}\n'
}

emit_settings_save() {
	local INPUT REPOSITORY_VALUE BUNDLE_VALUE WORKING_VALUE PROXY_VALUE URL_VALUE RUST_TARGET
	local LOG_SYSLOG_VALUE CLEAR_PROXY CLEAR_TOKEN NEW_TOKEN WEBUI_ENABLED_VALUE WEBUI_SOURCE_VALUE
	local RESTART RESTART_STATUS MESSAGE
	INPUT="$(cat)"
	if ! command -v uci >/dev/null 2>&1; then
		json_error "uci_unavailable" "uci command not found"
		return 1
	fi
	load_settings

	if ! REPOSITORY_VALUE="$(settings_value core_repository "$INPUT")" ||
		! BUNDLE_VALUE="$(settings_value core_bundle "$INPUT")" ||
		! WORKING_VALUE="$(settings_value working_dir "$INPUT")" ||
		! PROXY_VALUE="$(settings_value download_proxy "$INPUT")" ||
		! URL_VALUE="$(settings_value webui_url "$INPUT")"; then
		json_error "invalid_settings" "settings values must be single-line strings"
		return 1
	fi

	# A field the page did not send keeps its stored value, like log_syslog and
	# the WebUI options below; an empty value means the default. Resetting the
	# working directory here would send the next install to the default one.
	if ! input_has_key core_repository "$INPUT"; then REPOSITORY_VALUE="$CORE_REPOSITORY"; fi
	if ! input_has_key core_bundle "$INPUT"; then BUNDLE_VALUE="$CORE_BUNDLE"; fi
	if ! input_has_key working_dir "$INPUT"; then WORKING_VALUE="$WORKING_DIR"; fi
	[ -n "$REPOSITORY_VALUE" ] || REPOSITORY_VALUE="$DEFAULT_CORE_REPOSITORY"
	[ -n "$BUNDLE_VALUE" ] || BUNDLE_VALUE="$DEFAULT_CORE_BUNDLE"
	[ -n "$WORKING_VALUE" ] || WORKING_VALUE="$DEFAULT_WORKING_DIR"
	LOG_SYSLOG_VALUE="$LOG_SYSLOG"
	if input_has_key log_syslog "$INPUT"; then
		LOG_SYSLOG_VALUE="$(input_value log_syslog "$INPUT")"
		case "$LOG_SYSLOG_VALUE" in
			0|1) ;;
			*)
				json_error "invalid_log_syslog" "log_syslog must be 0 or 1"
				return 1
				;;
		esac
	fi
	WEBUI_ENABLED_VALUE="$WEBUI_ENABLED"
	if input_has_key webui_enabled "$INPUT"; then
		WEBUI_ENABLED_VALUE="$(input_bool webui_enabled "$INPUT")"
	fi
	WEBUI_SOURCE_VALUE="$WEBUI_SOURCE"
	if input_has_key webui_source "$INPUT"; then
		WEBUI_SOURCE_VALUE="$(input_value webui_source "$INPUT")"
	fi
	RESTART="$(input_value restart "$INPUT")"

	case "$REPOSITORY_VALUE" in
		*/*) ;;
		*)
			json_error "invalid_core_repository" "core_repository must use owner/repo format"
			return 1
			;;
	esac
	if printf '%s' "$REPOSITORY_VALUE" | grep -q '[^A-Za-z0-9_.\/-]'; then
		json_error "invalid_core_repository" "core_repository contains unsupported characters"
		return 1
	fi

	case "$BUNDLE_VALUE" in
		full|standard|minimal) ;;
		*)
			json_error "invalid_core_bundle" "core_bundle must be one of full, standard, minimal"
			return 1
			;;
	esac
	# The minimal bundle is built without the API and WebUI.
	if [ "$WEBUI_ENABLED_VALUE" = "1" ] && [ "$BUNDLE_VALUE" = "minimal" ]; then
		json_error "invalid_webui_bundle" "the minimal bundle has no WebUI; disable the WebUI or choose the full or standard bundle"
		return 1
	fi
	# Only x86_64 and aarch64 releases carry every bundle; the contract file
	# says which ones exist for this device.
	RUST_TARGET="$(detect_rust_target 2>/dev/null || true)"
	if [ -n "$RUST_TARGET" ] && ! bundle_available_for_target "$BUNDLE_VALUE" "$RUST_TARGET"; then
		json_error "bundle_unavailable_for_target" "the $BUNDLE_VALUE bundle is not published for $RUST_TARGET"
		return 1
	fi
	if ! valid_working_dir_setting "$WORKING_VALUE"; then
		json_error "invalid_working_dir" "working_dir must be an absolute OxiDNS-related directory path"
		return 1
	fi

	case "$WEBUI_SOURCE_VALUE" in
		official|custom) ;;
		*)
			json_error "invalid_webui_source" "webui_source must be official or custom"
			return 1
			;;
	esac
	if [ "$WEBUI_ENABLED_VALUE" = "1" ] && [ "$WEBUI_SOURCE_VALUE" = "custom" ]; then
		if ! valid_webui_url "$URL_VALUE"; then
			json_error "invalid_webui_url" "a custom WebUI source requires an http(s) download address without whitespace"
			return 1
		fi
	elif [ -z "$URL_VALUE" ]; then
		# Keep a stored address when the page did not send one.
		URL_VALUE="$WEBUI_CUSTOM_URL"
	fi
	if [ -n "$URL_VALUE" ] && ! valid_webui_url "$URL_VALUE"; then
		json_error "invalid_webui_url" "the WebUI download address must be an http(s) URL without whitespace"
		return 1
	fi

	uci -q set oxidns.main=settings
	uci -q set "oxidns.main.core_repository=$REPOSITORY_VALUE"
	uci -q set "oxidns.main.core_bundle=$BUNDLE_VALUE"
	uci -q set "oxidns.main.working_dir=$WORKING_VALUE"
	uci -q set "oxidns.main.log_syslog=$LOG_SYSLOG_VALUE"
	uci -q set "oxidns.main.webui_enabled=$WEBUI_ENABLED_VALUE"
	uci -q set "oxidns.main.webui_source=$WEBUI_SOURCE_VALUE"
	if [ -n "$URL_VALUE" ]; then
		uci -q set "oxidns.main.webui_url=$URL_VALUE"
	else
		uci -q delete oxidns.main.webui_url >/dev/null 2>&1 || true
	fi
	# Retired options; the config path is fixed now.
	uci -q delete oxidns.main.config_path >/dev/null 2>&1 || true
	uci -q delete oxidns.main.api_base_url >/dev/null 2>&1 || true
	uci -q delete oxidns.main.install_mode >/dev/null 2>&1 || true
	uci -q delete oxidns.main.service_name >/dev/null 2>&1 || true
	uci -q delete oxidns.main.package_feed_url >/dev/null 2>&1 || true
	uci -q delete oxidns.main.manifest_url >/dev/null 2>&1 || true

	CLEAR_PROXY="$(input_bool clear_download_proxy "$INPUT")"
	if [ "$CLEAR_PROXY" = "1" ]; then
		uci -q delete oxidns.main.download_proxy >/dev/null 2>&1 || true
	elif [ -n "$PROXY_VALUE" ]; then
		uci -q set "oxidns.main.download_proxy=$PROXY_VALUE"
	elif [ -z "$DOWNLOAD_PROXY" ]; then
		uci -q delete oxidns.main.download_proxy >/dev/null 2>&1 || true
	fi

	NEW_TOKEN="$(input_value github_token "$INPUT")"
	CLEAR_TOKEN="$(input_bool clear_github_token "$INPUT")"
	if [ "$CLEAR_TOKEN" = "1" ]; then
		uci -q delete oxidns.main.github_token >/dev/null 2>&1 || true
	elif [ -n "$NEW_TOKEN" ]; then
		if ! safe_single_line_value "$NEW_TOKEN"; then
			json_error "invalid_token" "github_token must be a single-line value"
			return 1
		fi
		uci -q set oxidns.main.github_token="$NEW_TOKEN"
	fi

	if ! uci -q commit oxidns; then
		json_error "settings_save_failed" "failed to commit oxidns settings"
		return 1
	fi
	# The runtime config is rendered when the service starts, so settings that
	# change it only take effect after a restart.
	MESSAGE="settings saved"
	load_settings
	if ! restart_service_after_save "$RESTART" settings; then
		return 1
	fi
	if [ "$RESTART_STATUS" = "requested" ]; then
		MESSAGE="settings saved and service restarted"
	fi
	printf '{'
	emit_settings_fields
	printf ',"restart":'
	json_string "$RESTART_STATUS"
	printf ',"message":'
	json_string "$MESSAGE"
	printf '}\n'
}
