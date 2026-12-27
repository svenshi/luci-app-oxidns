#!/bin/sh
# Render the effective runtime config: the base configuration merged with the
# UCI oxidns.override options and oxidns.main.webui_enabled, using yq.
#
# Usage: render-runtime-config.sh [base-config]
#   $1  base config path (default: /etc/oxidns/config.yaml)
# An override option that is unset inherits the base value unchanged, so an
# empty override section renders a plain copy of the base.
# Environment:
#   RUNTIME_CONFIG_PATH  output path (default /var/oxidns/config.yaml)
#   RUNTIME_META_PATH    key=value metadata output (default <config>.meta)
#
# uci get reflects uncommitted changes: callers may stage override options
# with uci set, render a preview through this script, then commit or revert.

set -eu

DEFAULT_BASE="/etc/oxidns/config.yaml"
RUNTIME_DIR="/var/oxidns"
RUNTIME_PATH="${RUNTIME_CONFIG_PATH:-$RUNTIME_DIR/config.yaml}"
RUNTIME_META="${RUNTIME_META_PATH:-$RUNTIME_PATH.meta}"
RUNTIME_OUT_DIR="$(dirname "$RUNTIME_PATH")"

command -v yq >/dev/null 2>&1 || {
	printf 'required command not found: yq\n' >&2
	exit 1
}
command -v uci >/dev/null 2>&1 || {
	printf 'required command not found: uci\n' >&2
	exit 1
}

BASE_FILE="${1:-$DEFAULT_BASE}"
[ -r "$BASE_FILE" ] || {
	printf 'base config not found or not readable: %s\n' "$BASE_FILE" >&2
	exit 1
}

uci_get_override() {
	uci -q get "oxidns.override.$1" 2>/dev/null || true
}

V_WORKER_THREADS="$(uci_get_override runtime_worker_threads)"
V_LOG_LEVEL="$(uci_get_override log_level)"
V_LOG_FILE="$(uci_get_override log_file)"
V_ROT_TYPE="$(uci_get_override log_rotation_type)"
V_ROT_MAX="$(uci_get_override log_rotation_max_files)"
V_LISTEN="$(uci_get_override api_http_listen)"
V_SSL_CERT="$(uci_get_override api_http_ssl_cert)"
V_SSL_KEY="$(uci_get_override api_http_ssl_key)"
V_SSL_CA="$(uci_get_override api_http_ssl_client_ca)"
V_SSL_REQUIRE="$(uci_get_override api_http_ssl_require_client_cert)"
V_AUTH_USER="$(uci_get_override api_http_auth_username)"
V_AUTH_PASS="$(uci_get_override api_http_auth_password)"
V_CORS="$(uci_get_override api_http_cors_allowed_origins)"
V_WEBUI_ROOT="$(uci_get_override api_http_webui_root)"
V_WEBUI_INDEX="$(uci_get_override api_http_webui_index)"

V_WEBUI_DISABLED=0
case "$(uci -q get oxidns.main.webui_enabled 2>/dev/null || true)" in
	0|off|false|no)
		V_WEBUI_DISABLED=1
		;;
esac

mkdir -p "$RUNTIME_OUT_DIR"
TMP_FILE="$(mktemp "$RUNTIME_OUT_DIR/.oxidns-config.XXXXXX")"
TMP_META="$(mktemp "$RUNTIME_OUT_DIR/.oxidns-config-meta.XXXXXX")"
cleanup() {
	rm -f "$TMP_FILE" "$TMP_META"
}
trap cleanup EXIT
trap 'cleanup; exit 1' HUP INT TERM
cp "$BASE_FILE" "$TMP_FILE"

# A single yq pass applies every override that is set. The yq release shipped
# on OpenWrt 23.05/24.10 (4.45.1) has no conditional expression, so the shell
# composes only the assignments that are needed instead of guarding each one.
# api.http also accepts a listen-address string instead of a map; when an api
# key is overridden, expand it first so the keys can be merged.
API_EXPR=""
if [ -n "$V_LISTEN$V_SSL_CERT$V_SSL_KEY$V_SSL_CA$V_SSL_REQUIRE$V_AUTH_USER$V_CORS$V_WEBUI_ROOT$V_WEBUI_INDEX" ] || [ "$V_WEBUI_DISABLED" = "1" ]; then
	API_EXPR="$API_EXPR | .api.http = ((.api.http | select(tag == \"!!str\") | { \"listen\": . }) // .api.http)"
fi
[ -z "$V_LISTEN" ] || API_EXPR="$API_EXPR | .api.http.listen = strenv(V_LISTEN)"
[ -z "$V_SSL_CERT" ] || API_EXPR="$API_EXPR | .api.http.ssl.cert = strenv(V_SSL_CERT)"
[ -z "$V_SSL_KEY" ] || API_EXPR="$API_EXPR | .api.http.ssl.key = strenv(V_SSL_KEY)"
[ -z "$V_SSL_CA" ] || API_EXPR="$API_EXPR | .api.http.ssl.client_ca = strenv(V_SSL_CA)"
[ -z "$V_SSL_REQUIRE" ] || API_EXPR="$API_EXPR | .api.http.ssl.require_client_cert = (strenv(V_SSL_REQUIRE) == \"true\")"
if [ -n "$V_AUTH_USER" ]; then
	API_EXPR="$API_EXPR | .api.http.auth.type = \"basic\" | .api.http.auth.username = strenv(V_AUTH_USER)"
	[ -z "$V_AUTH_PASS" ] || API_EXPR="$API_EXPR | .api.http.auth.password = strenv(V_AUTH_PASS)"
fi
[ -z "$V_CORS" ] || API_EXPR="$API_EXPR | .api.http.cors.allowed_origins = (strenv(V_CORS) | split(\",\") | map(sub(\"^[[:space:]]+\"; \"\") | sub(\"[[:space:]]+$\"; \"\")) | map(select(. != \"\")))"
[ -z "$V_WEBUI_ROOT" ] || API_EXPR="$API_EXPR | .api.http.webui.root = strenv(V_WEBUI_ROOT)"
[ -z "$V_WEBUI_INDEX" ] || API_EXPR="$API_EXPR | .api.http.webui.index = strenv(V_WEBUI_INDEX)"
[ "$V_WEBUI_DISABLED" = "0" ] || API_EXPR="$API_EXPR | del(.api.http.webui)"

EXPR="."
[ -z "$V_WORKER_THREADS" ] || EXPR="$EXPR | .runtime.worker_threads = (strenv(V_WORKER_THREADS) | tonumber)"
[ -z "$V_LOG_LEVEL" ] || EXPR="$EXPR | .log.level = strenv(V_LOG_LEVEL)"
[ -z "$V_LOG_FILE" ] || EXPR="$EXPR | .log.file = strenv(V_LOG_FILE)"
if [ "$V_ROT_TYPE" = "never" ]; then
	# "never" takes no max_files; do not inherit one from the base.
	EXPR="$EXPR | .log.rotation.type = \"never\" | del(.log.rotation.max_files)"
elif [ -n "$V_ROT_TYPE" ]; then
	EXPR="$EXPR | .log.rotation.type = strenv(V_ROT_TYPE)"
	[ -z "$V_ROT_MAX" ] || EXPR="$EXPR | .log.rotation.max_files = (strenv(V_ROT_MAX) | tonumber)"
elif [ -n "$V_ROT_MAX" ]; then
	EXPR="$EXPR | .log.rotation.max_files = (strenv(V_ROT_MAX) | tonumber)"
fi
EXPR="$EXPR$API_EXPR"

V_WORKER_THREADS="$V_WORKER_THREADS" V_LOG_LEVEL="$V_LOG_LEVEL" V_LOG_FILE="$V_LOG_FILE" \
V_ROT_TYPE="$V_ROT_TYPE" V_ROT_MAX="$V_ROT_MAX" V_LISTEN="$V_LISTEN" \
V_SSL_CERT="$V_SSL_CERT" V_SSL_KEY="$V_SSL_KEY" V_SSL_CA="$V_SSL_CA" \
V_SSL_REQUIRE="$V_SSL_REQUIRE" V_AUTH_USER="$V_AUTH_USER" V_AUTH_PASS="$V_AUTH_PASS" \
V_CORS="$V_CORS" V_WEBUI_ROOT="$V_WEBUI_ROOT" V_WEBUI_INDEX="$V_WEBUI_INDEX" \
	yq -i "$EXPR" "$TMP_FILE"

# Metadata for status and the init script: no YAML parsing on hot paths.
# api.http may still be a listen-address string when no api key is overridden.
yq -r '"api_listen=" + ((.api.http | select(tag == "!!str")) // .api.http.listen // ""), "webui_root=" + (.api.http.webui.root // "")' "$TMP_FILE" > "$TMP_META"

mv "$TMP_FILE" "$RUNTIME_PATH"
mv "$TMP_META" "$RUNTIME_META"
