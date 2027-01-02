# rpcd library: runtime metadata helpers for status and page links.
# Sourced by luci.oxidns; never executed directly. The cross-module state
# every lib may use is declared once, in the entry file.
#
# render-runtime-config.sh writes two key=value lines (api_listen,
# webui_root) next to the runtime config. Status and the init script read
# that file instead of parsing YAML on every poll.

# Prints the value of NAME from the runtime metadata, or nothing when the
# file or the line does not exist.
runtime_meta_value() {
	local NAME
	NAME="$1"
	[ -r "$RUNTIME_META_PATH" ] || return 0
	sed -n "s/^$NAME=//p" "$RUNTIME_META_PATH" | sed -n '1p'
}

# Host part of an api.http.listen value such as "0.0.0.0:9199" or "[::]:9199".
listen_host() {
	local LISTEN
	LISTEN="$1"
	LISTEN="${LISTEN#http://}"
	LISTEN="${LISTEN#https://}"
	case "$LISTEN" in
		*:*) printf '%s' "${LISTEN%:*}" ;;
		*) return 1 ;;
	esac
}

# Browser address of the WebUI served by the API listener. Wildcard and empty
# hosts are reached through the router itself.
webui_url_for_listen() {
	local LISTEN HOST PORT
	LISTEN="$1"
	HOST="$(listen_host "$LISTEN")" || return 1
	PORT="${LISTEN##*:}"
	case "$HOST" in
		''|'0.0.0.0'|'::'|'[::]')
			HOST="127.0.0.1"
			;;
	esac
	[ -n "$PORT" ] || return 1
	printf 'http://%s:%s/' "$HOST" "$PORT"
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
