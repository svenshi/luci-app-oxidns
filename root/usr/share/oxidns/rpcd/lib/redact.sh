# rpcd library: shared token/proxy redaction. Sourced by luci.oxidns; never executed directly.
# Cross-module globals (the only allowed implicit contract):
#   load_settings: CONFIG_PATH WORKING_DIR CORE_REPOSITORY CORE_BUNDLE LOG_SYSLOG DOWNLOAD_PROXY GITHUB_TOKEN
#   download:      DOWNLOAD_ERROR DOWNLOAD_RC
#   archive:       SELECT_TAG SELECT_ASSET_NAME SELECT_URL SELECT_SHA256 SELECT_SIZE
#   core ops:      CORE_TMP_DIR UPLOAD_PATH

# Redacts GITHUB_TOKEN and DOWNLOAD_PROXY from stdin (or from the files named
# by "$@"), strips control characters, and prints one line per input line.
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
			print line;
		}
	' "$@"
}
