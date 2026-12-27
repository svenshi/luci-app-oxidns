# rpcd library: progress log and core-operation lock management.
# Sourced by luci.oxidns; never executed directly. TMP_ROOT and the
# cross-module state are declared in the entry file; CORE_* below are
# module-private.

CORE_PROGRESS_DIR="$TMP_ROOT/luci-oxidns"
CORE_PROGRESS_LOG="$CORE_PROGRESS_DIR/core-progress.log"
CORE_LOCK_DIR="$CORE_PROGRESS_DIR/core-operation.lock"
CORE_LOCK_HELD=0

prepare_core_progress_dir() {
	if [ -L "$CORE_PROGRESS_DIR" ] || { [ -e "$CORE_PROGRESS_DIR" ] && [ ! -d "$CORE_PROGRESS_DIR" ]; }; then
		return 1
	fi
	if [ ! -d "$CORE_PROGRESS_DIR" ]; then
		mkdir "$CORE_PROGRESS_DIR" 2>/dev/null || return 1
	fi
	if command -v chown >/dev/null 2>&1; then
		chown 0:0 "$CORE_PROGRESS_DIR" 2>/dev/null || true
	fi
	chmod 700 "$CORE_PROGRESS_DIR" 2>/dev/null || true
	return 0
}

prepare_core_progress_file() {
	local RESET_FILE
	RESET_FILE="${1:-0}"
	prepare_core_progress_dir || return 1
	if [ -L "$CORE_PROGRESS_LOG" ] || { [ -e "$CORE_PROGRESS_LOG" ] && [ ! -f "$CORE_PROGRESS_LOG" ]; }; then
		rm -f "$CORE_PROGRESS_LOG" 2>/dev/null || return 1
	fi
	if [ "$RESET_FILE" = "1" ] || [ ! -e "$CORE_PROGRESS_LOG" ]; then
		: > "$CORE_PROGRESS_LOG" 2>/dev/null || return 1
	fi
	[ ! -L "$CORE_PROGRESS_LOG" ] || return 1
	if command -v chown >/dev/null 2>&1; then
		chown 0:0 "$CORE_PROGRESS_LOG" 2>/dev/null || true
	fi
	chmod 600 "$CORE_PROGRESS_LOG" 2>/dev/null || true
	return 0
}

progress_timestamp() {
	date '+%H:%M:%S' 2>/dev/null || printf '--:--:--'
}

core_progress_log() {
	local PROGRESS_KIND PROGRESS_MESSAGE PROGRESS_TEXT
	PROGRESS_KIND="$1"
	PROGRESS_MESSAGE="$2"
	PROGRESS_TEXT="$(printf '%s' "$PROGRESS_MESSAGE" | redact_stream)"
	[ -n "$PROGRESS_TEXT" ] || PROGRESS_TEXT="-"
	prepare_core_progress_file 0 || return 0
	printf '[%s] %s %s\n' "$(progress_timestamp)" "$PROGRESS_KIND" "$PROGRESS_TEXT" >> "$CORE_PROGRESS_LOG" 2>/dev/null || true
}

core_progress_command() {
	core_progress_log "command" "+ $1"
}

core_progress_reset() {
	prepare_core_progress_file 1 || return 0
	core_progress_log "info" "$1"
}

pid_is_running() {
	local PID_VALUE
	PID_VALUE="$1"
	case "$PID_VALUE" in
		''|*[!0-9]*)
			return 1
			;;
	esac
	kill -0 "$PID_VALUE" 2>/dev/null
}

clear_stale_core_lock() {
	local LOCK_PID
	[ -d "$CORE_LOCK_DIR" ] && [ ! -L "$CORE_LOCK_DIR" ] || return 1
	LOCK_PID="$(sed -n '1p' "$CORE_LOCK_DIR/pid" 2>/dev/null || true)"
	if pid_is_running "$LOCK_PID"; then
		return 1
	fi
	rm -f "$CORE_LOCK_DIR/pid" 2>/dev/null || return 1
	rmdir "$CORE_LOCK_DIR" 2>/dev/null || return 1
}

acquire_core_lock() {
	prepare_core_progress_dir || {
		json_error "core_lock_failed" "failed to prepare core operation lock directory"
		return 1
	}
	if mkdir "$CORE_LOCK_DIR" 2>/dev/null || { clear_stale_core_lock && mkdir "$CORE_LOCK_DIR" 2>/dev/null; }; then
		CORE_LOCK_HELD=1
		printf '%s\n' "$$" > "$CORE_LOCK_DIR/pid" 2>/dev/null || true
		chmod 700 "$CORE_LOCK_DIR" 2>/dev/null || true
		return 0
	fi
	core_progress_log "error" "another core operation is already running"
	json_error "core_operation_busy" "another OxiDNS core operation is already running"
	return 1
}

release_core_lock() {
	if [ "${CORE_LOCK_HELD:-0}" = "1" ]; then
		rm -f "$CORE_LOCK_DIR/pid" 2>/dev/null || true
		rmdir "$CORE_LOCK_DIR" 2>/dev/null || true
		CORE_LOCK_HELD=0
	fi
}

run_with_core_lock() {
	local CORE_ACTION_RC
	acquire_core_lock || return 1
	trap 'release_core_lock' EXIT
	trap 'release_core_lock; exit 1' HUP INT TERM
	"$@"
	CORE_ACTION_RC="$?"
	release_core_lock
	trap - EXIT HUP INT TERM
	return "$CORE_ACTION_RC"
}

# Ends a failed core operation: drops the operation's temporary files and any
# pending upload, records the failure in the progress log and prints the JSON
# error. Always returns 1.
core_operation_error() {
	local ERROR_CODE ERROR_MESSAGE ERROR_STAGE ERROR_DETAIL
	ERROR_CODE="$1"
	ERROR_MESSAGE="$2"
	ERROR_STAGE="${3:-}"
	ERROR_DETAIL="${4:-}"
	rm -rf "${CORE_TMP_DIR:-}" 2>/dev/null || true
	[ -z "${UPLOAD_PATH:-}" ] || rm -f "$UPLOAD_PATH" 2>/dev/null || true
	core_progress_log "error" "$ERROR_CODE: $ERROR_MESSAGE"
	[ -z "$ERROR_STAGE" ] || core_progress_log "error" "stage=$ERROR_STAGE"
	[ -z "$ERROR_DETAIL" ] || core_progress_log "error" "$ERROR_DETAIL"
	json_detailed_error "$ERROR_CODE" "$ERROR_MESSAGE" "$ERROR_STAGE" "$ERROR_DETAIL"
	return 1
}

emit_core_progress() {
	if ! prepare_core_progress_file 0; then
		printf '{"ok":true,"path":'
		json_string "$CORE_PROGRESS_LOG"
		printf ',"mtime":"","size":"0","text":""}\n'
		return 0
	fi
	printf '{"ok":true,"path":'
	json_string "$CORE_PROGRESS_LOG"
	printf ',"mtime":'
	json_string "$(stat_mtime "$CORE_PROGRESS_LOG")"
	printf ',"size":'
	json_string "$(file_size_bytes "$CORE_PROGRESS_LOG")"
	printf ',"text":'
	json_file_string "$CORE_PROGRESS_LOG"
	printf '}\n'
}
