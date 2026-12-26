#!/bin/sh
# Render the effective runtime config at /var/oxidns/config.yaml by applying
# UCI oxidns.override options to the base config with yq.
#
# Usage: render-runtime-config.sh [base-config] [override-json]
#   $1  base config path (default: uci oxidns.main.config_path or /etc/oxidns/config.yaml)
#   $2  override JSON document with .log / .api (default: build from UCI oxidns.override)
# Environment:
#   RUNTIME_CONFIG_PATH  output path (default /var/oxidns/config.yaml)

set -eu

DEFAULT_BASE="/etc/oxidns/config.yaml"
RUNTIME_DIR="/var/oxidns"
RUNTIME_PATH="${RUNTIME_CONFIG_PATH:-$RUNTIME_DIR/config.yaml}"
RUNTIME_OUT_DIR="$(dirname "$RUNTIME_PATH")"

command -v yq >/dev/null 2>&1 || {
	printf 'required command not found: yq\n' >&2
	exit 1
}

BASE_FILE="${1:-}"
if [ -z "$BASE_FILE" ]; then
	command -v uci >/dev/null 2>&1 || {
		printf 'required command not found: uci\n' >&2
		exit 1
	}
	BASE_FILE="$(uci -q get oxidns.main.config_path 2>/dev/null || true)"
	[ -n "$BASE_FILE" ] || BASE_FILE="$DEFAULT_BASE"
fi
[ -r "$BASE_FILE" ] || {
	printf 'base config not found or not readable: %s\n' "$BASE_FILE" >&2
	exit 1
}

mkdir -p "$RUNTIME_OUT_DIR"
TMP_FILE="$(mktemp "$RUNTIME_OUT_DIR/.oxidns-config.XXXXXX")"
cleanup() {
	rm -f "$TMP_FILE"
}
trap cleanup EXIT HUP INT TERM
cp "$BASE_FILE" "$TMP_FILE"

OVERRIDE_FILE="${2:-}"
if [ -z "$OVERRIDE_FILE" ]; then
	if ! uci -q get oxidns.override >/dev/null 2>&1; then
		mv "$TMP_FILE" "$RUNTIME_PATH"
		exit 0
	fi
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

	V_WORKER_THREADS="$V_WORKER_THREADS" \
	V_LOG_LEVEL="$V_LOG_LEVEL" V_LOG_FILE="$V_LOG_FILE" \
	V_ROT_TYPE="$V_ROT_TYPE" V_ROT_MAX="$V_ROT_MAX" \
	V_LISTEN="$V_LISTEN" V_SSL_CERT="$V_SSL_CERT" V_SSL_KEY="$V_SSL_KEY" \
	V_SSL_CA="$V_SSL_CA" V_SSL_REQUIRE="$V_SSL_REQUIRE" \
	V_AUTH_USER="$V_AUTH_USER" V_AUTH_PASS="$V_AUTH_PASS" \
	V_CORS="$V_CORS" V_WEBUI_ROOT="$V_WEBUI_ROOT" V_WEBUI_INDEX="$V_WEBUI_INDEX" \
		yq -i '
			del(.log, .api)
			| (if strenv(V_WORKER_THREADS) == "" then .
				else .runtime.worker_threads = (strenv(V_WORKER_THREADS) | tonumber)
				end)
			| .log.level = strenv(V_LOG_LEVEL)
			| (if strenv(V_LOG_FILE) == "" then . else .log.file = strenv(V_LOG_FILE) end)
			| (if strenv(V_ROT_TYPE) == "" or strenv(V_ROT_TYPE) == "never" then .
				else .log.rotation.type = strenv(V_ROT_TYPE)
					| (if strenv(V_ROT_MAX) == "" then . else .log.rotation.max_files = (strenv(V_ROT_MAX) | tonumber) end)
				end)
			| (if strenv(V_LISTEN) == "" then .
				else .api.http.listen = strenv(V_LISTEN)
					| (if (strenv(V_SSL_CERT) == "" and strenv(V_SSL_KEY) == "" and strenv(V_SSL_CA) == "" and strenv(V_SSL_REQUIRE) != "1") then .
						else
							(if strenv(V_SSL_CERT) == "" then . else .api.http.ssl.cert = strenv(V_SSL_CERT) end)
							| (if strenv(V_SSL_KEY) == "" then . else .api.http.ssl.key = strenv(V_SSL_KEY) end)
							| (if strenv(V_SSL_CA) == "" then . else .api.http.ssl.client_ca = strenv(V_SSL_CA) end)
							| (if strenv(V_SSL_REQUIRE) == "1" then .api.http.ssl.require_client_cert = true else . end)
						end)
					| (if strenv(V_AUTH_USER) == "" then .
						else .api.http.auth.type = "basic"
							| .api.http.auth.username = strenv(V_AUTH_USER)
							| (if strenv(V_AUTH_PASS) == "" then . else .api.http.auth.password = strenv(V_AUTH_PASS) end)
						end)
					| (if strenv(V_CORS) == "" then .
						else .api.http.cors.allowed_origins = (
							strenv(V_CORS) | split(",")
							| map(sub("^[[:space:]]+"; "") | sub("[[:space:]]+$"; ""))
							| map(select(. != ""))
						)
						end)
					| (if (strenv(V_WEBUI_ROOT) == "" and strenv(V_WEBUI_INDEX) == "") then .
						else
							(if strenv(V_WEBUI_ROOT) == "" then . else .api.http.webui.root = strenv(V_WEBUI_ROOT) end)
							| (if strenv(V_WEBUI_INDEX) == "" then . else .api.http.webui.index = strenv(V_WEBUI_INDEX) end)
						end)
				end)
		' "$TMP_FILE"
	else
		OVERRIDE_FILE_PATH="$OVERRIDE_FILE" \
			yq -i '
				(load(strenv(OVERRIDE_FILE_PATH))) as $override |
				del(.log, .api)
				| .log = ($override.log)
				| .api = ($override.api)
				| (if ($override.runtime.worker_threads // null) == null then . else .runtime.worker_threads = $override.runtime.worker_threads end)
			' "$TMP_FILE"
fi

mv "$TMP_FILE" "$RUNTIME_PATH"
