# rpcd library: filesystem stat helpers. Sourced by luci.oxidns; never executed directly.
# Cross-module globals (the only allowed implicit contract):
#   load_settings: CONFIG_PATH WORKING_DIR CORE_REPOSITORY CORE_BUNDLE LOG_SYSLOG DOWNLOAD_PROXY GITHUB_TOKEN
#   download:      DOWNLOAD_ERROR DOWNLOAD_RC
#   archive:       SELECT_TAG SELECT_ASSET_NAME SELECT_URL SELECT_SHA256 SELECT_SIZE
#   core ops:      CORE_TMP_DIR UPLOAD_PATH

stat_mtime() {
	stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null || printf ''
}

file_size_bytes() {
	[ -f "$1" ] || {
		printf '0'
		return 0
	}
	wc -c < "$1" 2>/dev/null | awk '{ print $1 + 0 }'
}
