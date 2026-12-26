#!/bin/sh
# ci/check-tag.sh <tag> -- a release tag must say what will really be built.
#
# Prints the package name. The tag is <pkg>-v<VERSION>-r<REVISION>, and meta
# decides what is compiled, so a tag that disagrees with it would publish one
# version under the name of another.
set -eu
HERE="$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)"
TAG="${1:?usage: check-tag.sh <tag>}"
PKG_NAME="${TAG%%-v[0-9]*}"
META="$HERE/packages/$PKG_NAME/meta"
[ -f "$META" ] || { printf 'check-tag: %s names no package here\n' "$TAG" >&2; exit 1; }
VERSION=''; REVISION='1'
# shellcheck disable=SC1090
. "$META"
WANT="$PKG_NAME-v$VERSION-r$REVISION"
[ "$TAG" = "$WANT" ] || {
	printf 'check-tag: the tag is %s, but meta says %s\n' "$TAG" "$WANT" >&2; exit 1; }
printf '%s\n' "$PKG_NAME"
