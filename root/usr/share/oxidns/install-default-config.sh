#!/bin/sh
# Installs the package default configuration as the base config when
# /etc/oxidns/config.yaml does not exist yet. Run from the package's
# post-install script, after migrate-legacy-config-path.sh so a migrated
# config wins. An existing file is never touched, which is what keeps user
# edits across upgrades. Safe to run repeatedly and silent by design.
# The OXIDNS_* environment overrides exist for the local test scripts.
set -eu

CONFIG="${OXIDNS_CONFIG_PATH:-/etc/oxidns/config.yaml}"
TEMPLATE="${OXIDNS_DEFAULT_CONFIG_TEMPLATE:-/usr/share/oxidns/config.default.yaml}"

if [ -e "$CONFIG" ]; then
	exit 0
fi
[ -r "$TEMPLATE" ] || exit 0
mkdir -p "$(dirname "$CONFIG")" 2>/dev/null || exit 0
cp "$TEMPLATE" "$CONFIG" 2>/dev/null || exit 0
exit 0
