#!/bin/sh
set -u
HERE="$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)"
. "$HERE/lib.sh"
# Read by lib/pack.sh, to find the commit the recipes came from.
# shellcheck disable=SC2034
SB_LIB_DIR="$HERE/../lib"
. "$HERE/../lib/log.sh"
. "$HERE/../lib/pack.sh"

TMP="${TMPDIR:-/tmp}/sb-pack-test.$$"
rm -rf "$TMP"; mkdir -p "$TMP/stage/bin" "$TMP/out"
printf 'fake\n' > "$TMP/stage/bin/dsvpn"
export CFLAGS='-Os -mcpu=mips32' LDFLAGS='-static' SB_BACKEND='zig' SB_SOURCE_SHA='abc123'
export SB_TOOLCHAIN_ID='zig 0.17.1' SB_SOURCE_URL='https://example.org/x.tar.gz'
export SB_DEP_LINES='dep: openssl def456 https://example.org/openssl.tar.gz'

TB="$(sb_pack "$TMP/stage" "$TMP/out" dsvpn 0.1.4 1 mipsel '')"
assert_eq 'tarball is named from pkg, version and target' \
	"$(basename "$TB")" 'dsvpn-0.1.4-mipsel.tar.gz'
assert_eq 'a checksum file sits beside it' \
	"$(test -f "$TB.sha256" && echo yes)" 'yes'
assert_eq 'the checksum matches the tarball' \
	"$(cd "$TMP/out" && sha256sum -c --quiet "$(basename "$TB").sha256" >/dev/null 2>&1 && echo ok)" 'ok'

MAN="$(tar xzf "$TB" -O './MANIFEST' 2>/dev/null || tar xzf "$TB" -O 'MANIFEST')"
assert_contains 'manifest records the target'   "$MAN" 'target: mipsel'
assert_contains 'manifest records the backend'  "$MAN" 'toolchain: zig 0.17.1'
assert_contains 'manifest records the cflags'   "$MAN" '-mcpu=mips32'
assert_contains 'manifest records source sha'   "$MAN" 'abc123'
assert_contains 'manifest records the source'   "$MAN" 'source: https://example.org/x.tar.gz'
assert_contains 'manifest records each library' "$MAN" 'dep: openssl def456'
# Unpacked by root on a device, where the builder's uid may be somebody else's.
assert_eq 'everything belongs to root' \
	"$(tar tvzf "$TB" --numeric-owner | awk '{print $2}' | sort -u)" '0/0'
FIRST="$(sha256sum < "$TB")"; sleep 1; touch "$TMP/stage/bin/dsvpn"
sb_pack "$TMP/stage" "$TMP/out" dsvpn 0.1.4 1 mipsel '' >/dev/null
assert_eq 'packing the same files again gives the same bytes' \
	"$(sha256sum < "$TB")" "$FIRST"

TBV="$(sb_pack "$TMP/stage" "$TMP/out" nmap 7.95 1 mipsel full)"
assert_eq 'a variant becomes a name suffix' \
	"$(basename "$TBV")" 'nmap-7.95-mipsel-full.tar.gz'

rm -rf "$TMP"
report test-pack
