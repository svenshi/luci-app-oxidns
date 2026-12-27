# rpcd library: GitHub release selection, digest verification and archive safety.
# Sourced by luci.oxidns; never executed directly. The SELECT_* outputs of
# select_release_asset are cross-module state declared in the entry file and
# are deliberately not assigned local.

sha256_file() {
	sha256sum "$1" 2>/dev/null | awk '{ print $1 }'
}

asset_name_for_bundle() {
	local BUNDLE RUST_TARGET
	BUNDLE="$1"
	RUST_TARGET="$2"
	case "$BUNDLE" in
		full)
			printf 'oxidns-%s.tar.gz' "$RUST_TARGET"
			;;
		standard|minimal)
			printf 'oxidns-%s-%s.tar.gz' "$BUNDLE" "$RUST_TARGET"
			;;
		*)
			return 1
			;;
	esac
}

release_api_url() {
	local REPOSITORY TARGET
	REPOSITORY="$1"
	TARGET="$2"
	if [ "$TARGET" = "latest" ]; then
		printf '%s/repos/%s/releases/latest' "$GITHUB_API_BASE" "$REPOSITORY"
	else
		printf '%s/repos/%s/releases/tags/%s' "$GITHUB_API_BASE" "$REPOSITORY" "$TARGET"
	fi
}

version_tag() {
	local VERSION
	VERSION="$1"
	case "$VERSION" in
		v*) printf '%s' "$VERSION" ;;
		*) printf 'v%s' "$VERSION" ;;
	esac
}

select_release_asset() {
	local RELEASE_FILE WANT_ASSET NAME_FILE URL_FILE DIGEST_FILE SIZE_FILE SELECT_FILE
	RELEASE_FILE="$1"
	WANT_ASSET="$2"

	SELECT_TAG=""
	SELECT_ASSET_NAME=""
	SELECT_URL=""
	SELECT_SHA256=""
	SELECT_SIZE=""

	if ! command -v jsonfilter >/dev/null 2>&1; then
		return 2
	fi

	SELECT_TAG="$(jsonfilter -i "$RELEASE_FILE" -e '@.tag_name' 2>/dev/null || true)"
	[ -n "$SELECT_TAG" ] || return 1

	NAME_FILE="$(mktemp "$TMP_ROOT/oxidns-asset-name.XXXXXX")"
	URL_FILE="$(mktemp "$TMP_ROOT/oxidns-asset-url.XXXXXX")"
	DIGEST_FILE="$(mktemp "$TMP_ROOT/oxidns-asset-digest.XXXXXX")"
	SIZE_FILE="$(mktemp "$TMP_ROOT/oxidns-asset-size.XXXXXX")"
	SELECT_FILE="$(mktemp "$TMP_ROOT/oxidns-asset-selected.XXXXXX")"

	if ! jsonfilter -i "$RELEASE_FILE" -e '@.assets[*].name' > "$NAME_FILE" 2>/dev/null ||
		! jsonfilter -i "$RELEASE_FILE" -e '@.assets[*].browser_download_url' > "$URL_FILE" 2>/dev/null ||
		! jsonfilter -i "$RELEASE_FILE" -e '@.assets[*].digest' > "$DIGEST_FILE" 2>/dev/null ||
		! jsonfilter -i "$RELEASE_FILE" -e '@.assets[*].size' > "$SIZE_FILE" 2>/dev/null; then
		rm -f "$NAME_FILE" "$URL_FILE" "$DIGEST_FILE" "$SIZE_FILE" "$SELECT_FILE"
		return 1
	fi

	if ! awk -v want="$WANT_ASSET" -v url_file="$URL_FILE" -v digest_file="$DIGEST_FILE" -v size_file="$SIZE_FILE" '
		BEGIN {
			while ((getline url < url_file) > 0)
				urls[++url_count] = url;
			while ((getline digest < digest_file) > 0)
				digests[++digest_count] = digest;
			while ((getline size < size_file) > 0)
				sizes[++size_count] = size;
		}
		{
			idx++;
			if ($0 == want) {
				print $0;
				print urls[idx];
				print digests[idx];
				print sizes[idx];
				found = 1;
				exit;
			}
		}
		END {
			exit found ? 0 : 1;
		}
	' "$NAME_FILE" > "$SELECT_FILE"; then
		rm -f "$NAME_FILE" "$URL_FILE" "$DIGEST_FILE" "$SIZE_FILE" "$SELECT_FILE"
		return 1
	fi

	SELECT_ASSET_NAME="$(sed -n '1p' "$SELECT_FILE")"
	SELECT_URL="$(sed -n '2p' "$SELECT_FILE")"
	SELECT_SHA256="$(sed -n '3p' "$SELECT_FILE" | sed 's/^sha256://')"
	SELECT_SIZE="$(sed -n '4p' "$SELECT_FILE")"
	rm -f "$NAME_FILE" "$URL_FILE" "$DIGEST_FILE" "$SIZE_FILE" "$SELECT_FILE"
	[ -n "$SELECT_ASSET_NAME" ] && [ -n "$SELECT_URL" ]
}

valid_sha256() {
	printf '%s' "$1" | grep -Eq '^[0-9a-fA-F]{64}$'
}

# Reads archive member names (one per line) from stdin and fails on absolute
# paths, parent references or empty path components. Shared by every archive
# this app extracts; a backslash is an ordinary character in archive names.
validate_archive_path_list() {
	awk '
		{
			path = $0;
			while (path ~ /^\.\//)
				sub(/^\.\//, "", path);
			while (path ~ /\/$/)
				sub(/\/$/, "", path);
			if (path == "" || path ~ /^\//)
				bad = 1;
			n = split(path, parts, "/");
			for (i = 1; i <= n; i++) {
				if (parts[i] == "" || parts[i] == "..")
					bad = 1;
			}
		}
		END { exit bad ? 1 : 0 }
	'
}

validate_safe_archive() {
	local ARCHIVE LIST_FILE
	ARCHIVE="$1"
	LIST_FILE="$(mktemp "$TMP_ROOT/oxidns-archive-list.XXXXXX")"
	if ! tar -tzf "$ARCHIVE" > "$LIST_FILE" 2>/dev/null || ! validate_archive_path_list < "$LIST_FILE"; then
		rm -f "$LIST_FILE"
		return 1
	fi
	rm -f "$LIST_FILE"

	if ! tar -tvzf "$ARCHIVE" 2>/dev/null | awk '
		{
			type = substr($0, 1, 1);
			if (type != "-" && type != "d")
				bad = 1;
		}
		END { exit bad ? 1 : 0 }
	'; then
		return 1
	fi

	return 0
}

# Member-name check for zip archives (zipinfo mode). Returns 2 when unzip is
# not installed; links are rejected after extraction by the caller.
validate_safe_zip() {
	local ARCHIVE LIST_FILE
	ARCHIVE="$1"
	if ! command -v unzip >/dev/null 2>&1; then
		return 2
	fi
	LIST_FILE="$(mktemp "$TMP_ROOT/oxidns-archive-list.XXXXXX")"
	if ! unzip -Z1 "$ARCHIVE" > "$LIST_FILE" 2>/dev/null || ! validate_archive_path_list < "$LIST_FILE"; then
		rm -f "$LIST_FILE"
		return 1
	fi
	rm -f "$LIST_FILE"
	return 0
}
