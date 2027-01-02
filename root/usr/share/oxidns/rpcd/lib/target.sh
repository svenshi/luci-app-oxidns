# rpcd library: OpenWrt architecture to OxiDNS Rust target mapping.
# Sourced by luci.oxidns; never executed directly. TARGETS_FILE (entry-file
# constant, honors the OXIDNS_TARGETS_FILE env override) is read here; the
# cross-module state every lib may use is declared once, in the entry file.

# Bundles published for a Rust target, per targets.json (schema 2). Every
# bundle is considered available when the file or the target has no list.
bundles_for_rust_target() {
	local RUST_TARGET BUNDLES
	RUST_TARGET="$1"
	BUNDLES=""
	if [ -r "$TARGETS_FILE" ] && command -v yq >/dev/null 2>&1; then
		BUNDLES="$(RUST_TARGET="$RUST_TARGET" yq -r '.targets[] | select(.rust_target == strenv(RUST_TARGET)) | (.bundles // []) | join(" ")' "$TARGETS_FILE" 2>/dev/null | sed -n '1p' || true)"
	fi
	[ -n "$BUNDLES" ] || BUNDLES="full standard minimal"
	printf '%s' "$BUNDLES"
}

bundle_available_for_target() {
	local BUNDLE RUST_TARGET
	BUNDLE="$1"
	RUST_TARGET="$2"
	case " $(bundles_for_rust_target "$RUST_TARGET") " in
		*" $BUNDLE "*)
			return 0
			;;
	esac
	return 1
}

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
