# rpcd library: logread access and log line JSON emission.
# Sourced by luci.oxidns; never executed directly.
# Two syslog channels are exposed: "core" (oxidns[pid]:, the core's stdout
# forwarded by procd) and "app" (luci-app-oxidns, this LuCI backend itself).
# core_progress_log writes a separate temporary progress file and is not part
# of either channel; it is read through the core_progress RPC on the Core page.
# Cross-module globals (the only allowed implicit contract):
#   load_settings: CONFIG_PATH WORKING_DIR SERVICE_NAME CORE_REPOSITORY CORE_BUNDLE LOG_SYSLOG DOWNLOAD_PROXY GITHUB_TOKEN
#   download:      DOWNLOAD_ERROR DOWNLOAD_RC
#   archive:       SELECT_TAG SELECT_ASSET_NAME SELECT_URL SELECT_SHA256 SELECT_SIZE
#   core ops:      CORE_TMP_DIR UPLOAD_PATH

emit_log_lines_json() {
	local SOURCE FILE CHANNEL SEP LINE
	SOURCE="$1"
	FILE="$2"
	CHANNEL="${3:-}"
	printf '{"ok":true,"source":'
	json_string "$SOURCE"
	if [ -n "$CHANNEL" ]; then
		printf ',"component":'
		json_string "$CHANNEL"
	fi
	printf ',"lines":['
	SEP=""
	while IFS= read -r LINE; do
		printf '%s' "$SEP"
		json_string "$LINE"
		SEP=","
	done < "$FILE"
	printf ']}\n'
}

read_logread_logs() {
	local LIMIT OUT_FILE SCAN_LIMIT CHANNEL
	LIMIT="$1"
	OUT_FILE="$2"
	CHANNEL="${3:-core}"
	: > "$OUT_FILE"
	if ! command -v logread >/dev/null 2>&1; then
		return 1
	fi

	# App log entries are sparse; scan a wider window so they are not tail'd
	# away by core/progress chatter.
	SCAN_LIMIT="$((LIMIT * 4))"
	if [ "$CHANNEL" = "app" ]; then
		SCAN_LIMIT="$((LIMIT * 8))"
	fi
	if [ "$SCAN_LIMIT" -lt 100 ]; then
		SCAN_LIMIT=100
	elif [ "$CHANNEL" = "app" ]; then
		if [ "$SCAN_LIMIT" -gt 4000 ]; then
			SCAN_LIMIT=4000
		fi
	elif [ "$SCAN_LIMIT" -gt 2000 ]; then
		SCAN_LIMIT=2000
	fi

	# `logread -e oxidns` matches both tags (luci-app-oxidns contains
	# "oxidns"). The awk channel filter is what separates them. The core
	# pattern requires a preceding space so it cannot match the app tag.
	logread -l "$SCAN_LIMIT" -e oxidns 2>/dev/null | awk -v channel="$CHANNEL" '
		BEGIN {
			esc = sprintf("%c", 27);
			csi = esc "\\[[0-9;?]*[ -/]*[@-~]";
		}
		channel == "app" && /luci-app-oxidns(\[[0-9]+\])?:[[:space:]]*/ {
			line = $0;
			gsub(csi, "", line);
			gsub(/\r/, "", line);
			sub(/^.*luci-app-oxidns(\[[0-9]+\])?:[[:space:]]*/, "", line);
			print line;
		}
		channel != "app" && /[[:space:]]oxidns\[[0-9]+\]:/ {
			line = $0;
			gsub(csi, "", line);
			gsub(/\r/, "", line);
			sub(/^.*[[:space:]]oxidns\[[0-9]+\]:[[:space:]]*/, "", line);
			print line;
		}
	' | tail -n "$LIMIT" > "$OUT_FILE" || true
}

emit_logs_recent() {
	local INPUT LIMIT CHANNEL TMP_FILE
	INPUT="$(cat)"
	LIMIT="$(input_value limit "$INPUT")"
	CHANNEL="$(input_value channel "$INPUT")"
	[ -n "$LIMIT" ] || LIMIT=200
	case "$LIMIT" in
		*[!0-9]*|'') LIMIT=200 ;;
	esac
	case "$CHANNEL" in
		core|app) ;;
		*) CHANNEL=core ;;
	esac
	TMP_FILE="$(mktemp "$TMP_ROOT/oxidns-logs.XXXXXX")"
	read_logread_logs "$LIMIT" "$TMP_FILE" "$CHANNEL" || true
	emit_log_lines_json "logread" "$TMP_FILE" "$CHANNEL"
	rm -f "$TMP_FILE"
}
