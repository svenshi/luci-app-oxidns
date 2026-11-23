# rpcd library: path-safety helpers for settings and core removal.
# Sourced by luci.oxidns; never executed directly.
# Cross-module globals (the only allowed implicit contract):
#   load_settings: CONFIG_PATH WORKING_DIR CORE_REPOSITORY CORE_BUNDLE LOG_SYSLOG DOWNLOAD_PROXY GITHUB_TOKEN
#   download:      DOWNLOAD_ERROR DOWNLOAD_RC
#   archive:       SELECT_TAG SELECT_ASSET_NAME SELECT_URL SELECT_SHA256 SELECT_SIZE
#   core ops:      CORE_TMP_DIR UPLOAD_PATH

path_is_under() {
	local CHILD PARENT
	CHILD="$1"
	PARENT="$2"
	[ -n "$CHILD" ] && [ -n "$PARENT" ] || return 1
	case "$CHILD" in
		"$PARENT"/*)
			return 0
			;;
	esac
	return 1
}

oxidns_named_path() {
	local PATH_VALUE BASE_NAME DIR_NAME DIR_BASE
	PATH_VALUE="$1"
	BASE_NAME="$(basename "$PATH_VALUE" 2>/dev/null || printf '')"
	DIR_NAME="$(dirname "$PATH_VALUE" 2>/dev/null || printf '')"
	DIR_BASE="$(basename "$DIR_NAME" 2>/dev/null || printf '')"
	case "$BASE_NAME:$DIR_BASE" in
		*oxidns*|*:oxidns*)
			return 0
			;;
	esac
	return 1
}

safe_remove_config_path() {
	local PATH_VALUE
	PATH_VALUE="$1"
	[ -n "$PATH_VALUE" ] || return 1
	case "$PATH_VALUE" in
		/*) ;;
		*) return 1 ;;
	esac
	[ -d "$PATH_VALUE" ] && return 1
	oxidns_named_path "$PATH_VALUE"
}

safe_remove_working_dir() {
	local PATH_VALUE
	PATH_VALUE="$1"
	[ -n "$PATH_VALUE" ] || return 1
	case "$PATH_VALUE" in
		/*) ;;
		*) return 1 ;;
	esac
	case "$PATH_VALUE" in
		/|/bin|/dev|/etc|/lib|/mnt|/overlay|/proc|/rom|/root|/sbin|/sys|/tmp|/usr|/var|/www)
			return 1
			;;
	esac
	oxidns_named_path "$PATH_VALUE"
}

path_has_parent_ref() {
	case "$1" in
		..|../*|*/..|*/../*)
			return 0
			;;
	esac
	return 1
}

valid_config_path_setting() {
	local PATH_VALUE
	PATH_VALUE="$1"
	path_has_parent_ref "$PATH_VALUE" && return 1
	safe_remove_config_path "$PATH_VALUE"
}

valid_working_dir_setting() {
	local PATH_VALUE
	PATH_VALUE="$1"
	path_has_parent_ref "$PATH_VALUE" && return 1
	safe_remove_working_dir "$PATH_VALUE"
}
