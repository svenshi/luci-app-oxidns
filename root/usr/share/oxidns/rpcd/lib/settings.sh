# rpcd library: UCI-backed settings read/write. Sourced by luci.oxidns; never executed directly.
# Cross-module globals (the only allowed implicit contract):
#   load_settings: CONFIG_PATH WORKING_DIR SERVICE_NAME CORE_REPOSITORY CORE_BUNDLE LOG_SYSLOG DOWNLOAD_PROXY GITHUB_TOKEN
#   download:      DOWNLOAD_ERROR DOWNLOAD_RC
#   archive:       SELECT_TAG SELECT_ASSET_NAME SELECT_URL SELECT_SHA256 SELECT_SIZE
#   core ops:      CORE_TMP_DIR UPLOAD_PATH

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
	CONFIG_PATH="$(uci_get config_path "$DEFAULT_CONFIG_PATH")"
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

emit_settings_read() {
	local TOKEN_SET PROXY_SET
	load_settings
	TOKEN_SET=0
	PROXY_SET=0
	if [ -n "$GITHUB_TOKEN" ]; then TOKEN_SET=1; fi
	if [ -n "$DOWNLOAD_PROXY" ]; then PROXY_SET=1; fi
	printf '{'
	printf '"ok":true,'
	json_field_string core_repository "$CORE_REPOSITORY"
	printf ','
	json_field_string core_bundle "$CORE_BUNDLE"
	printf ','
	json_field_string config_path "$CONFIG_PATH"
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
	printf '}\n'
}

emit_settings_save() {
	local INPUT REPOSITORY_VALUE BUNDLE_VALUE CONFIG_VALUE WORKING_VALUE PROXY_VALUE
	local LOG_SYSLOG_VALUE CLEAR_PROXY CLEAR_TOKEN NEW_TOKEN
	INPUT="$(cat)"
	if ! command -v uci >/dev/null 2>&1; then
		json_error "uci_unavailable" "uci command not found"
		return 1
	fi
	load_settings

	if ! REPOSITORY_VALUE="$(settings_value core_repository "$INPUT")" ||
		! BUNDLE_VALUE="$(settings_value core_bundle "$INPUT")" ||
		! CONFIG_VALUE="$(settings_value config_path "$INPUT")" ||
		! WORKING_VALUE="$(settings_value working_dir "$INPUT")" ||
		! PROXY_VALUE="$(settings_value download_proxy "$INPUT")"; then
		json_error "invalid_settings" "settings values must be single-line strings"
		return 1
	fi

	[ -n "$REPOSITORY_VALUE" ] || REPOSITORY_VALUE="$DEFAULT_CORE_REPOSITORY"
	[ -n "$BUNDLE_VALUE" ] || BUNDLE_VALUE="$DEFAULT_CORE_BUNDLE"
	[ -n "$CONFIG_VALUE" ] || CONFIG_VALUE="$DEFAULT_CONFIG_PATH"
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
	if ! valid_config_path_setting "$CONFIG_VALUE"; then
		json_error "invalid_config_path" "config_path must be an absolute OxiDNS-related file path"
		return 1
	fi
	if ! valid_working_dir_setting "$WORKING_VALUE"; then
		json_error "invalid_working_dir" "working_dir must be an absolute OxiDNS-related directory path"
		return 1
	fi

	uci -q set oxidns.main=settings
	uci -q set "oxidns.main.core_repository=$REPOSITORY_VALUE"
	uci -q set "oxidns.main.core_bundle=$BUNDLE_VALUE"
	uci -q set "oxidns.main.config_path=$CONFIG_VALUE"
	uci -q set "oxidns.main.working_dir=$WORKING_VALUE"
	uci -q set "oxidns.main.log_syslog=$LOG_SYSLOG_VALUE"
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

	if uci -q commit oxidns; then
		emit_settings_read
	else
		json_error "settings_save_failed" "failed to commit oxidns settings"
		return 1
	fi
}
