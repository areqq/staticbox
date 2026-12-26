#!/bin/sh
# ci/check-updates.sh -- compare every pinned version with upstream's newest.
#
# Exits 1 when something is behind. These are static binaries: a fix in a
# library reaches nobody until this repository notices, and for a year nothing
# here did the noticing. .github/workflows/updates.yml runs it weekly.
#
# "Newest" is read from the project's own release listing, never from a
# third-party index. A listing that cannot be read is reported and counted as a
# failure, because silence would look like "up to date".
set -eu
HERE="$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)"
. "$HERE/deps.sh"

page() { curl -fsSL --retry 3 --max-time 60 "$1"; }
# Tags straight from git: no API, so no rate limit.
tags() { git ls-remote --tags --refs "https://github.com/$1" | sed 's|.*refs/tags/||'; }
newest() { sort -V | tail -1; }

# latest <name> -> the newest stable version
latest() {
	case "$1" in
	busybox)  page https://busybox.net/downloads/ | grep -oE 'busybox-[0-9.]+\.tar\.bz2' | sed 's/busybox-//; s/\.tar.*//' ;;
	croc)     tags schollz/croc | sed -n 's/^v\([0-9.]*\)$/\1/p' ;;
	curl)     tags curl/curl | sed -n 's/^curl-\([0-9]*\)_\([0-9]*\)_\([0-9]*\)$/\1.\2.\3/p' ;;
	dropbear) page https://matt.ucc.asn.au/dropbear/releases/ | grep -oE 'dropbear-20[0-9.]+\.tar\.bz2' | sed 's/dropbear-//; s/\.tar.*//' ;;
	dsvpn)    tags jedisct1/dsvpn | grep -xE '[0-9.]+' ;;
	ffmpeg)   page https://ffmpeg.org/releases/ | grep -oE 'ffmpeg-[0-9.]+\.tar\.xz' | sed 's/ffmpeg-//; s/\.tar.*//' ;;
	git)      tags git/git | sed -n 's/^v\([0-9.]*\)$/\1/p' ;;
	iperf3)   tags esnet/iperf | grep -xE '3\.[0-9.]+' ;;
	ncat|nmap) page https://nmap.org/dist/ | grep -oE 'nmap-[0-9.]+\.tar\.bz2' | sed 's/nmap-//; s/\.tar.*//' ;;
	openvpn)  tags OpenVPN/openvpn | sed -n 's/^v\([0-9.]*\)$/\1/p' ;;
	rsync)    tags RsyncProject/rsync | sed -n 's/^v\([0-9]*\.[0-9]*\.[0-9]*\)$/\1/p' ;;
	socat)    page http://www.dest-unreach.org/socat/download/ | grep -oE 'socat-1[0-9.]+\.tar\.gz' | sed 's/socat-//; s/\.tar.*//' ;;
	speedtest) tags showwin/speedtest-go | sed -n 's/^v\([0-9.]*\)$/\1/p' ;;
	strace)   tags strace/strace | sed -n 's/^v\([0-9.]*\)$/\1/p' ;;
	tcpdump)  tags the-tcpdump-group/tcpdump | sed -n 's/^tcpdump-\([0-9.]*\)$/\1/p' ;;
	wget)     page https://ftp.gnu.org/gnu/wget/ | grep -oE 'wget-1[0-9.]+\.tar\.gz' | sed 's/wget-//; s/\.tar.*//' ;;
	wireguard-go)    tags WireGuard/wireguard-go | grep -xE '0\.0\.20[0-9]+' ;;
	wireguard-tools) tags WireGuard/wireguard-tools | sed -n 's/^v\([0-9.]*\)$/\1/p' ;;
	# Long-term branches on purpose: a newer major is a decision, not an update.
	openssl)  tags openssl/openssl | sed -n 's/^openssl-\(3\.5\.[0-9]*\)$/\1/p' ;;
	mbedtls)  tags Mbed-TLS/mbedtls | sed -n 's/^mbedtls-\(3\.6\.[0-9]*\)$/\1/p' ;;
	zlib)     tags madler/zlib | sed -n 's/^v\([0-9.]*\)$/\1/p' ;;
	libssh2)  tags libssh2/libssh2 | sed -n 's/^libssh2-\([0-9.]*\)$/\1/p' ;;
	libpcap)  tags the-tcpdump-group/libpcap | sed -n 's/^libpcap-\([0-9.]*\)$/\1/p' ;;
	libcapng) tags stevegrubb/libcap-ng | sed -n 's/^v\([0-9.]*\)$/\1/p' ;;
	zig)      page https://ziglang.org/download/index.json | sed -n 's/^  "\([0-9.]*\)": {.*/\1/p' ;;
	go)       page 'https://go.dev/dl/?mode=json' | sed -n 's/.*"version": "go\([0-9.]*\)".*/\1/p' ;;
	*) return 1 ;;
	esac | newest
}

rc=0
check() {
	new="$(latest "$1" 2>/dev/null || true)"
	if [ -z "$new" ]; then
		printf '%-16s %-16s could not read upstream\n' "$1" "$2"; rc=1
	elif [ "$(printf '%s\n%s\n' "$2" "$new" | newest)" != "$2" ]; then
		printf '%-16s %-16s -> %s\n' "$1" "$2" "$new"; rc=1
	else
		printf '%-16s %-16s ok\n' "$1" "$2"
	fi
}
# The version inside a source URL: its last dotted number.
url_version() { printf '%s\n' "${1%% *}" | grep -oE '[0-9]+(\.[0-9]+)+' | tail -1; }

DEPS_SEEN=' '
for m in "$HERE"/packages/*/meta; do
	VERSION=''; DEPS=''; DEPS_full=''
	# shellcheck disable=SC1090
	. "$m"
	check "$(basename "$(dirname "$m")")" "$VERSION"
	for d in $DEPS ${DEPS_full:-}; do
		case "$DEPS_SEEN" in *" $d "*) continue ;; esac
		DEPS_SEEN="$DEPS_SEEN$d "
		[ "$d" = curl ] && continue   # the package above; test-deps.sh ties them
		eval "u=\$DEP_SOURCE_$d"
		# shellcheck disable=SC2154  # assigned by the eval
		check "$d" "$(url_version "$u")"
	done
done
check zig "$(sed -n 's/^SB_ZIG_VER=.*:-\([0-9.]*\)}.*/\1/p' "$HERE/lib/toolchain.sh")"
check go  "$(sed -n 's/^SB_GO_VER=.*:-\([0-9.]*\)}.*/\1/p' "$HERE/lib/toolchain.sh")"
exit "$rc"
