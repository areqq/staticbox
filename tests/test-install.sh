#!/bin/sh
# The installer end to end, offline: a fake curl on PATH serves a release list
# and tarballs from a directory. What is under test is everything between "this
# is the device" and "these files are on disk" -- the part that once offered
# NEON binaries to boxes without NEON, because `armv7-neon` also matches a
# pattern looking for `armv7` followed by a variant.
set -u
HERE="$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)"
. "$HERE/lib.sh"
INSTALL="$HERE/../install.sh"

TMP="${TMPDIR:-/tmp}/sb-install-test.$$"
rm -rf "$TMP"; mkdir -p "$TMP/bin" "$TMP/srv"
trap 'rm -rf "$TMP"' EXIT

cat > "$TMP/bin/curl" <<'FAKE'
#!/bin/sh
# curl -fsSL [-o OUT] URL, served from $SB_TEST_SRV
out=''
while [ $# -gt 0 ]; do
	case "$1" in -o) shift; out="$1" ;; -*) : ;; *) url="$1" ;; esac
	shift
done
case "$url" in *'/releases?'*) f="$SB_TEST_SRV/list" ;; *) f="$SB_TEST_SRV/${url##*/}" ;; esac
[ -f "$f" ] || exit 22
if [ -n "$out" ]; then cp "$f" "$out"; else cat "$f"; fi
FAKE
chmod 755 "$TMP/bin/curl"
export SB_TEST_SRV="$TMP/srv"

# Each fake binary holds its own asset name, so what landed is what was chosen.
asset() {
	mkdir -p "$TMP/stage/bin"
	printf '%s\n' "$1" > "$TMP/stage/bin/${1%%-*}"
	tar czf "$TMP/srv/$1.tar.gz" -C "$TMP/stage" .
	( cd "$TMP/srv" && sha256sum "$1.tar.gz" > "$1.tar.gz.sha256" )
	rm -rf "$TMP/stage"
	printf '"browser_download_url": "https://x/dl/t/%s.tar.gz"\n' "$1" >> "$TMP/srv/list"
}
# The baseline deliberately comes first for curl and last for nmap: the choice
# must not depend on the order GitHub happens to list assets in.
asset curl-8.24.0-armv7
asset curl-8.24.0-armv7-neon
asset curl-8.24.0-armv5
asset nmap-7.993-armv7-neon-full
asset nmap-7.993-armv7-neon-lean
asset nmap-7.993-armv7-lean
asset nmap-7.993-armv5-lean
asset croc-11.7.5-armv7
asset croc-11.7.5-armv5
asset curl-8.18.0-armv7
asset curl-8.18.0-armv7-neon

cpu() { printf 'Features\t: %s\n' "$1" > "$TMP/cpuinfo"; }
run() { PATH="$TMP/bin:$PATH" SB_FAKE_UNAME="${UNAME:-armv7l}" sh "$INSTALL" \
	--cpuinfo "$TMP/cpuinfo" --dir "$TMP/dest" "$@"; }
got() { cat "$TMP/dest/$1/bin/$1" 2>/dev/null; }

# ---- no NEON
cpu 'half thumb fastmult vfp edsp vfpv3 vfpv3d16'
LIST="$(run --list)"
case "$LIST" in
	*neon-*|*'(neon'*) fail 'a box without NEON is never offered a NEON build' ;;
	*) pass 'a box without NEON is never offered a NEON build' ;;
esac
assert_eq 'one line per package' "$(printf '%s\n' "$LIST" | grep -c '^ *[0-9]*) ')" '3'
run --all >/dev/null 2>&1
assert_eq '--all takes the baseline curl' "$(got curl)" 'curl-8.24.0-armv7'
assert_eq '--all takes the baseline nmap' "$(got nmap)" 'nmap-7.993-armv7-lean'
rm -rf "$TMP/dest"

# ---- NEON
cpu 'half thumb fastmult vfp edsp neon vfpv3 vfpv4'
OUT="$(run --all 2>&1)"
assert_eq 'NEON box takes the neon curl'     "$(got curl)" 'curl-8.24.0-armv7-neon'
assert_eq 'NEON box degrades to armv7'       "$(got croc)" 'croc-11.7.5-armv7'
assert_eq '--all takes one variant, full'    "$(got nmap)" 'nmap-7.993-armv7-neon-full'
assert_eq 'and reports it once' \
	"$(printf '%s\n' "$OUT" | grep -c 'nmap/bin/nmap .*bytes')" '1'
rm -rf "$TMP/dest"

# ---- no FPU at all: a hard-float build would trap on the first VFP opcode
cpu 'half thumb fastmult edsp'
run curl >/dev/null 2>&1
assert_eq 'ARMv7 without an FPU takes armv5' "$(got curl)" 'curl-8.24.0-armv5'
rm -rf "$TMP/dest"

# ---- failures
cpu 'vfp vfpv3'
run curl >/dev/null 2>&1
mv "$TMP/srv/curl-8.24.0-armv7.tar.gz.sha256" "$TMP/keep"
assert_fails run curl
assert_eq 'no checksum: the installed copy survives' "$(got curl)" 'curl-8.24.0-armv7'
mv "$TMP/keep" "$TMP/srv/curl-8.24.0-armv7.tar.gz.sha256"

printf 'junk\n' > "$TMP/srv/curl-8.24.0-armv7.tar.gz"
assert_fails run curl
assert_eq 'wrong checksum: the installed copy survives' "$(got curl)" 'curl-8.24.0-armv7'
( cd "$TMP/srv" && sha256sum curl-8.24.0-armv7.tar.gz > curl-8.24.0-armv7.tar.gz.sha256 )
assert_fails run curl
assert_eq 'corrupt archive: the installed copy survives' "$(got curl)" 'curl-8.24.0-armv7'
assert_eq 'failures leave nothing else behind' "$(ls -A "$TMP/dest")" 'curl'

assert_fails run croc nosuchpackage
assert_eq 'the valid name is still installed' "$(got croc)" 'croc-11.7.5-armv7'

report test-install
