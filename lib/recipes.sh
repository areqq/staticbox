# lib/recipes.sh -- cross-builds of the libraries more than one recipe needs.
#
# Sourced by a recipe, which is a process of its own and so cannot be handed
# these as functions. Requires lib/log.sh and the environment ./build exports.
#
# Each sb_dep_<name> leaves headers and a static archive in $DEP_PREFIX. The
# result is kept in $SB_DEP_CACHE, because OpenSSL is minutes of compiling per
# target and four packages want the same one.

# sb__dep_key <name> <source sha> -> a directory name that changes whenever
# anything that shapes the result does: the source, the target's flags, the
# compiler, or this file.
sb__dep_key() {
	printf '%s-%s-%s\n' "$1" "$TARGET" "$(
		{ printf '%s\n' "$2" "$SB_TOOLCHAIN_ID" "$CFLAGS"; cat "$SB_LIB_DIR/recipes.sh"; } \
			| sha256sum | cut -c1-16)"
}

# sb__dep_install <staged tree> -- copy into $DEP_PREFIX, and point the
# pkg-config files there: they were written for the neutral prefix below.
sb__dep_install() {
	mkdir -p "$DEP_PREFIX"
	cp -R "$1/usr/local/." "$DEP_PREFIX/"
	for sb__pc in "$DEP_PREFIX"/lib/pkgconfig/*.pc; do
		[ -f "$sb__pc" ] || continue
		sed -i "s|/usr/local|$DEP_PREFIX|g" "$sb__pc"
	done
}

# sb__dep <name> <source sha> <build function>
#
# The driver hands every build an empty $DEP_PREFIX, and a fresh stage
# directory is made here by name, so there is never an old one to clear.
sb__dep() {
	sb__kept="$SB_DEP_CACHE/$(sb__dep_key "$1" "$2")"
	if [ ! -d "$sb__kept" ]; then
		mkdir -p "$SB_DEP_CACHE"
		sb__tree="$(mktemp -d "$SB_DEP_CACHE/tmp-$1-XXXXXX")"
		"$3" "$sb__tree" || {
			sb_dump_log "$WORK/$1-make.log"; sb_dump_log "$WORK/$1-configure.log"
			die "$1 did not build for $TARGET"; }
		# Into place in one step, so an interrupted build is never mistaken
		# for a finished one. When another build got there first, the tree
		# just made is as good and is the one used.
		if mv -T "$sb__tree" "$sb__kept" 2>/dev/null; then :; else sb__kept="$sb__tree"; fi
	fi
	sb__dep_install "$sb__kept"
}

# zlib's hand-written configure takes no --host: it reads CC, AR and RANLIB
# from the environment and compiles its probes with them, which is enough to
# cross-build. --static skips the shared object, which would fail to link
# against the non-PIC static CRT anyway.
#
# The bodies below chain with && rather than trust `set -e`: they are called on
# the left of a ||, and there the shell ignores -e all the way down.
sb__build_zlib() (
	# shellcheck disable=SC2154  # exported by the driver, from meta's DEPS
	cd "$SRC_zlib" &&
	CC="$CC" AR="$AR" RANLIB="$RANLIB" CFLAGS="$CFLAGS" \
		./configure --static --prefix=/usr/local >"$WORK/zlib-configure.log" 2>&1 &&
	make -j"$SB_JOBS" >"$WORK/zlib-make.log" 2>&1 &&
	make install DESTDIR="$1" >>"$WORK/zlib-make.log" 2>&1
)

# OpenSSL. What is not obvious, each learned from a failure:
#
#  * Configured through CC, not --cross-compile-prefix. The prefix option makes
#    its own "<triple>-gcc" and calls that, bypassing the compiler wrapper --
#    on MIPS that left every object at the toolchain's default r2, an illegal
#    instruction on the r1 parts this targets.
#  * CFLAGS and friends unset, then given as arguments: Configure would
#    otherwise mix the environment's into its own.
#  * build_libs and install_dev, never install_sw. The openssl application is
#    not wanted and does not link on MIPS32.
#  * no-threads: the threading layer calls __atomic_is_lock_free and
#    __atomic_fetch_or_8, which on MIPS32 live in libatomic. Everything here
#    drives OpenSSL from one thread.
#  * The prefix is a neutral /usr/local with DESTDIR, because OpenSSL compiles
#    it into the binary, and --openssldir is /etc/ssl because that is where it
#    looks for CA certificates. Both used to be the staging directory, so the
#    released curl looked for its CAs under /home/runner/work and could verify
#    nothing at all.
#
# What is switched off is what no program here calls: message formats and
# protocols that are not TLS (CMS, CMP, timestamping, QUIC), national and
# retired ciphers, binary curves. OpenSSL reaches much of it through tables, so
# --gc-sections cannot tell that it is dead. It is not only size on a device
# whose /tmp is RAM: two of the three High advisories that the 3.0.16 here had
# collected were in CMS and PKCS#7. DTLS stays, because nmap speaks it; so does
# the legacy provider, which nmap's SMB scripts need for MD4.
#
# The assembly is used where it is safe: 64-bit parts, and the ARM target that
# is allowed NEON. linux-armv4 carries NEON code behind a run-time check, which
# is harmless on a device but indistinguishable from a real mistake to the ISA
# gate, so the armv7 baseline stays with plain C, as do armv5 and MIPS.
sb__build_openssl() (
	case "$TARGET" in
		x86_64)     sb__ot='linux-x86_64' ;;
		aarch64)    sb__ot='linux-aarch64' ;;
		armv7-neon) sb__ot='linux-armv4' ;;
		*)          sb__ot='linux-generic32' ;;
	esac
	sb__off='no-aria no-camellia no-seed no-idea no-sm2 no-sm3 no-sm4 no-gost
		no-mdc2 no-whirlpool no-slh-dsa no-argon2 no-siv no-ocb no-ec2m
		no-cms no-cmp no-ts no-ct no-srp no-srtp no-quic no-sctp no-comp
		no-rfc3779 no-ssl-trace'
	unset CFLAGS CXXFLAGS CPPFLAGS LDFLAGS
	# shellcheck disable=SC2086,SC2154  # a list of options; exported by the driver, from meta's DEPS
	cd "$SRC_openssl" &&
	# By bare name, with the wrappers first on PATH: OpenSSL compiles the
	# command it was built with into the library.
	PATH="${CC%/*}:$PATH" && export PATH &&
	./Configure "$sb__ot" no-shared no-dso no-engine no-tests no-async \
		no-threads no-apps $sb__off \
		--prefix=/usr/local --libdir=lib --openssldir=/etc/ssl \
		CC=cc AR=ar RANLIB=ranlib \
		CFLAGS='-O2 -ffunction-sections -fdata-sections' \
		>"$WORK/openssl-configure.log" 2>&1 &&
	make -j"$SB_JOBS" build_libs >"$WORK/openssl-make.log" 2>&1 &&
	make install_dev DESTDIR="$1" >>"$WORK/openssl-make.log" 2>&1
)

# shellcheck disable=SC2154  # DEP_SHA256_* are exported by the driver
sb_dep_zlib()    { sb__dep zlib    "$DEP_SHA256_zlib"    sb__build_zlib; }
# shellcheck disable=SC2154
sb_dep_openssl() { sb__dep openssl "$DEP_SHA256_openssl" sb__build_openssl; }

# sb_go_licenses <output file> -- the licence of every module compiled in. A Go
# binary carries its whole dependency tree, and those licences ask for their
# text to travel with it. Takes the build's tags as further arguments, because
# they decide which modules those are.
sb_go_licenses() {
	sb__lout="$1"; shift
	"$GO" list -deps "$@" -f '{{with .Module}}{{if not .Main}}{{.Path}} {{.Version}} {{.Dir}}{{end}}{{end}}' . \
		| sort -u | while read -r sb__mod sb__mver sb__mdir; do
			for sb__lic in "$sb__mdir"/LICEN[CS]E* "$sb__mdir"/COPYING* "$sb__mdir"/NOTICE*; do
				[ -f "$sb__lic" ] || continue
				printf '==== %s %s: %s\n\n' "$sb__mod" "$sb__mver" "$(basename "$sb__lic")"
				cat "$sb__lic"; printf '\n'
			done
		done > "$sb__lout"
}
