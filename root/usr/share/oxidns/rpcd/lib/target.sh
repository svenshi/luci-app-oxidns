# rpcd library: OpenWrt architecture to OxiDNS Rust target mapping.
# Sourced by luci.oxidns; never executed directly.
# TARGETS_FILE (main-file constant, honors the OXIDNS_TARGETS_FILE env override)
# is read here; it is not a cross-module state variable.
# Cross-module globals (the only allowed implicit contract):
#   load_settings: CONFIG_PATH WORKING_DIR CORE_REPOSITORY CORE_BUNDLE LOG_SYSLOG DOWNLOAD_PROXY GITHUB_TOKEN
#   download:      DOWNLOAD_ERROR DOWNLOAD_RC
#   archive:       SELECT_TAG SELECT_ASSET_NAME SELECT_URL SELECT_SHA256 SELECT_SIZE
#   core ops:      CORE_TMP_DIR UPLOAD_PATH

detect_rust_target_from_file() {
	local TARGET_FILE ARCH
	TARGET_FILE="$1"
	ARCH="$2"
	[ -r "$TARGET_FILE" ] || return 1
	awk -v arch="$ARCH" '
		function field_value(line,    value) {
			value = line;
			sub(/^.*:[[:space:]]*"/, "", value);
			sub(/".*$/, "", value);
			return value;
		}
		/"rust_target"[[:space:]]*:/ {
			target = field_value($0);
			next;
		}
		target != "" && (/"uname_arches"[[:space:]]*:/ || /"aliases"[[:space:]]*:/) {
			line = $0;
			gsub(/[\[\],"]/, " ", line);
			n = split(line, parts, /[[:space:]]+/);
			for (i = 1; i <= n; i++) {
				if (parts[i] == arch) {
					print target;
					found = 1;
					exit;
				}
			}
		}
		END { exit found ? 0 : 1 }
	' "$TARGET_FILE"
}

detect_rust_target() {
	local ARCH
	ARCH="$(uname -m 2>/dev/null || printf unknown)"
	if detect_rust_target_from_file "$TARGETS_FILE" "$ARCH"; then
		return 0
	fi
	case "$ARCH" in
		x86_64|amd64)
			printf 'x86_64-unknown-linux-musl'
			;;
		aarch64|arm64)
			printf 'aarch64-unknown-linux-musl'
			;;
		i386|i686)
			printf 'i686-unknown-linux-musl'
			;;
		armv7l|armv7)
			printf 'armv7-unknown-linux-musleabihf'
			;;
		armv6l|armv6)
			printf 'arm-unknown-linux-musleabihf'
			;;
		*)
			return 1
			;;
	esac
}
