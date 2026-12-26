#!/bin/sh
# ci/release-sources.sh <package> <file.tar> -- everything its binaries came from.
#
# Most of what is packaged here is GPL, LGPL or, for nmap, the NPSL, which has
# the GPL's terms on this point: whoever hands out the binary offers the source
# from the same place. A link to upstream is not that, and upstreams move. So a
# release carries the pinned archives, checked by the same checksums as the
# build, with the recipe, the patches and the build system around them.
#
# .tar and not .tar.gz: that is what install.sh recognises a binary by, and
# everything inside is compressed already.
set -eu
HERE="$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)"
PKG_NAME="${1:?usage: release-sources.sh <package> <file.tar>}"
DEST="${2:?usage: release-sources.sh <package> <file.tar>}"
META="$HERE/packages/$PKG_NAME/meta"
[ -f "$META" ] || { printf 'release-sources: no package %s\n' "$PKG_NAME" >&2; exit 1; }

. "$HERE/lib/log.sh"
. "$HERE/lib/fetch.sh"
SOURCE=''; SHA256=''; DEPS=''; VARIANTS=''
. "$HERE/deps.sh"
# shellcheck disable=SC1090
. "$META"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
TREE="$TMP/$PKG_NAME-$VERSION-r${REVISION:-1}-sources"
mkdir -p "$TREE/packages"

sb_fetch "$SOURCE" "$SHA256" "$TREE/.cache/src" "$TMP/unpacked"
all="$DEPS"
for v in $VARIANTS; do
	extra=''; eval "extra=\${DEPS_$v:-}"; all="$all $extra"
done
for dep in $all; do
	url=''; sha=''
	eval "url=\${DEP_SOURCE_$dep:-}; sha=\${DEP_SHA256_$dep:-}"
	[ -n "$url" ] || die "no source is known for $dep"
	sb_fetch "$url" "$sha" "$TREE/.cache/src" "$TMP/unpacked"
done
# The archives sit where the build looks for them: unpack this, run
# ./build <package>, and only the compiler is downloaded.
cp -R "$HERE/build" "$HERE/targets.sh" "$HERE/deps.sh" "$HERE/lib" "$HERE/LICENSE" "$TREE/"
cp -R "$HERE/packages/$PKG_NAME" "$TREE/packages/"
tar cf "$DEST" -C "$TMP" "$(basename "$TREE")"
