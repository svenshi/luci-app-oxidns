# rpcd library: shared token/proxy redaction.
# Sourced by luci.oxidns; never executed directly. The cross-module state
# every lib may use is declared once, in the entry file.

# Redacts GITHUB_TOKEN and DOWNLOAD_PROXY from stdin (or from the files named
# by "$@"), strips control characters, and prints one line per input line.
# URL credentials (user:pass@) are removed as well: download addresses come
# from release metadata or from the user-supplied WebUI URL.
# Merged from the two byte-identical awk blocks formerly embedded in
# sanitize_progress_text and read_error_detail_file.
redact_stream() {
	awk -v token="${GITHUB_TOKEN:-}" -v proxy="${DOWNLOAD_PROXY:-}" '
		function redact(value, secret,    out, pos) {
			if (secret == "")
				return value;
			out = "";
			while ((pos = index(value, secret)) > 0) {
				out = out substr(value, 1, pos - 1) "[redacted]";
				value = substr(value, pos + length(secret));
			}
			return out value;
		}
		{
			line = redact(redact($0, token), proxy);
			gsub(/[[:cntrl:]]/, " ", line);
			# http://user:pass@host/ -> http://[redacted]@host/
			gsub(/:\/\/[^\/[:space:]@]+@/, "://[redacted]@", line);
			print line;
		}
	' "$@"
}
