#!/bin/sh
# wget recipe. Compiles only: the driver has already fetched, verified and
# unpacked wget, zlib and OpenSSL.
#
# Given: TARGET VARIANT SRC WORK OUT CC CXX AR RANLIB STRIP CFLAGS CXXFLAGS
#        LDFLAGS SB_HOST_TRIPLE SB_BUILD_TRIPLE SB_TARGET_LIBS DEP_PREFIX
#        SRC_zlib SRC_openssl
set -eu

# Helpers the driver cannot hand over through the environment: a recipe is a
# separate process, so shell functions do not cross into it.
. "$SB_LIB_DIR/log.sh"
. "$SB_LIB_DIR/recipes.sh"


# wget asks OpenSSL for its default verify paths, and gets the --openssldir it
# was built with: /etc/ssl, see lib/recipes.sh.
sb_dep_zlib
sb_dep_openssl

# --------------------------------------------------------------------- wget
cd "$SRC"

# Everything switched off would need its own cross-build and none of it earns
# that for fetching files onto a set-top box:
#
#   --without-libpsl    public-suffix matching for cookies. A list that goes
#                       stale, a library to build, for a downloader.
#   --without-libuuid   only used to stamp UUIDs into WARC archive files.
#   --without-cares     asynchronous DNS. wget here resolves one host at a
#                       time and musl's resolver is already doing that.
#   --without-metalink  needs libmetalink and gpgme.
#   --disable-pcre*     the regex filters for -A/-R. wget's own globbing
#                       covers what anyone does on a box.
#   --disable-nls       no translations, no libintl to cross-build, and one
#                       locale on the device anyway.
#   --disable-iri       internationalised URLs, via libidn2. This one is not
#                       merely unwanted, it actively breaks the build: wget
#                       asks pkg-config for libidn2 and pkg-config answers for
#                       the *build host*, so configure enables IRI support and
#                       the cross compile then dies on a missing idn2.h. Off is
#                       also what packages/curl does, for the same reason a
#                       non-ASCII domain name is not something these boxes
#                       fetch from.
#
# zlib stays on: it is already built above for nothing extra, and it is what
# lets wget accept a gzip-encoded response rather than refusing it.
./configure --build="$SB_BUILD_TRIPLE" --host="$SB_HOST_TRIPLE" \
	CC="$CC" CFLAGS="$CFLAGS" LDFLAGS="$LDFLAGS -L$DEP_PREFIX/lib" \
	CPPFLAGS="-I$DEP_PREFIX/include" \
	--with-ssl=openssl --with-libssl-prefix="$DEP_PREFIX" \
	--with-zlib \
	--without-libpsl --without-libuuid --without-cares --without-metalink \
	--disable-pcre --disable-pcre2 --disable-nls --disable-iri \
	LIBS="$SB_TARGET_LIBS" \
	>"$WORK/configure.log" 2>&1 \
	|| { sb_dump_log "$WORK/configure.log"; exit 1; }

# wget compiles its own compile and link commands in, to print them under
# --version. Here that is a page of paths on the build machine; the flags that
# mean something are in the MANIFEST.
sed -i -e "s|'\$(COMPILE)'|see MANIFEST|" \
	-e "s|'\$(CCLD) \$(AM_CFLAGS) \$(CFLAGS) .*|see MANIFEST\";' \\\\|" \
	-e '/^	\$(AM_LDFLAGS) \$(LDFLAGS) \$(LIBS) \$(wget_LDADD)/d' src/Makefile

make -j"$SB_JOBS" >"$WORK/make.log" 2>&1 \
	|| { sb_dump_log "$WORK/make.log"; exit 1; }

BIN='src/wget'
[ -f "$BIN" ] || { printf 'wget binary was not produced\n' >&2; exit 1; }

mkdir -p "$OUT/bin"
cp "$BIN" "$OUT/bin/wget"
chmod 755 "$OUT/bin/wget"
[ -f COPYING ] && cp COPYING "$OUT/WGET-LICENSE"

{
	printf 'What this has that curl does not: recursion.\n\n'
	printf '  wget -m -k -p https://example.com/       mirror a site\n'
	printf '  wget -c https://example.com/big.iso      resume a partial file\n\n'
	printf 'TLS verification uses the CA store at /etc/ssl, which is where\n'
	printf 'these devices keep one if they keep one at all. When the box has\n'
	printf 'none, wget says it cannot verify and stops. Point it at a bundle:\n\n'
	printf '  wget --ca-certificate=/path/to/ca-bundle.crt https://...\n\n'
	printf 'Turning verification off entirely is --no-check-certificate. That\n'
	printf 'makes https no safer than http, so use it to prove a problem is\n'
	printf 'the CA store and not to live with it.\n'
} > "$OUT/README-WGET"
exit 0
