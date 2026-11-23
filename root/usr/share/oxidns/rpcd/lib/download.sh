# rpcd library: download transports, error capture and progress reporting.
# Sourced by luci.oxidns; never executed directly.
# DOWNLOAD_ERROR / DOWNLOAD_RC are the cross-module download outputs; they are
# deliberately not declared local so callers can inspect them.
# Cross-module globals (the only allowed implicit contract):
#   load_settings: CONFIG_PATH WORKING_DIR SERVICE_NAME CORE_REPOSITORY CORE_BUNDLE LOG_SYSLOG DOWNLOAD_PROXY GITHUB_TOKEN
#   download:      DOWNLOAD_ERROR DOWNLOAD_RC
#   archive:       SELECT_TAG SELECT_ASSET_NAME SELECT_URL SELECT_SHA256 SELECT_SIZE
#   core ops:      CORE_TMP_DIR UPLOAD_PATH

read_error_detail_file() {
	local DETAIL_FILE
	DETAIL_FILE="$1"
	[ -r "$DETAIL_FILE" ] || return 0
	redact_stream "$DETAIL_FILE" | tail -c 1200
}

set_download_error_from_file() {
	local ERROR_FILE ERROR_RC ERROR_TOOL ERROR_DETAIL
	ERROR_FILE="$1"
	ERROR_RC="$2"
	ERROR_TOOL="$3"
	ERROR_DETAIL="$(read_error_detail_file "$ERROR_FILE" 2>/dev/null || true)"
	ERROR_DETAIL="$(printf '%s' "$ERROR_DETAIL" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
	[ -n "$ERROR_DETAIL" ] || ERROR_DETAIL="$ERROR_TOOL exited with code $ERROR_RC"
	DOWNLOAD_RC="$ERROR_RC"
	DOWNLOAD_ERROR="$ERROR_TOOL exited with code $ERROR_RC: $ERROR_DETAIL"
	rm -f "$ERROR_FILE"
}

run_download_command() {
	local DOWNLOAD_TOOL DOWNLOAD_DISPLAY DOWNLOAD_OUT DOWNLOAD_ERR_FILE DOWNLOAD_DONE_FILE
	local DOWNLOAD_RESTORE_ERREXIT DOWNLOAD_LAST_SIZE DOWNLOAD_MONITOR_PID DOWNLOAD_CMD_RC DOWNLOAD_SIZE
	DOWNLOAD_TOOL="$1"
	DOWNLOAD_DISPLAY="$2"
	DOWNLOAD_OUT="$3"
	shift 3
	DOWNLOAD_ERR_FILE="$(mktemp "$TMP_ROOT/oxidns-download.XXXXXX")"
	DOWNLOAD_DONE_FILE="$(mktemp "$TMP_ROOT/oxidns-download-done.XXXXXX")"
	rm -f "$DOWNLOAD_DONE_FILE"
	core_progress_command "$DOWNLOAD_DISPLAY"
	case "$-" in
		*e*) DOWNLOAD_RESTORE_ERREXIT=1 ;;
		*) DOWNLOAD_RESTORE_ERREXIT=0 ;;
	esac
	set +e
	DOWNLOAD_LAST_SIZE=""
	(
		while [ ! -f "$DOWNLOAD_DONE_FILE" ]; do
			if [ -f "$DOWNLOAD_OUT" ]; then
				DOWNLOAD_SIZE="$(file_size_bytes "$DOWNLOAD_OUT")"
				if [ "$DOWNLOAD_SIZE" != "$DOWNLOAD_LAST_SIZE" ]; then
					core_progress_log "progress" "$DOWNLOAD_TOOL downloaded $DOWNLOAD_SIZE bytes"
					DOWNLOAD_LAST_SIZE="$DOWNLOAD_SIZE"
				fi
			fi
			sleep 1
		done
	) &
	DOWNLOAD_MONITOR_PID="$!"
	"$@" >/dev/null 2>"$DOWNLOAD_ERR_FILE"
	DOWNLOAD_CMD_RC="$?"
	: > "$DOWNLOAD_DONE_FILE"
	wait "$DOWNLOAD_MONITOR_PID" 2>/dev/null || true
	rm -f "$DOWNLOAD_DONE_FILE"
	if [ "$DOWNLOAD_RESTORE_ERREXIT" = "1" ]; then
		set -e
	else
		set +e
	fi
	if [ "$DOWNLOAD_CMD_RC" -eq 0 ]; then
		rm -f "$DOWNLOAD_ERR_FILE"
		DOWNLOAD_ERROR=""
		DOWNLOAD_RC=0
		core_progress_log "success" "$DOWNLOAD_TOOL download complete: $(file_size_bytes "$DOWNLOAD_OUT") bytes"
		return 0
	fi
	set_download_error_from_file "$DOWNLOAD_ERR_FILE" "$DOWNLOAD_CMD_RC" "$DOWNLOAD_TOOL"
	core_progress_log "error" "$DOWNLOAD_ERROR"
	return "$DOWNLOAD_CMD_RC"
}

download_file() {
	local URL OUT
	URL="$1"
	OUT="$2"
	DOWNLOAD_ERROR=""
	DOWNLOAD_RC=""
	if command -v curl >/dev/null 2>&1; then
		if [ -n "$DOWNLOAD_PROXY" ]; then
			if [ -n "$GITHUB_TOKEN" ]; then
				run_download_command curl "curl -fsSL --proxy [configured] -H 'User-Agent: luci-app-oxidns' -H 'Authorization: Bearer [redacted]' -o $OUT $URL" "$OUT" curl -fsSL --proxy "$DOWNLOAD_PROXY" -H "User-Agent: luci-app-oxidns" -H "Authorization: Bearer $GITHUB_TOKEN" -o "$OUT" "$URL"
			else
				run_download_command curl "curl -fsSL --proxy [configured] -H 'User-Agent: luci-app-oxidns' -o $OUT $URL" "$OUT" curl -fsSL --proxy "$DOWNLOAD_PROXY" -H "User-Agent: luci-app-oxidns" -o "$OUT" "$URL"
			fi
		elif [ -n "$GITHUB_TOKEN" ]; then
			run_download_command curl "curl -fsSL -H 'User-Agent: luci-app-oxidns' -H 'Authorization: Bearer [redacted]' -o $OUT $URL" "$OUT" curl -fsSL -H "User-Agent: luci-app-oxidns" -H "Authorization: Bearer $GITHUB_TOKEN" -o "$OUT" "$URL"
		else
			run_download_command curl "curl -fsSL -H 'User-Agent: luci-app-oxidns' -o $OUT $URL" "$OUT" curl -fsSL -H "User-Agent: luci-app-oxidns" -o "$OUT" "$URL"
		fi
	elif command -v uclient-fetch >/dev/null 2>&1; then
		if [ -n "$GITHUB_TOKEN" ]; then
			run_download_command uclient-fetch "uclient-fetch -O $OUT --header='User-Agent: luci-app-oxidns' --header='Authorization: Bearer [redacted]' $URL" "$OUT" uclient-fetch -O "$OUT" --header="User-Agent: luci-app-oxidns" --header="Authorization: Bearer $GITHUB_TOKEN" "$URL"
		else
			run_download_command uclient-fetch "uclient-fetch -O $OUT --header='User-Agent: luci-app-oxidns' $URL" "$OUT" uclient-fetch -O "$OUT" --header="User-Agent: luci-app-oxidns" "$URL"
		fi
	elif command -v wget >/dev/null 2>&1; then
		if [ -n "$GITHUB_TOKEN" ]; then
			run_download_command wget "wget --header='User-Agent: luci-app-oxidns' --header='Authorization: Bearer [redacted]' -O $OUT $URL" "$OUT" wget --header="User-Agent: luci-app-oxidns" --header="Authorization: Bearer $GITHUB_TOKEN" -O "$OUT" "$URL"
		else
			run_download_command wget "wget --header='User-Agent: luci-app-oxidns' -O $OUT $URL" "$OUT" wget --header="User-Agent: luci-app-oxidns" -O "$OUT" "$URL"
		fi
	else
		DOWNLOAD_RC=127
		DOWNLOAD_ERROR="none of curl, uclient-fetch, or wget is installed"
		core_progress_log "error" "$DOWNLOAD_ERROR"
		return 1
	fi
}

require_download_transport() {
	if [ -n "$DOWNLOAD_PROXY" ] && ! command -v curl >/dev/null 2>&1; then
		core_progress_log "error" "download_proxy requires curl, but curl is not installed"
		json_detailed_error "download_proxy_requires_curl" "download_proxy is configured, but curl is not installed; install curl or clear download_proxy" "prepare_download" "download_proxy only works with curl on OpenWrt"
		return 1
	fi
	return 0
}
