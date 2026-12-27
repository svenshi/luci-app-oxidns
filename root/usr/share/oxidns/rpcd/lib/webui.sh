# rpcd library: WebUI file staging and installation.
# Sourced by luci.oxidns; never executed directly. The cross-module state
# every lib may use is declared once, in the entry file.
#
# Where the files come from is a setting: "official" uses the webui/
# directory shipped inside the core archive, "custom" downloads an archive
# (tar.gz or zip) from webui_url. Both are staged before the service is
# stopped or any file is replaced, so a failed download or an invalid
# archive leaves the installed core and WebUI untouched. Staging publishes
# WEBUI_STAGED_DIR (directory holding index.html, empty when nothing is to be
# installed) and WEBUI_STAGE_DETAIL (why nothing was staged, for logs/errors).

WEBUI_MAX_BYTES=134217728

install_webui_dir() {
	local WEBUI_SRC WEBUI_TMP
	WEBUI_SRC="$1"
	core_progress_command "copy webui files to $WEBUI_DIR"
	WEBUI_TMP="$CORE_TMP_DIR/webui.new"
	rm -rf "$WEBUI_TMP"
	mkdir -p "$(dirname "$WEBUI_DIR")" "$WEBUI_TMP"
	cp -R "$WEBUI_SRC/." "$WEBUI_TMP/"
	rm -rf "$WEBUI_DIR"
	mv "$WEBUI_TMP" "$WEBUI_DIR"
}

# Prints tar.gz or zip according to the file's magic bytes.
archive_kind() {
	local FILE MAGIC
	FILE="$1"
	MAGIC="$(dd if="$FILE" bs=4 count=1 2>/dev/null | od -An -tx1 | tr -d ' \n')"
	case "$MAGIC" in
		1f8b*) printf 'tar.gz' ;;
		504b0304) printf 'zip' ;;
		*) return 1 ;;
	esac
}

# Unpacks a WebUI archive into STAGE_DIR and points WEBUI_STAGED_DIR at the
# directory that holds index.html, descending a single wrapper directory.
#   0 staged, 1 invalid archive, 2 unzip is not installed
# WEBUI_STAGE_DETAIL explains every non-zero result.
stage_webui_archive() {
	local ARCHIVE STAGE_DIR KIND UNPACK_DIR CAND SUB COUNT SAFE_RC
	ARCHIVE="$1"
	STAGE_DIR="$2"
	WEBUI_STAGED_DIR=""
	WEBUI_STAGE_DETAIL=""
	rm -rf "$STAGE_DIR"
	mkdir -p "$STAGE_DIR"
	UNPACK_DIR="$STAGE_DIR/unpack"
	mkdir -p "$UNPACK_DIR"
	if ! KIND="$(archive_kind "$ARCHIVE")"; then
		WEBUI_STAGE_DETAIL="not a gzip tarball or zip archive"
		return 1
	fi
	case "$KIND" in
		tar.gz)
			core_progress_command "tar -tzf $ARCHIVE"
			if ! validate_safe_archive "$ARCHIVE"; then
				WEBUI_STAGE_DETAIL="archive contains unsafe paths, links or special files"
				return 1
			fi
			core_progress_command "tar -xzf $ARCHIVE -C $UNPACK_DIR"
			if ! tar -xzf "$ARCHIVE" -C "$UNPACK_DIR" >/dev/null 2>&1; then
				WEBUI_STAGE_DETAIL="tar extraction failed"
				return 1
			fi
			;;
		zip)
			core_progress_command "unzip -Z1 $ARCHIVE"
			if validate_safe_zip "$ARCHIVE"; then
				:
			else
				SAFE_RC="$?"
				if [ "$SAFE_RC" = "2" ]; then
					WEBUI_STAGE_DETAIL="the archive is a zip file, but unzip is not installed"
					return 2
				fi
				WEBUI_STAGE_DETAIL="archive contains unsafe paths or is not a valid zip file"
				return 1
			fi
			core_progress_command "unzip -o -q $ARCHIVE -d $UNPACK_DIR"
			if ! unzip -o -q "$ARCHIVE" -d "$UNPACK_DIR" >/dev/null 2>&1; then
				WEBUI_STAGE_DETAIL="unzip extraction failed"
				return 1
			fi
			;;
	esac
	# zip can carry symlinks that the name check cannot see.
	if [ -n "$(find "$UNPACK_DIR" -type l 2>/dev/null | sed -n '1p')" ]; then
		WEBUI_STAGE_DETAIL="archive contains symbolic links"
		return 1
	fi
	if [ -f "$UNPACK_DIR/index.html" ]; then
		WEBUI_STAGED_DIR="$UNPACK_DIR"
	else
		SUB=""
		COUNT=0
		for CAND in "$UNPACK_DIR"/*/; do
			[ -d "$CAND" ] || continue
			COUNT=$((COUNT + 1))
			SUB="${CAND%/}"
		done
		if [ "$COUNT" -eq 1 ] && [ -f "$SUB/index.html" ]; then
			WEBUI_STAGED_DIR="$SUB"
		else
			WEBUI_STAGE_DETAIL="archive has no index.html at its root or in a single wrapper directory"
			return 1
		fi
	fi
	core_progress_log "success" "webui archive staged"
	return 0
}

# Stages the WebUI for the settings without touching anything installed.
# UNPACK_DIR is the unpacked core archive (official source).
#   0 staged, 1 invalid archive or no address configured,
#   2 nothing to stage (WebUI disabled, official archive without webui/),
#   3 download failed, 4 unzip is not installed
# WEBUI_STAGE_DETAIL explains every non-zero result.
stage_webui_from_source() {
	local STAGE_DIR UNPACK_DIR ARCHIVE_FILE SIZE RC
	STAGE_DIR="$1"
	UNPACK_DIR="$2"
	WEBUI_STAGED_DIR=""
	WEBUI_STAGE_DETAIL=""
	if [ "$WEBUI_ENABLED" != "1" ]; then
		WEBUI_STAGE_DETAIL="the WebUI is disabled in settings"
		return 2
	fi
	if [ "$WEBUI_SOURCE" != "custom" ]; then
		if [ -d "$UNPACK_DIR/webui" ]; then
			WEBUI_STAGED_DIR="$UNPACK_DIR/webui"
			core_progress_log "success" "webui found in the core archive"
			return 0
		fi
		WEBUI_STAGE_DETAIL="the core archive does not contain a webui directory"
		return 2
	fi
	if [ -z "$WEBUI_CUSTOM_URL" ]; then
		WEBUI_STAGE_DETAIL="no custom WebUI download address is configured"
		return 1
	fi
	ARCHIVE_FILE="$STAGE_DIR.webui-archive"
	core_progress_log "info" "download webui archive: $WEBUI_CUSTOM_URL"
	if ! download_file_public "$WEBUI_CUSTOM_URL" "$ARCHIVE_FILE"; then
		WEBUI_STAGE_DETAIL="${DOWNLOAD_ERROR:-download failed}"
		return 3
	fi
	SIZE="$(file_size_bytes "$ARCHIVE_FILE")"
	if [ "$SIZE" -eq 0 ] || [ "$SIZE" -gt "$WEBUI_MAX_BYTES" ]; then
		rm -f "$ARCHIVE_FILE"
		WEBUI_STAGE_DETAIL="downloaded file is empty or larger than $WEBUI_MAX_BYTES bytes"
		return 1
	fi
	if stage_webui_archive "$ARCHIVE_FILE" "$STAGE_DIR"; then
		RC=0
	else
		RC="$?"
	fi
	rm -f "$ARCHIVE_FILE"
	return "$RC"
}

# Shared tail of the install flows and webui_install: stages the WebUI for
# the settings and reports failures as JSON errors (which also drop the
# operation's temporary files). Returns 0 when the WebUI was staged or when
# there is deliberately nothing to stage.
prepare_webui_stage() {
	local RC
	if stage_webui_from_source "$1" "$2"; then
		return 0
	else
		RC="$?"
	fi
	case "$RC" in
		2)
			core_progress_log "info" "webui not staged: $WEBUI_STAGE_DETAIL"
			return 0
			;;
		3)
			core_operation_error "webui_download_failed" "failed to download the custom WebUI archive" "download_webui" "$WEBUI_STAGE_DETAIL"
			return 1
			;;
		4)
			core_operation_error "unzip_unavailable" "the custom WebUI archive is a zip file, but unzip is not installed" "unpack_webui" "install the unzip package"
			return 1
			;;
		*)
			core_operation_error "webui_archive_invalid" "the custom WebUI archive cannot be used" "unpack_webui" "$WEBUI_STAGE_DETAIL"
			return 1
			;;
	esac
}

# Installs (or replaces) the WebUI from the custom address on its own. The
# core reads WebUI files from disk per request, so no restart is needed.
emit_webui_install_locked() {
	load_settings
	core_progress_reset "install OxiDNS WebUI"
	if [ "$WEBUI_ENABLED" != "1" ]; then
		core_progress_log "error" "the WebUI is disabled in settings"
		json_error "webui_disabled" "the WebUI is disabled in settings"
		return 1
	fi
	if [ "$WEBUI_SOURCE" != "custom" ]; then
		core_progress_log "error" "the WebUI source is official; use Repair Reinstall"
		json_error "webui_source_official" "the official WebUI comes from the core archive; use Repair Reinstall instead"
		return 1
	fi
	if [ -z "$WEBUI_CUSTOM_URL" ]; then
		core_progress_log "error" "no custom WebUI download address is configured"
		json_error "webui_url_missing" "set the custom WebUI download address in Settings first"
		return 1
	fi
	CORE_TMP_DIR="$(mktemp -d "$TMP_ROOT/oxidns-webui.XXXXXX")"
	prepare_webui_stage "$CORE_TMP_DIR/stage" "$CORE_TMP_DIR/unpack" || return 1
	if [ -z "$WEBUI_STAGED_DIR" ]; then
		core_operation_error "webui_archive_invalid" "the custom WebUI archive cannot be used" "unpack_webui" "${WEBUI_STAGE_DETAIL:-nothing staged}"
		return 1
	fi
	install_webui_dir "$WEBUI_STAGED_DIR"
	rm -rf "$CORE_TMP_DIR"
	core_progress_log "success" "webui installed"
	printf '{"ok":true,"webui_path":'
	json_string "$WEBUI_DIR"
	printf '}\n'
}

emit_webui_install() {
	run_with_core_lock emit_webui_install_locked
}
