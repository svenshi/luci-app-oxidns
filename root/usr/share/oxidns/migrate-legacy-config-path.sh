#!/bin/sh
# One-time upgrade helper for luci-app-oxidns, run from the package's
# post-install script. Older releases stored the base config path in the UCI
# option oxidns.main.config_path; the path is fixed now (/etc/oxidns/config.yaml).
#
# When a config was kept elsewhere and the fixed file does not exist yet, the
# legacy file is copied to the fixed path. Either way the retired option is
# dropped. Safe to run repeatedly and silent by design.
set -eu

FIXED_CONFIG="${OXIDNS_CONFIG_PATH:-/etc/oxidns/config.yaml}"

command -v uci >/dev/null 2>&1 || exit 0
LEGACY_PATH="$(uci -q get oxidns.main.config_path 2>/dev/null || true)"
[ -n "$LEGACY_PATH" ] || exit 0

case "$LEGACY_PATH" in
	/*) ;;
	*) LEGACY_PATH="" ;;
esac
if [ -n "$LEGACY_PATH" ] && [ "$LEGACY_PATH" != "$FIXED_CONFIG" ] &&
	[ -f "$LEGACY_PATH" ] && [ ! -e "$FIXED_CONFIG" ]; then
	if mkdir -p "$(dirname "$FIXED_CONFIG")" && cp "$LEGACY_PATH" "$FIXED_CONFIG"; then
		:
	else
		# Leave the option in place so the next run can retry.
		exit 0
	fi
fi
uci -q delete oxidns.main.config_path >/dev/null 2>&1 || true
uci -q commit oxidns >/dev/null 2>&1 || true
exit 0
