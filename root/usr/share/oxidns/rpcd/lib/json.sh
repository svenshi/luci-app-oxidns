# rpcd library: JSON construction and input parsing. Sourced by luci.oxidns; never executed directly.
# Cross-module globals (the only allowed implicit contract):
#   load_settings: CONFIG_PATH WORKING_DIR CORE_REPOSITORY CORE_BUNDLE LOG_SYSLOG DOWNLOAD_PROXY GITHUB_TOKEN
#   download:      DOWNLOAD_ERROR DOWNLOAD_RC
#   archive:       SELECT_TAG SELECT_ASSET_NAME SELECT_URL SELECT_SHA256 SELECT_SIZE
#   core ops:      CORE_TMP_DIR UPLOAD_PATH

json_escape_stream() {
	awk 'BEGIN { ORS = "" }
	{
		if (NR > 1)
			printf "\\n";
		for (i = 1; i <= length($0); i++) {
			c = substr($0, i, 1);
			if (c == "\\")
				printf "\\\\";
			else if (c == "\"")
				printf "\\\"";
			else if (c == "\t")
				printf "\\t";
			else if (c == "\r")
				printf "\\r";
			else
				printf "%s", c;
		}
	}'
}

json_string() {
	printf '"'
	printf '%s' "$1" | json_escape_stream
	printf '"'
}

json_file_string() {
	printf '"'
	if [ -r "$1" ]; then
		json_escape_stream < "$1"
	fi
	printf '"'
}

json_bool() {
	if [ "${1:-0}" = "1" ]; then
		printf 'true'
	else
		printf 'false'
	fi
}

json_error() {
	printf '{'
	printf '"ok":false,'
	printf '"code":'
	json_string "$1"
	printf ',"message":'
	json_string "$2"
	printf '}\n'
}

json_detailed_error() {
	local CODE MESSAGE STAGE DETAIL
	CODE="$1"
	MESSAGE="$2"
	STAGE="${3:-}"
	DETAIL="${4:-}"

	printf '{'
	printf '"ok":false,'
	printf '"code":'
	json_string "$CODE"
	printf ',"message":'
	json_string "$MESSAGE"
	if [ -n "$STAGE" ]; then
		printf ',"stage":'
		json_string "$STAGE"
	fi
	if [ -n "$DETAIL" ]; then
		printf ',"detail":'
		json_string "$DETAIL"
	fi
	printf '}\n'
}

json_value_from_string() {
	local KEY JSON
	KEY="$1"
	JSON="$2"
	if command -v jsonfilter >/dev/null 2>&1; then
		printf '%s' "$JSON" | jsonfilter -e "@.$KEY" 2>/dev/null || true
	else
		printf '%s' "$JSON" | sed -n "s/.*\"$KEY\"[[:space:]]*:[[:space:]]*\"\\([^\"]*\\)\".*/\\1/p" | sed -n '1p'
	fi
}

safe_single_line_value() {
	printf '%s' "$1" | awk '
		BEGIN { ok = 1; cr = sprintf("%c", 13) }
		NR > 1 { ok = 0 }
		index($0, cr) { ok = 0 }
		END { exit ok ? 0 : 1 }
	'
}

json_field_string() {
	local NAME VALUE
	NAME="$1"
	VALUE="$2"
	printf '"%s":' "$NAME"
	json_string "$VALUE"
}

input_value() {
	local KEY INPUT
	KEY="$1"
	INPUT="$2"
	if command -v jsonfilter >/dev/null 2>&1; then
		printf '%s' "$INPUT" | jsonfilter -e "@.$KEY" 2>/dev/null || true
	else
		printf '%s' "$INPUT" | sed -n "s/.*\"$KEY\"[[:space:]]*:[[:space:]]*\"\\([^\"]*\\)\".*/\\1/p"
	fi
}

input_has_key() {
	local KEY INPUT
	KEY="$1"
	INPUT="$2"
	printf '%s' "$INPUT" | grep -q "\"$KEY\"[[:space:]]*:"
}

input_bool() {
	local KEY INPUT VALUE
	KEY="$1"
	INPUT="$2"
	VALUE="$(input_value "$KEY" "$INPUT")"
	case "$VALUE" in
		1|true|TRUE|yes|YES|on|ON)
			printf '1'
			;;
		*)
			printf '0'
			;;
	esac
}
