#!/bin/sh
# nmap recipe. Compiles only: the driver has already fetched, verified and
# unpacked nmap and, for the full variant, OpenSSL and libssh2.
#
# Given: TARGET VARIANT SRC WORK OUT CC CXX AR RANLIB STRIP CFLAGS CXXFLAGS
#        LDFLAGS SB_HOST_TRIPLE SB_BUILD_TRIPLE DEP_PREFIX SRC_openssl SRC_libssh2
#
# Every workaround below is here because the build failed without it. They are
# spelled out rather than summarised, because each one cost a debugging session
# and the failure mode never names the cause.
set -eu

# Helpers the driver cannot hand over through the environment: a recipe is a
# separate process, so shell functions do not cross into it.
. "$SB_LIB_DIR/log.sh"
. "$SB_LIB_DIR/recipes.sh"


# MIPS32's missing 64-bit atomics come from the toolchain as SB_TARGET_LIBS
# (-latomic there), passed as LIBS so autoconf places it after the objects.
EXTRA_LIBS="$SB_TARGET_LIBS"

CONF_CRYPTO='--without-openssl --without-libssh2'
NMAP_CPPFLAGS=''
NMAP_LDFLAGS="$LDFLAGS"

# SRC_openssl and SRC_libssh2 are exported by the driver for the deps declared
# in meta, which the linter has no way to see.
# shellcheck disable=SC2154
if [ "$VARIANT" = 'full' ]; then
	sb_dep_openssl

	# ---------------------------------------------------------- libssh2
	( cd "$SRC_libssh2"
	  ./configure --build="$SB_BUILD_TRIPLE" --host="$SB_HOST_TRIPLE" --prefix="$DEP_PREFIX" \
		--disable-shared --enable-static --disable-examples-build \
		--with-crypto=openssl --with-libssl-prefix="$DEP_PREFIX" \
		CC="$CC" CFLAGS="$CFLAGS -I$DEP_PREFIX/include" LDFLAGS="-L$DEP_PREFIX/lib" \
		>"$WORK/libssh2-configure.log" 2>&1
	  make -j"$SB_JOBS" >"$WORK/libssh2-make.log" 2>&1
	  make install >>"$WORK/libssh2-make.log" 2>&1 ) \
		|| { sb_dump_log "$WORK/libssh2-make.log"; sb_dump_log "$WORK/libssh2-configure.log"; exit 1; }

	CONF_CRYPTO="--with-openssl=$DEP_PREFIX --with-libssh2=$DEP_PREFIX"
	NMAP_CPPFLAGS="-I$DEP_PREFIX/include"
	NMAP_LDFLAGS="$LDFLAGS -L$DEP_PREFIX/lib"
fi

# ------------------------------------------------------------------- nmap
cd "$SRC"

# libpcap's configure probes the running kernel's version, which says nothing
# about the target's. ac_cv_linux_vers=2 skips that test.
export CPPFLAGS="$NMAP_CPPFLAGS"
export LDFLAGS="$NMAP_LDFLAGS"
export LIBS="$EXTRA_LIBS"
export ac_cv_linux_vers=2

# shellcheck disable=SC2086  # $CONF_CRYPTO is two options, not one word
./configure --build="$SB_BUILD_TRIPLE" --host="$SB_HOST_TRIPLE" \
	$CONF_CRYPTO \
	--without-zenmap --without-ndiff --without-nping --without-ncat \
	--with-libpcap=included --with-liblua=included --with-libpcre=included \
	--with-libdnet=included --with-libz=included --without-subversion \
	>"$WORK/configure.log" 2>&1 \
	|| { sb_dump_log "$WORK/configure.log"; exit 1; }

# The bundled libz and libpcap build a shared object as well as the archive.
# Under -static that shared link fails on the non-PIC static CRT:
#   crtbeginT.o: dangerous relocation ... recompile with -fPIC
# nmap links the archives, so the shared targets are simply dropped.
sed -i 's/^all: static.*/all: static/'            libz/Makefile
sed -i 's/^all: libpcap.a shared/all: libpcap.a/' libpcap/Makefile

make -j"$SB_JOBS" >"$WORK/make.log" 2>&1 \
	|| { sb_dump_log "$WORK/make.log"; exit 1; }

[ -f nmap ] || { printf 'nmap binary was not produced\n' >&2; exit 1; }

mkdir -p "$OUT/bin"
cp nmap "$OUT/bin/nmap"
chmod 755 "$OUT/bin/nmap"

# nmap is useless without its data files: the service probes, the OS
# fingerprints and the NSE scripts all live outside the binary. So does
# nse_main.lua, the script engine itself: without it every --script, -sC and -A
# ends in "could not locate nse_main.lua".
mkdir -p "$OUT/share/nmap"
for f in nmap-services nmap-protocols nmap-rpc nmap-mac-prefixes \
	nmap-os-db nmap-service-probes nse_main.lua; do
	cp "$f" "$OUT/share/nmap/"
done
[ -d scripts ] && cp -r scripts "$OUT/share/nmap/"
[ -d nselib ] && cp -r nselib "$OUT/share/nmap/"
[ -f LICENSE ] && cp LICENSE "$OUT/NMAP-LICENSE"

{
	printf 'nmap looks for its data files in a compiled-in prefix.\n'
	printf 'Point it at the bundled copy instead:\n\n'
	printf '  nmap --datadir /path/to/share/nmap ...\n'
} > "$OUT/DATADIR"
exit 0
