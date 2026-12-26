# lib/pack.sh -- package a built staging directory for release.
#
# Sourced, not executed. Requires lib/log.sh.
#
# Every tarball carries a MANIFEST. The reason is concrete: the directories
# this repo replaces are full of binaries named things like `nmap-noneon` that
# carry no record of which compiler, which flags or which source produced
# them. A binary found on a box a year from now has to be reproducible, and
# that means the answer travels with the binary rather than living in a build
# log that was thrown away.

# sb_pack <stage_dir> <out_dir> <pkg> <version> <revision> <target> <variant>
sb_pack() {
	sb__stage="$1"; sb__out="$2"; sb__pkg="$3"; sb__ver="$4"
	sb__rev="$5"; sb__tgt="$6"; sb__var="$7"

	[ -d "$sb__stage" ] || die "nothing staged at $sb__stage"

	sb__name="$sb__pkg-$sb__ver-$sb__tgt"
	[ -n "$sb__var" ] && sb__name="$sb__name-$sb__var"

	# The commit and its date rather than the wall clock: the same commit then
	# produces the same archive, byte for byte, which is what makes "was this
	# built from that" a question with an answer.
	sb__repo="${SB_LIB_DIR:?}/.."
	sb__commit="$(git -C "$sb__repo" rev-parse HEAD 2>/dev/null || echo unknown)"
	[ -z "$(git -C "$sb__repo" status --porcelain 2>/dev/null)" ] || sb__commit="$sb__commit-dirty"
	sb__epoch="${SOURCE_DATE_EPOCH:-$(git -C "$sb__repo" log -1 --format=%ct 2>/dev/null || echo 0)}"

	{
		printf 'package: %s\n'    "$sb__pkg"
		printf 'version: %s\n'    "$sb__ver"
		printf 'revision: %s\n'   "$sb__rev"
		printf 'target: %s\n'     "$sb__tgt"
		printf 'variant: %s\n'    "${sb__var:--}"
		printf 'toolchain: %s\n'  "${SB_TOOLCHAIN_ID:-${SB_BACKEND:-unknown}}"
		printf 'cflags: %s\n'     "${CFLAGS:-}"
		printf 'ldflags: %s\n'    "${LDFLAGS:-}"
		printf 'source: %s\n'     "${SB_SOURCE_URL:-unknown}"
		printf 'source_sha256: %s\n' "${SB_SOURCE_SHA:-unknown}"
		# One "dep: <name> <sha256> <url>" line per library linked in. When an
		# advisory names a version of OpenSSL, this is what answers whether
		# the binary on the box has it.
		[ -z "${SB_DEP_LINES:-}" ] || printf '%s\n' "$SB_DEP_LINES"
		printf 'staticbox_commit: %s\n' "$sb__commit"
		printf 'staticbox_date: %s\n' "$(date -u -d "@$sb__epoch" '+%Y-%m-%dT%H:%M:%SZ')"
		printf 'recipe: https://github.com/areqq/staticbox/tree/%s/packages/%s\n' "${sb__commit%-dirty}" "$sb__pkg"
	} > "$sb__stage/MANIFEST"

	mkdir -p "$sb__out"
	sb__tarball="$sb__out/$sb__name.tar.gz"
	rm -f "$sb__tarball"
	# Packed from inside the staging directory so the archive has no leading
	# path component of its own; install.sh unpacks into a directory it chose.
	#
	# Owned by root: these are unpacked by root, tar then restores the owner,
	# and the uid of a CI runner may belong to somebody on the device.
	tar cf "$sb__tarball.tmp" -C "$sb__stage" --sort=name --format=gnu \
		--owner=0 --group=0 --numeric-owner --mtime="@$sb__epoch" . \
		|| die "cannot create $sb__tarball"
	gzip -9nc "$sb__tarball.tmp" > "$sb__tarball" || die "cannot compress $sb__tarball"
	rm -f "$sb__tarball.tmp"
	( cd "$sb__out" && sha256sum "$sb__name.tar.gz" > "$sb__name.tar.gz.sha256" )

	printf '%s\n' "$sb__tarball"
}
