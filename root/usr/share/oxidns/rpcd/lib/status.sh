# rpcd library: runtime status and LAN address discovery.
# Sourced by luci.oxidns; never executed directly.
# Cross-module globals (the only allowed implicit contract):
#   load_settings: CONFIG_PATH WORKING_DIR SERVICE_NAME CORE_REPOSITORY CORE_BUNDLE LOG_SYSLOG DOWNLOAD_PROXY GITHUB_TOKEN
#   download:      DOWNLOAD_ERROR DOWNLOAD_RC
#   archive:       SELECT_TAG SELECT_ASSET_NAME SELECT_URL SELECT_SHA256 SELECT_SIZE
#   core ops:      CORE_TMP_DIR UPLOAD_PATH

valid_ipv4() {
	printf '%s' "$1" | awk -F. '
		NF != 4 { exit 1 }
		{
			for (i = 1; i <= 4; i++) {
				if ($i !~ /^[0-9]+$/ || $i < 0 || $i > 255)
					exit 1;
			}
		}
	'
}

lan_ipv4_from_uci() {
	local LAN_IP
	command -v uci >/dev/null 2>&1 || return 1
	LAN_IP="$(uci -q get network.lan.ipaddr 2>/dev/null || true)"
	if valid_ipv4 "$LAN_IP"; then
		printf '%s' "$LAN_IP"
		return 0
	fi
	return 1
}

lan_ipv4_from_interface() {
	local IFACE
	IFACE="${1:-br-lan}"
	command -v ip >/dev/null 2>&1 || return 1
	ip -4 addr show dev "$IFACE" 2>/dev/null | awk '
		/ inet / {
			addr = $2;
			sub(/\/.*/, "", addr);
			print addr;
			exit;
		}
	'
}

default_api_listen() {
	local LAN_IP
	LAN_IP="$(lan_ipv4_from_uci 2>/dev/null || true)"
	if [ -z "$LAN_IP" ]; then
		LAN_IP="$(lan_ipv4_from_interface br-lan 2>/dev/null || true)"
	fi
	if ! valid_ipv4 "$LAN_IP"; then
		LAN_IP="0.0.0.0"
	fi
	printf '%s:9199' "$LAN_IP"
}

build_info_json() {
	if [ -x "$OXIDNS_BIN" ]; then
		"$OXIDNS_BIN" build-info 2>/dev/null || true
	fi
}

emit_status() {
	local ENABLED RUNNING CORE_INSTALLED WEBUI_INSTALLED WEBUI_LOCAL_ONLY WEBUI_WILDCARD
	local BUILD_JSON CORE_VERSION CORE_BUNDLE_VALUE CORE_TARGET WEBUI_URL WEBUI_LISTEN WEBUI_HOST
	load_settings
	ENABLED=0
	RUNNING=0
	CORE_INSTALLED=0
	WEBUI_INSTALLED=0
	WEBUI_LOCAL_ONLY=0
	WEBUI_WILDCARD=0
	BUILD_JSON="$(build_info_json)"
	CORE_VERSION="$(json_value_from_string version "$BUILD_JSON")"
	CORE_BUNDLE_VALUE="$(json_value_from_string bundle "$BUILD_JSON")"
	CORE_TARGET="$(detect_rust_target 2>/dev/null || printf unknown)"
	WEBUI_URL="$(webui_url_from_config 2>/dev/null || true)"
	WEBUI_LISTEN="$(config_api_listen 2>/dev/null || true)"
	WEBUI_HOST="$(listen_host_from_config 2>/dev/null || true)"

	if [ -x "$OXIDNS_BIN" ]; then CORE_INSTALLED=1; fi
	if [ -d "$WEBUI_DIR" ]; then WEBUI_INSTALLED=1; fi
	if is_loopback_host "$WEBUI_HOST"; then WEBUI_LOCAL_ONLY=1; fi
	if is_wildcard_host "$WEBUI_HOST"; then WEBUI_WILDCARD=1; fi
	if service_enabled; then ENABLED=1; fi
	if service_running; then RUNNING=1; fi

	printf '{'
	printf '"ok":true,'
	printf '"backend":"rpcd",'
	printf '"core":{"installed":'
	json_bool "$CORE_INSTALLED"
	printf ',"version":'
	json_string "$CORE_VERSION"
	printf ',"bundle":'
	json_string "$CORE_BUNDLE_VALUE"
	printf ',"target":'
	json_string "$CORE_TARGET"
	printf ',"binary_path":'
	json_string "$OXIDNS_BIN"
	printf '}'
	printf ',"service":'
	json_string "$SERVICE_NAME"
	printf ',"config_path":'
	json_string "$CONFIG_PATH"
	printf ',"runtime_config_path":'
	json_string "$RUNTIME_CONFIG_PATH"
	printf ',"working_dir":'
	json_string "$WORKING_DIR"
	printf ',"service_status":{"running":'
	json_bool "$RUNNING"
	printf ',"enabled":'
	json_bool "$ENABLED"
	printf ',"init_script":'
	json_string "$(init_script)"
	printf '}'
	printf ',"webui":{"installed":'
	json_bool "$WEBUI_INSTALLED"
	printf ',"url":'
	json_string "$WEBUI_URL"
	printf ',"listen":'
	json_string "$WEBUI_LISTEN"
	printf ',"local_only":'
	json_bool "$WEBUI_LOCAL_ONLY"
	printf ',"wildcard":'
	json_bool "$WEBUI_WILDCARD"
	printf ',"path":'
	json_string "$WEBUI_DIR"
	printf '}'
	printf ',"build":'
	if printf '%s' "$BUILD_JSON" | grep -q '^{'; then
		printf '%s' "$BUILD_JSON"
	else
		printf 'null'
	fi
	printf '}\n'
}
