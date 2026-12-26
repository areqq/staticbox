#!/bin/sh
# curl recipe. Compiles only: the driver has already fetched, verified and
# unpacked curl and OpenSSL.
#
# Given: TARGET VARIANT SRC WORK OUT CC CXX AR RANLIB STRIP CFLAGS CXXFLAGS
#        LDFLAGS SB_HOST_TRIPLE SB_BUILD_TRIPLE SB_TARGET_LIBS DEP_PREFIX SRC_openssl
set -eu

# Helpers the driver cannot hand over through the environment: a recipe is a
# separate process, so shell functions do not cross into it.
. "$SB_LIB_DIR/log.sh"
. "$SB_LIB_DIR/recipes.sh"


sb_dep_openssl

# --------------------------------------------------------------------- curl
cd "$SRC"

# The CA store is named, because curl's configure looks for one on the machine
# it runs on and gives up when cross-compiling. Left there, curl asks OpenSSL
# instead, and used to be told a directory that exists only where it was built.
# These are the conventional places on OpenEmbedded, OpenWrt and Debian alike;
# README-CURL says what to do on a box that has neither.
#
# Everything that would pull another library is off: no libidn2, no libpsl, no
# zstd, no brotli, no nghttp2. Each would need its own cross-build, and none
# earns that for fetching a file onto a set-top box.
./configure --build="$SB_BUILD_TRIPLE" --host="$SB_HOST_TRIPLE" \
	CC="$CC" CFLAGS="$CFLAGS" LDFLAGS="$LDFLAGS -L$DEP_PREFIX/lib" \
	CPPFLAGS="-I$DEP_PREFIX/include" \
	--with-openssl="$DEP_PREFIX" \
	--with-ca-bundle=/etc/ssl/certs/ca-certificates.crt \
	--with-ca-path=/etc/ssl/certs --with-ca-fallback \
	--disable-shared --enable-static \
	--without-libidn2 --without-libpsl --without-nghttp2 \
	--without-zstd --without-brotli --without-librtmp --without-zlib \
	--disable-ldap --disable-ldaps \
	LIBS="$SB_TARGET_LIBS" \
	>"$WORK/configure.log" 2>&1 \
	|| { sb_dump_log "$WORK/configure.log"; exit 1; }

# -XCClinker is libtool's escape hatch: pass the next flag straight to the
# linking compiler. It is needed because libtool eats a plain -static as one of
# its own options and then leaves it out of the command it generates -- the
# link came out with no -static at all and curl was dynamically linked, which
# the gate caught and a box would simply have refused to run. -all-static does
# not help either: with no shared libtool libraries in the link it is a no-op.
#
# It goes here rather than in configure, where libtool is not yet in play and
# the compiler sees the flag raw: the very first check fails with "C compiler
# cannot create executables".
make -j"$SB_JOBS" LDFLAGS="$LDFLAGS -XCClinker -static -L$DEP_PREFIX/lib" \
	>"$WORK/make.log" 2>&1 \
	|| { sb_dump_log "$WORK/make.log"; exit 1; }

BIN='src/curl'
[ -f "$BIN" ] || { printf 'curl binary was not produced\n' >&2; exit 1; }

mkdir -p "$OUT/bin"
cp "$BIN" "$OUT/bin/curl"
chmod 755 "$OUT/bin/curl"
[ -f COPYING ] && cp COPYING "$OUT/CURL-LICENSE"

{
	printf 'https is verified against /etc/ssl/certs/ca-certificates.crt. On a\n'
	printf 'box that has no such file, copy one over -- any Linux PC has it, and\n'
	printf 'https://curl.se/ca/cacert.pem is the same list -- and name it:\n\n'
	printf '  curl --cacert /path/to/cacert.pem https://...\n'
	printf '  export CURL_CA_BUNDLE=/path/to/cacert.pem     for good\n\n'
	printf -- '-k turns verification off, which makes https no safer than http.\n'
	printf 'Use it to prove that the CA store is the problem, not to live with\n'
	printf 'it. A box whose clock is wrong fails the same way: check date first.\n'
} > "$OUT/README-CURL"
exit 0
