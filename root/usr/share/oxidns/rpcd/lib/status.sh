# rpcd library: runtime status.
# Sourced by luci.oxidns; never executed directly. The cross-module state
# every lib may use is declared once, in the entry file.

build_info_json() {
	if [ -x "$OXIDNS_BIN" ]; then
		"$OXIDNS_BIN" build-info 2>/dev/null || true
	fi
}

# Number of override options present in oxidns.override (staged ones count,
# uci show includes uncommitted changes).
override_option_count() {
	local COUNT
	COUNT=0
	if command -v uci >/dev/null 2>&1; then
		COUNT="$(uci -q show oxidns.override 2>/dev/null | grep -c '^oxidns\.override\.[A-Za-z0-9_]*=' || true)"
		case "$COUNT" in
			''|*[!0-9]*) COUNT=0 ;;
		esac
	fi
	printf '%s' "$COUNT"
}

# True when the installed core is one of the official bundles and differs
# from the bundle selected in settings, so a repair reinstall would change it.
# A custom build (uploaded) is never reported as a mismatch.
bundle_is_mismatched() {
	local INSTALLED="$1"
	local WANTED="$2"
	case "$INSTALLED" in
		full|standard|minimal) ;;
		*) return 1 ;;
	esac
	[ "$INSTALLED" != "$WANTED" ]
}

emit_status() {
	local ENABLED RUNNING CORE_INSTALLED WEBUI_INSTALLED WEBUI_LOCAL_ONLY WEBUI_WILDCARD
	local BUILD_JSON CORE_VERSION CORE_BUNDLE_VALUE CORE_TARGET WEBUI_URL WEBUI_LISTEN WEBUI_HOST
	local BUNDLE_MISMATCH OVERRIDE_COUNT WEBUI_CUSTOM_URL_SET
	load_settings
	ENABLED=0
	RUNNING=0
	CORE_INSTALLED=0
	WEBUI_INSTALLED=0
	WEBUI_LOCAL_ONLY=0
	WEBUI_WILDCARD=0
	BUNDLE_MISMATCH=0
	WEBUI_CUSTOM_URL_SET=0
	BUILD_JSON="$(build_info_json)"
	CORE_VERSION="$(json_value_from_string version "$BUILD_JSON")"
	CORE_BUNDLE_VALUE="$(json_value_from_string bundle "$BUILD_JSON")"
	CORE_TARGET="$(detect_rust_target 2>/dev/null || printf unknown)"
	# The last rendered runtime config decides where the WebUI is served.
	WEBUI_LISTEN="$(runtime_meta_value api_listen)"
	WEBUI_HOST="$(listen_host "$WEBUI_LISTEN" 2>/dev/null || true)"
	WEBUI_URL="$(webui_url_for_listen "$WEBUI_LISTEN" 2>/dev/null || true)"

	if [ -x "$OXIDNS_BIN" ]; then CORE_INSTALLED=1; fi
	if [ -d "$WEBUI_DIR" ]; then WEBUI_INSTALLED=1; fi
	if is_loopback_host "$WEBUI_HOST"; then WEBUI_LOCAL_ONLY=1; fi
	if is_wildcard_host "$WEBUI_HOST"; then WEBUI_WILDCARD=1; fi
	if bundle_is_mismatched "$CORE_BUNDLE_VALUE" "$CORE_BUNDLE"; then BUNDLE_MISMATCH=1; fi
	if [ -n "$WEBUI_CUSTOM_URL" ]; then WEBUI_CUSTOM_URL_SET=1; fi
	OVERRIDE_COUNT="$(override_option_count)"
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
	printf ',"bundle_mismatch":'
	json_bool "$BUNDLE_MISMATCH"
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
	printf ',"override_count":%s' "$OVERRIDE_COUNT"
	printf ',"service_status":{"running":'
	json_bool "$RUNNING"
	printf ',"enabled":'
	json_bool "$ENABLED"
	printf ',"init_script":'
	json_string "$(init_script)"
	printf '}'
	printf ',"webui":{"installed":'
	json_bool "$WEBUI_INSTALLED"
	printf ',"enabled":'
	json_bool "$WEBUI_ENABLED"
	printf ',"source":'
	json_string "$WEBUI_SOURCE"
	printf ',"custom_url_set":'
	json_bool "$WEBUI_CUSTOM_URL_SET"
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
