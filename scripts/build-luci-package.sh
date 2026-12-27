#!/bin/sh

set -eu

VERSION="${1:-0.1.0}"
OUT_DIR="${2:-dist}"
PKG_VERSION="$(printf '%s' "$VERSION" | sed 's/^v//')"
PKG_NAME="luci-app-oxidns"
PKG_FILE_BASE="${PKG_NAME}_${PKG_VERSION}-r1_all"

need_cmd() {
	command -v "$1" >/dev/null 2>&1 || {
		printf 'required command not found: %s\n' "$1" >&2
		exit 1
	}
}

need_cmd tar
need_cmd gzip
need_cmd node
need_cmd sha256sum

export COPYFILE_DISABLE=1

tar_create_gz() {
	tar_gz_out="$1"
	shift
	tar --format=ustar --owner=0 --group=0 --numeric-owner -czf "$tar_gz_out" "$@"
}

write_file_list() {
	file_list_dir="$1"
	file_list_out="$2"
	(
		cd "$file_list_dir"
		find . ! -name . | sed 's#^\./##' | LC_ALL=C sort
	) > "$file_list_out"
}

tar_create_segment_gz_from_list() {
	tar_segment_out="$1"
	tar_segment_dir="$2"
	tar_segment_list="$3"
	tar_segment_raw="${tar_segment_out%.gz}"
	tar_segment_cut="$tar_segment_raw.cut"

	tar --format=ustar --owner=0 --group=0 --numeric-owner -cf "$tar_segment_raw" -C "$tar_segment_dir" -T "$tar_segment_list"
	node scripts/strip-tar-eof.mjs "$tar_segment_raw" "$tar_segment_cut"
	gzip -9n < "$tar_segment_cut" > "$tar_segment_out"
}

installed_size() {
	find "$1" -type f -exec wc -c {} + | awk 'END { print $1 + 0 }'
}

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/luci-app-oxidns-build.XXXXXX")"
cleanup() {
	rm -rf "$TMP_DIR"
}
trap cleanup EXIT HUP INT TERM

create_ipk() {
	ipk_out="$1"
	ipk_control_tar="$2"
	ipk_data_tar="$3"
	ipk_dir="$TMP_DIR/ipk-$(basename "$ipk_out" .ipk)"

	rm -rf "$ipk_dir"
	mkdir -p "$ipk_dir"
	cp "$ipk_data_tar" "$ipk_dir/data.tar.gz"
	cp "$ipk_control_tar" "$ipk_dir/control.tar.gz"
	tar_create_gz "$ipk_out" -C "$ipk_dir" control.tar.gz data.tar.gz
}

create_apk() {
	apk_out="$1"
	apk_control_dir="$2"
	apk_data_dir="$3"
	apk_name="$(basename "$apk_out" .apk)"
	apk_control_list="$TMP_DIR/$apk_name.control.list"
	apk_data_raw="$TMP_DIR/$apk_name.data.tar"
	apk_data_tar="$TMP_DIR/$apk_name.data.tar.gz"
	apk_control_tar="$TMP_DIR/$apk_name.control.tar.gz"
	apk_datahash=""

	node scripts/write-apk-data-tar.mjs "$apk_data_dir" "$apk_data_raw"
	gzip -9n < "$apk_data_raw" > "$apk_data_tar"
	apk_datahash="$(sha256sum "$apk_data_tar" | awk '{ print $1 }')"
	printf 'datahash = %s\n' "$apk_datahash" >> "$apk_control_dir/.PKGINFO"

	{
		printf '.PKGINFO\n'
		(
			cd "$apk_control_dir"
			find . ! -name . ! -name .PKGINFO | sed 's#^\./##' | LC_ALL=C sort
		)
	} > "$apk_control_list"

	tar_create_segment_gz_from_list "$apk_control_tar" "$apk_control_dir" "$apk_control_list"
	cat "$apk_control_tar" "$apk_data_tar" > "$apk_out"
}

write_luci_cache_refresh() {
	cat <<'EOF'
rm -f /tmp/luci-indexcache* 2>/dev/null || true
rm -rf /tmp/luci-modulecache/* 2>/dev/null || true
if [ -d /www/luci-static/resources/view/oxidns ]; then
	find /www/luci-static/resources/view/oxidns -type f -name '*.js' -exec touch {} + 2>/dev/null || true
fi
if [ -x /etc/init.d/rpcd ]; then
	/etc/init.d/rpcd restart >/dev/null 2>&1 || true
fi
exit 0
EOF
}

# Mirrors Package/luci-app-oxidns/postinst in the Makefile.
write_postinst_script() {
	out="$1"
	cat > "$out" <<'EOF'
#!/bin/sh
[ -n "${IPKG_INSTROOT:-}" ] && exit 0
/usr/share/oxidns/migrate-legacy-config-path.sh >/dev/null 2>&1 || true
/usr/share/oxidns/install-default-config.sh >/dev/null 2>&1 || true
EOF
	write_luci_cache_refresh >> "$out"
	chmod 755 "$out"
}

# Mirrors Package/luci-app-oxidns/postrm in the Makefile.
write_postrm_script() {
	out="$1"
	cat > "$out" <<'EOF'
#!/bin/sh
[ -n "${IPKG_INSTROOT:-}" ] && exit 0
EOF
	write_luci_cache_refresh >> "$out"
	chmod 755 "$out"
}

write_i18n_postinst_script() {
	out="$1"
	defaults_script="/etc/uci-defaults/$2"
	cat > "$out" <<EOF
#!/bin/sh
[ -n "\${IPKG_INSTROOT:-}" ] && exit 0
if [ -x "$defaults_script" ]; then
	"$defaults_script" >/dev/null 2>&1 || true
fi
rm -f /tmp/luci-indexcache* 2>/dev/null || true
rm -rf /tmp/luci-modulecache/* 2>/dev/null || true
if [ -x /etc/init.d/rpcd ]; then
	/etc/init.d/rpcd restart >/dev/null 2>&1 || true
fi
exit 0
EOF
	chmod 755 "$out"
}

CONTROL_DIR="$TMP_DIR/control"
DATA_DIR="$TMP_DIR/data"
APK_CONTROL_DIR="$TMP_DIR/apk-control"
mkdir -p "$CONTROL_DIR" "$DATA_DIR" "$APK_CONTROL_DIR" "$OUT_DIR"
OUT_DIR="$(cd "$OUT_DIR" && pwd)"

cat > "$CONTROL_DIR/control" <<EOF
Package: $PKG_NAME
Version: $PKG_VERSION-r1
Architecture: all
Maintainer: Sven Shi <isvenshi@gmail.com>
Depends: luci-base, rpcd, jsonfilter, uclient-fetch, ca-bundle, yq, unzip
Source: https://github.com/svenshi/luci-app-oxidns
Section: luci
Priority: optional
Description: LuCI support for OxiDNS
EOF

mkdir -p "$DATA_DIR/www" "$DATA_DIR"
if [ -d htdocs ]; then
	cp -R htdocs/. "$DATA_DIR/www/"
fi
if [ -d root ]; then
	cp -R root/. "$DATA_DIR/"
fi

chmod 755 "$DATA_DIR/usr/libexec/rpcd/luci.oxidns"
# Sourced libraries must not be executable: rpcd scans /usr/libexec/rpcd, and
# keeping them non-executable also makes the intended usage explicit.
if [ -d "$DATA_DIR/usr/share/oxidns/rpcd/lib" ]; then
	chmod 644 "$DATA_DIR"/usr/share/oxidns/rpcd/lib/*.sh
fi
if [ -f "$DATA_DIR/etc/init.d/oxidns" ]; then
	chmod 755 "$DATA_DIR/etc/init.d/oxidns"
fi
if [ -f "$DATA_DIR/usr/share/oxidns/render-runtime-config.sh" ]; then
	chmod 755 "$DATA_DIR/usr/share/oxidns/render-runtime-config.sh"
fi
if [ -f "$DATA_DIR/usr/share/oxidns/migrate-legacy-config-path.sh" ]; then
	chmod 755 "$DATA_DIR/usr/share/oxidns/migrate-legacy-config-path.sh"
fi
if [ -f "$DATA_DIR/usr/share/oxidns/install-default-config.sh" ]; then
	chmod 755 "$DATA_DIR/usr/share/oxidns/install-default-config.sh"
fi
write_postinst_script "$CONTROL_DIR/postinst"
write_postrm_script "$CONTROL_DIR/postrm"
# opkg keeps conffiles across upgrades; apk protects /etc by default.
printf '/etc/config/oxidns\n' > "$CONTROL_DIR/conffiles"

printf '2.0\n' > "$TMP_DIR/debian-binary"
tar_create_gz "$TMP_DIR/control.tar.gz" -C "$CONTROL_DIR" .
tar_create_gz "$TMP_DIR/data.tar.gz" -C "$DATA_DIR" .
create_ipk "$OUT_DIR/${PKG_FILE_BASE}.ipk" "$TMP_DIR/control.tar.gz" "$TMP_DIR/data.tar.gz"

cat > "$APK_CONTROL_DIR/.PKGINFO" <<EOF
pkgname = $PKG_NAME
pkgver = $PKG_VERSION-r1
pkgdesc = LuCI support for OxiDNS
url = https://github.com/svenshi/luci-app-oxidns
builddate = $(date +%s)
packager = Sven Shi <isvenshi@gmail.com>
size = $(installed_size "$DATA_DIR")
arch = noarch
origin = $PKG_NAME
license = GPL-3.0-or-later
depend = luci-base
depend = rpcd
depend = jsonfilter
depend = uclient-fetch
depend = ca-bundle
depend = yq
depend = unzip
EOF
write_postinst_script "$APK_CONTROL_DIR/.post-install"
cp "$APK_CONTROL_DIR/.post-install" "$APK_CONTROL_DIR/.post-upgrade"
write_postrm_script "$APK_CONTROL_DIR/.post-deinstall"

create_apk "$OUT_DIR/${PKG_FILE_BASE}.apk" "$APK_CONTROL_DIR" "$DATA_DIR"

printf 'Wrote %s\n' "$OUT_DIR/${PKG_FILE_BASE}.ipk"
printf 'Wrote %s\n' "$OUT_DIR/${PKG_FILE_BASE}.apk"

(cd "$OUT_DIR" && sha256sum "${PKG_FILE_BASE}.ipk" "${PKG_FILE_BASE}.apk") > "$TMP_DIR/sha256sums.txt"

build_i18n_package() (
	po_file="po/$1/oxidns.po"
	locale="$2"
	language_label="$3"
	description="$4 translation for $PKG_NAME"
	[ -f "$po_file" ] || return 0

	package="luci-i18n-oxidns-$locale"
	file_base="${package}_${PKG_VERSION}-r1_all"
	uci_language="$(printf '%s' "$locale" | tr '-' '_')"
	control_dir="$TMP_DIR/$locale/control"
	data_dir="$TMP_DIR/$locale/data"
	apk_control_dir="$TMP_DIR/$locale/apk-control"
	mkdir -p "$control_dir" "$apk_control_dir" "$data_dir/usr/lib/lua/luci/i18n" "$data_dir/etc/uci-defaults"

	cat > "$control_dir/control" <<-EOF
	Package: $package
	Version: $PKG_VERSION-r1
	Architecture: all
	Maintainer: Sven Shi <isvenshi@gmail.com>
	Depends: $PKG_NAME
	Source: https://github.com/svenshi/luci-app-oxidns
	Section: luci
	Priority: optional
	Description: $description
	EOF

	cat > "$data_dir/etc/uci-defaults/$package" <<-EOF
	uci set luci.languages.$uci_language='$language_label'
	uci commit luci
	EOF
	chmod 755 "$data_dir/etc/uci-defaults/$package"
	write_i18n_postinst_script "$control_dir/postinst" "$package"

	lmo_file="$data_dir/usr/lib/lua/luci/i18n/oxidns.$locale.lmo"
	node scripts/po2lmo.mjs "$po_file" "$lmo_file"
	test -s "$lmo_file"

	tar_create_gz "$TMP_DIR/control.tar.gz" -C "$control_dir" .
	tar_create_gz "$TMP_DIR/data.tar.gz" -C "$data_dir" .
	create_ipk "$OUT_DIR/$file_base.ipk" "$TMP_DIR/control.tar.gz" "$TMP_DIR/data.tar.gz"

	cat > "$apk_control_dir/.PKGINFO" <<-EOF
	pkgname = $package
	pkgver = $PKG_VERSION-r1
	pkgdesc = $description
	url = https://github.com/svenshi/luci-app-oxidns
	builddate = $(date +%s)
	packager = Sven Shi <isvenshi@gmail.com>
	size = $(installed_size "$data_dir")
	arch = noarch
	origin = $package
	license = GPL-3.0-or-later
	depend = $PKG_NAME
	EOF
	cp "$control_dir/postinst" "$apk_control_dir/.post-install"
	cp "$control_dir/postinst" "$apk_control_dir/.post-upgrade"

	create_apk "$OUT_DIR/$file_base.apk" "$apk_control_dir" "$data_dir"

	(cd "$OUT_DIR" && sha256sum "$file_base.ipk" "$file_base.apk") >> "$TMP_DIR/sha256sums.txt"
	printf 'Wrote %s\n' "$OUT_DIR/$file_base.ipk"
	printf 'Wrote %s\n' "$OUT_DIR/$file_base.apk"
)

build_i18n_package zh_Hans zh-cn '简体中文 (Simplified Chinese)' 'Simplified Chinese'
build_i18n_package ru ru 'Русский (Russian)' Russian
mv "$TMP_DIR/sha256sums.txt" "$OUT_DIR/sha256sums.txt"
