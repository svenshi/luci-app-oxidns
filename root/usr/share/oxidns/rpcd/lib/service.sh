# rpcd library: service control and init-script interaction.
# Sourced by luci.oxidns; never executed directly. The cross-module state
# every lib may use is declared once, in the entry file.
# stop_service_and_wait is moved verbatim from 1367422 (issues.md #4); do not
# alter its polling/timeout logic here.

init_script() {
	printf '/etc/init.d/%s' "$SERVICE_NAME"
}

service_enabled() {
	local INIT
	INIT="$(init_script)"
	[ -x "$INIT" ] && "$INIT" enabled >/dev/null 2>&1
}

service_running() {
	local INIT
	INIT="$(init_script)"
	if [ -x "$INIT" ] && "$INIT" status >/dev/null 2>&1; then
		return 0
	fi
	if command -v pgrep >/dev/null 2>&1 && pgrep -x oxidns >/dev/null 2>&1; then
		return 0
	fi
	return 1
}

syslog_service_event() {
	command -v logger >/dev/null 2>&1 || return 0
	logger -t luci-app-oxidns "$1" >/dev/null 2>&1 || true
	return 0
}

# procd stop is asynchronous. Starting before the old instance is removed
# reuses it, and procd's instance update retains its stdout/stderr settings.
stop_service_and_wait() {
	local init_path="$1"
	local stop_deadline service_json root_type service_type instances_type instances
	if ! command -v ubus >/dev/null 2>&1 || ! command -v jsonfilter >/dev/null 2>&1; then
		printf 'cannot wait for OxiDNS to stop: ubus and jsonfilter are required\n' >&2
		return 1
	fi
	"$init_path" stop || return 1
	stop_deadline=$(($(date +%s) + 10))
	while :; do
		if ! service_json="$(ubus -t 2 call service list '{"name":"oxidns"}' 2>/dev/null)" ||
			! root_type="$(printf '%s' "$service_json" | jsonfilter -t '@' 2>/dev/null)"; then
			printf 'failed to query OxiDNS service state while stopping\n' >&2
			return 1
		fi
		if [ "$root_type" != object ]; then
			printf 'invalid OxiDNS service state while stopping\n' >&2
			return 1
		fi
		service_type="$(printf '%s' "$service_json" | jsonfilter -t '@.oxidns' 2>/dev/null || true)"
		instances_type="$(printf '%s' "$service_json" | jsonfilter -t '@.oxidns.instances' 2>/dev/null || true)"
		case "$service_type:$instances_type" in
			:|object:|object:object) ;;
			*) printf 'invalid OxiDNS service instance state while stopping\n' >&2; return 1 ;;
		esac
		# Missing service/instances and an empty instances object are all stopped.
		# Keep waiting even for running:false while the old instance still exists.
		instances="$(printf '%s' "$service_json" | jsonfilter -t '@.oxidns.instances[*]' 2>/dev/null || true)"
		[ -n "$instances" ] || return 0
		if [ "$(date +%s)" -ge "$stop_deadline" ]; then
			printf 'timed out waiting for the old OxiDNS service instance to be removed\n' >&2
			return 1
		fi
		sleep 1
	done
}

run_init_action() {
	case "$2" in
		restart)
			stop_service_and_wait "$1" && "$1" start
			;;
		stop)
			stop_service_and_wait "$1"
			;;
		*)
			"$1" "$2"
			;;
	esac
}

run_service() {
	local ACTION INIT SERVICE_OUT MSG SHORT_MSG
	load_settings
	ACTION="$1"
	INIT="$(init_script)"
	case "$ACTION" in
		start|restart|enable)
			if [ ! -x "$OXIDNS_BIN" ]; then
				syslog_service_event "service $ACTION ignored: OxiDNS core is not installed"
				json_error "core_not_installed" "Install the OxiDNS core before using service controls"
				return 1
			fi
			;;
	esac
	if [ ! -x "$INIT" ]; then
		syslog_service_event "service $ACTION failed: init script not found: $INIT"
		json_error "service_unavailable" "init script not found: $INIT"
		return 1
	fi
	SERVICE_OUT="$(mktemp "$TMP_ROOT/luci-oxidns-service.XXXXXX")"
	if run_init_action "$INIT" "$ACTION" >"$SERVICE_OUT" 2>&1; then
		rm -f "$SERVICE_OUT"
		syslog_service_event "service $ACTION succeeded"
		printf '{"ok":true,"action":'
		json_string "$ACTION"
		printf '}\n'
	else
		MSG="$(read_error_detail_file "$SERVICE_OUT" 2>/dev/null || true)"
		rm -f "$SERVICE_OUT"
		SHORT_MSG="$(printf '%.200s' "${MSG:-service action failed}")"
		syslog_service_event "service $ACTION failed: $SHORT_MSG"
		json_error "service_failed" "${MSG:-service action failed}"
		return 1
	fi
}

# Shared tail of the config, override and settings saves: restart the service
# when the caller asked for it (RESTART is "true" or "1"). SUBJECT names the
# saved thing in error messages. The outcome is left in RESTART_STATUS
# ("requested" or "not_requested"); declare it local in the caller. Returns 1
# after printing a JSON error when the restart could not be done.
RESTART_STATUS=""
restart_service_after_save() {
	local RESTART SUBJECT INIT SERVICE_OUT MSG
	RESTART="$1"
	SUBJECT="$2"
	RESTART_STATUS="not_requested"
	if [ "$RESTART" != "true" ] && [ "$RESTART" != "1" ]; then
		return 0
	fi
	if [ ! -x "$OXIDNS_BIN" ]; then
		syslog_service_event "service restart skipped: OxiDNS core is not installed"
		json_error "core_not_installed" "$SUBJECT saved; install the OxiDNS core before restarting the service"
		return 1
	fi
	INIT="$(init_script)"
	if [ ! -x "$INIT" ]; then
		syslog_service_event "service restart failed: init script not found: $INIT"
		json_error "service_unavailable" "$SUBJECT saved, but init script was not found"
		return 1
	fi
	SERVICE_OUT="$(mktemp "$TMP_ROOT/oxidns-service.XXXXXX")"
	if run_init_action "$INIT" restart >"$SERVICE_OUT" 2>&1; then
		rm -f "$SERVICE_OUT"
		syslog_service_event "service restart succeeded"
		RESTART_STATUS="requested"
		return 0
	fi
	MSG="$(read_error_detail_file "$SERVICE_OUT" 2>/dev/null || true)"
	rm -f "$SERVICE_OUT"
	syslog_service_event "service restart failed: $(printf '%.200s' "${MSG:-service restart failed}")"
	json_error "service_restart_failed" "$SUBJECT saved, but service restart failed: ${MSG:-service restart failed}"
	return 1
}
