# rpcd library: filesystem stat helpers.
# Sourced by luci.oxidns; never executed directly. The cross-module state
# every lib may use is declared once, in the entry file.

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
