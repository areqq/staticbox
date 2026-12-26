#!/bin/sh
# Shared library pins: every dep a meta names can be resolved, nothing keeps a
# private copy of a shared one, and a release tag cannot lie about its version.
set -u
HERE="$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)"
. "$HERE/lib.sh"
ROOT="$HERE/.."

# Assigned by the files sourced below, or by eval.
# shellcheck disable=SC1090,SC2154
for m in "$ROOT"/packages/*/meta; do
	p="$(basename "$(dirname "$m")")"
	bad="$(
		. "$ROOT/deps.sh"
		DEPS=''; DEPS_full=''; SHA256=''
		. "$m"
		printf '%s' "$SHA256" | grep -qxE '[0-9a-f]{64}' || printf 'SHA256 '
		for d in $DEPS $DEPS_full; do
			eval "u=\${DEP_SOURCE_$d:-}; s=\${DEP_SHA256_$d:-}"
			[ -n "$u" ] || printf '%s:source ' "$d"
			printf '%s' "$s" | grep -qxE '[0-9a-f]{64}' || printf '%s:sha ' "$d"
		done
	)"
	assert_eq "$p: every source is pinned" "$bad" ''
done
assert_eq 'no meta overrides a shared pin' \
	"$(grep -lE '^DEP_[A-Z0-9]+_(openssl|zlib|curl)=' "$ROOT"/packages/*/meta)" ''
# git links the libcurl that packages/curl ships, or one of them is forgotten.
# shellcheck disable=SC2154
assert_eq 'git and curl use one curl' \
	"$(. "$ROOT/deps.sh"; printf '%s' "$DEP_SHA256_curl")" \
	"$(. "$ROOT/packages/curl/meta"; printf '%s' "$SHA256")"

TAG="$(. "$ROOT/packages/wireguard-go/meta"; printf 'wireguard-go-v%s-r%s' "$VERSION" "$REVISION")"
assert_eq 'a true tag names its package' "$(sh "$ROOT/ci/check-tag.sh" "$TAG" 2>/dev/null)" 'wireguard-go'
assert_fails sh "$ROOT/ci/check-tag.sh" "$TAG-x"
assert_fails sh "$ROOT/ci/check-tag.sh" 'curl-v0.0.1-r1'
assert_fails sh "$ROOT/ci/check-tag.sh" 'nosuch-v1.0-r1'
assert_fails sh "$ROOT/ci/matrix.sh" nosuch
assert_fails env SB_WORK_DIR=/nonexistent sh "$ROOT/build" nmap x86_64 --variant ful

report test-deps
