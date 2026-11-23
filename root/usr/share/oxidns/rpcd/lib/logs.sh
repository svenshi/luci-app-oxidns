# rpcd library: logread access and log line JSON emission.
# Sourced by luci.oxidns; never executed directly.
# Cross-module globals (the only allowed implicit contract):
#   load_settings: CONFIG_PATH WORKING_DIR SERVICE_NAME CORE_REPOSITORY CORE_BUNDLE LOG_SYSLOG DOWNLOAD_PROXY GITHUB_TOKEN
#   download:      DOWNLOAD_ERROR DOWNLOAD_RC
#   archive:       SELECT_TAG SELECT_ASSET_NAME SELECT_URL SELECT_SHA256 SELECT_SIZE
#   core ops:      CORE_TMP_DIR UPLOAD_PATH

emit_log_lines_json() {
	local SOURCE FILE SEP LINE
	SOURCE="$1"
	FILE="$2"
	printf '{"ok":true,"source":'
	json_string "$SOURCE"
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
	local LIMIT OUT_FILE SCAN_LIMIT
	LIMIT="$1"
	OUT_FILE="$2"
	SCAN_LIMIT="$((LIMIT * 4))"
	: > "$OUT_FILE"
	if ! command -v logread >/dev/null 2>&1; then
		return 1
	fi
	if [ "$SCAN_LIMIT" -lt 100 ]; then
		SCAN_LIMIT=100
	elif [ "$SCAN_LIMIT" -gt 2000 ]; then
		SCAN_LIMIT=2000
	fi

	logread -l "$SCAN_LIMIT" -e oxidns 2>/dev/null | awk '
		BEGIN {
			esc = sprintf("%c", 27);
			csi = esc "\\[[0-9;?]*[ -/]*[@-~]";
		}
		/oxidns\[[0-9]+\]:/ {
			gsub(csi, "");
			gsub(/\r/, "");
			sub(/^.* oxidns\[[0-9]+\]:[[:space:]]*/, "");
			print;
		}
	' | tail -n "$LIMIT" > "$OUT_FILE" || true
}

emit_logs_recent() {
	local INPUT LIMIT TMP_FILE
	INPUT="$(cat)"
	LIMIT="$(input_value limit "$INPUT")"
	[ -n "$LIMIT" ] || LIMIT=200
	case "$LIMIT" in
		*[!0-9]*|'') LIMIT=200 ;;
	esac
	TMP_FILE="$(mktemp "$TMP_ROOT/oxidns-logs.XXXXXX")"
	read_logread_logs "$LIMIT" "$TMP_FILE" || true
	emit_log_lines_json "logread" "$TMP_FILE"
	rm -f "$TMP_FILE"
}
