# rpcd library: read-only YAML/config extraction helpers.
# Sourced by luci.oxidns; never executed directly.
# Cross-module globals (the only allowed implicit contract):
#   load_settings: CONFIG_PATH WORKING_DIR CORE_REPOSITORY CORE_BUNDLE LOG_SYSLOG DOWNLOAD_PROXY GITHUB_TOKEN
#   download:      DOWNLOAD_ERROR DOWNLOAD_RC
#   archive:       SELECT_TAG SELECT_ASSET_NAME SELECT_URL SELECT_SHA256 SELECT_SIZE
#   core ops:      CORE_TMP_DIR UPLOAD_PATH

yaml_scalar_clean() {
	sed 's/^[[:space:]]*//; s/[[:space:]]*$//; s/^"//; s/"$//; s/^'\''//; s/'\''$//'
}

config_api_listen() {
	[ -r "$CONFIG_PATH" ] || return 1
	awk '
		/^[^[:space:]#][^:]*:/ {
			top = $0;
			sub(/:.*/, "", top);
			second = "";
		}
		top == "api" && /^[[:space:]]+http:[[:space:]]*[^[:space:]#]/ {
			sub(/^[[:space:]]+http:[[:space:]]*/, "", $0);
			print $0;
			exit;
		}
		top == "api" && /^[[:space:]]+http:[[:space:]]*$/ {
			second = "http";
			next;
		}
		top == "api" && second == "http" && /^[[:space:]]+listen:[[:space:]]*/ {
			sub(/^[[:space:]]+listen:[[:space:]]*/, "", $0);
			print $0;
			exit;
		}
	' "$CONFIG_PATH" | yaml_scalar_clean
}

webui_url_from_config() {
	local LISTEN HOST PORT
	LISTEN="$(config_api_listen || true)"
	[ -n "$LISTEN" ] || return 1
	LISTEN="${LISTEN#http://}"
	LISTEN="${LISTEN#https://}"
	case "$LISTEN" in
		*:*) ;;
		*) return 1 ;;
	esac
	HOST="${LISTEN%:*}"
	PORT="${LISTEN##*:}"
	case "$HOST" in
		''|'0.0.0.0'|'::'|'[::]')
			HOST="127.0.0.1"
			;;
	esac
	[ -n "$PORT" ] || return 1
	printf 'http://%s:%s/' "$HOST" "$PORT"
}

listen_host_from_config() {
	local LISTEN
	LISTEN="$(config_api_listen || true)"
	[ -n "$LISTEN" ] || return 1
	LISTEN="${LISTEN#http://}"
	LISTEN="${LISTEN#https://}"
	case "$LISTEN" in
		*:*) ;;
		*) return 1 ;;
	esac
	printf '%s' "${LISTEN%:*}"
}

is_loopback_host() {
	case "$1" in
		localhost|127.*|'::1'|'[::1]')
			return 0
			;;
	esac
	return 1
}

is_wildcard_host() {
	case "$1" in
		''|'0.0.0.0'|'::'|'[::]')
			return 0
			;;
	esac
	return 1
}
