#!/bin/bash
# tests/functional.sh <dir with release tarballs> [target...]
#
# Does each tool do its job, on every architecture, under qemu-user? The gate
# in lib/verify.sh asks whether a binary is the right kind and starts. This
# asks curl to verify a certificate, dropbear to log in, rsync to transfer.
# build.yml runs it on every target before a release goes out.
# A curl that could not verify any https server passed the gate for months.
#
# Not part of run-all.sh: it needs built packages, qemu-user-static, openssl
# and python3 on the host, and takes about a minute. Everything stays on
# loopback. Targets run side by side, each on ports of its own.
#
#   OLD_KERNEL=1 tests/functional.sh <dir>
#
# runs the x86_64 builds natively instead, under strace, with every system call
# newer than Linux 2.6.32 answering ENOSYS and uname
# reporting 2.6. (OpenSSL reads the version to decide whether it may use
# /dev/urandom: refusing the calls alone fails programs that work on a box.) qemu-user cannot stand in for that:
# it hands calls to the kernel of this machine, where they work. Only the
# system calls are imitated, not the rest of an old kernel, and the 32-bit
# builds make some calls that x86_64 does not.
set -u
umask 022   # dropbear refuses keys under a group-writable directory
HERE="$(cd -- "$(dirname -- "$0")" && pwd)"
. "$HERE/../targets.sh"
[ $# -ge 1 ] || { echo "usage: functional.sh <dir with tarballs> [target...]" >&2; exit 2; }
DIST="$(cd -- "$1" && pwd)"; shift
TMP="$(mktemp -d)"
# dropbear checks every directory above authorized_keys and refuses a
# world-writable one, which rules /tmp out.
KEYS="$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME}/sb-functional-XXXXXX")"
trap 'kill $(jobs -p) 2>/dev/null; wait 2>/dev/null; rm -rf "$TMP" "$KEYS"' EXIT

# A CA, a server certificate it signed, and an https server using it.
(
	cd "$TMP" || exit 1
	openssl req -x509 -newkey rsa:2048 -nodes -keyout ca.key -out ca.pem -days 2 -subj '/CN=staticbox test CA'
	openssl req -newkey rsa:2048 -nodes -keyout srv.key -out srv.csr -subj '/CN=localhost'
	printf 'subjectAltName=DNS:localhost,IP:127.0.0.1\n' > ext
	openssl x509 -req -in srv.csr -CA ca.pem -CAkey ca.key -CAcreateserial -days 2 -extfile ext -out srv.pem
	cat srv.pem srv.key > both.pem
	mkdir www; head -c 300000 /dev/urandom > www/blob; cp www/blob www/second
	printf '<a href="blob">b</a> <a href="second">s</a>\n' > www/index.html
) >/dev/null 2>&1
cat > "$TMP/srv.py" <<'EOF'
import http.server, ssl, sys, os
os.chdir(sys.argv[1] + '/www')
s = http.server.ThreadingHTTPServer(('127.0.0.1', 0), http.server.SimpleHTTPRequestHandler)
c = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER); c.load_cert_chain(sys.argv[1] + '/both.pem')
s.socket = c.wrap_socket(s.socket, server_side=True)
open(sys.argv[1] + '/port.new', 'w').write(str(s.server_address[1]))
os.rename(sys.argv[1] + '/port.new', sys.argv[1] + '/port')
s.serve_forever()
EOF
python3 -I "$TMP/srv.py" "$TMP" >/dev/null 2>&1 &
for _ in $(seq 50); do [ -f "$TMP/port" ] && break; sleep 0.1; done
URL="https://localhost:$(cat "$TMP/port")"; export URL

# Added since 2.6.32, by name; strace ignores with "?" what it does not know.
NEWER='recvmmsg fanotify_init fanotify_mark prlimit64 name_to_handle_at open_by_handle_at
	clock_adjtime syncfs sendmmsg setns process_vm_readv process_vm_writev kcmp finit_module
	sched_setattr sched_getattr renameat2 seccomp getrandom memfd_create bpf execveat
	userfaultfd membarrier mlock2 copy_file_range preadv2 pwritev2 pkey_mprotect pkey_alloc
	pkey_free statx io_pgetevents rseq pidfd_send_signal io_uring_setup io_uring_enter
	io_uring_register pidfd_open clone3 close_range openat2 pidfd_getfd faccessat2
	process_madvise epoll_pwait2 mount_setattr landlock_create_ruleset futex_waitv fchmodat2'
NEWER="$(printf '?%s,' $NEWER)"; NEWER="${NEWER%,}"

run_target() {
	T="$1"; BASE="$2"; D="$TMP/$T"; mkdir -p "$D"; cd "$D" || return 1
	Q="$(sb_target_field "$T" qemu)"; C="$(sb_target_field "$T" qemu_cpu)"
	Q="$Q${C:+ -cpu $C}"
	# -D: strace sits aside and the program keeps the pid, so that kill reaches
	# it. In front, with -o, strace blocks SIGTERM and servers outlive the test.
	[ -z "${OLD_KERNEL:-}" ] || Q="setarch --uname-2.6 strace -D -f -qqq -o $D/injected -A -e trace=$NEWER -e signal=none -e inject=$NEWER:error=ENOSYS"
	# Every program starts through a wrapper, so one that starts another
	# works whether or not the host has binfmt handlers.
	b() { local p="$1" n="$2" v="${3:-}"
		local tb; tb="$(ls -t "$DIST/$p"-[0-9]*-"$T$v.tar.gz" 2>/dev/null | head -1)"
		[ -n "$tb" ] || return 1
		[ -d "$D/$p$v" ] || { mkdir "$D/$p$v"; tar xzf "$tb" -C "$D/$p$v"; }
		printf '#!/bin/sh\nexec %s %s "$@"\n' "$Q" "$D/$p$v/bin/$n" > "$D/run-$n$v"
		chmod 755 "$D/run-$n$v"; }
	r() { if [ "$2" = 0 ]; then echo "ok   $T: $1"; else echo "FAIL $T: $1"; fi; }
	skip() { echo "skip $T: $1 is not in $DIST"; }
	# up <port>: wait for a listener, read from /proc so as not to use it up.
	up() { local h; h="$(printf ':%04X' "$1")"
		for _ in $(seq 100); do grep -q "$h 0*:0000 0A" /proc/net/tcp /proc/net/tcp6 && return 0; sleep 0.1; done; return 1; }
	L='timeout 50'

	if b curl curl; then
		$L ./run-curl -sS --cacert "$TMP/ca.pem" -o c1 "$URL/blob"; cmp -s c1 "$TMP/www/blob"; r 'curl downloads over verified https' $?
		$L ./run-curl -sS -o /dev/null "$URL/blob" 2>/dev/null; case $? in 60|77) true ;; *) false ;; esac; r 'curl refuses an unknown CA' $?
		strings -a curl/bin/curl | grep -qx '/etc/ssl/certs/ca-certificates.crt'; r 'curl knows the device CA store' $?
	else skip curl; fi

	if b wget wget; then
		$L ./run-wget -q --ca-certificate="$TMP/ca.pem" -r -np -nH -P w "$URL/"; cmp -s w/second "$TMP/www/second"; r 'wget mirrors over verified https' $?
		$L ./run-wget -q -O /dev/null "$URL/blob" 2>/dev/null; [ $? = 5 ]; r 'wget refuses an unknown CA' $?
	else skip wget; fi

	if b git git; then
		( export HOME="$D" GIT_CONFIG_NOSYSTEM=1; G="$L ./run-git"
		  $G init -q repo && cp "$TMP/www/blob" repo/
		  cd repo 2>/dev/null && timeout 50 ../run-git add blob && timeout 50 ../run-git -c user.name=t -c user.email=t@example.org -c gc.auto=0 -c maintenance.auto=false commit -qm one \
			&& timeout 50 ../run-git fsck --strict 2>/dev/null && [ "$(timeout 50 ../run-git cat-file blob HEAD:blob | cksum)" = "$(cksum < "$TMP/www/blob")" ] )
		r 'git commits, checks and reads back' $?
		# No repository there, but an answer to the request means TLS verified.
		printf 'list\n' | GIT_SSL_CAINFO="$TMP/ca.pem" timeout 50 $Q git/libexec/git-core/git-remote-https o "$URL/none.git" 2>&1 | grep -q 'not found'; r 'git reaches a repository URL over verified https' $?
		printf 'list\n' | timeout 50 $Q git/libexec/git-core/git-remote-https o "$URL/none.git" 2>&1 | grep -qi 'certificate'; r 'git refuses an unknown CA' $?
	else skip git; fi

	if b dropbear dropbearmulti; then
		$L ./run-dropbearmulti dropbearkey -t ed25519 -f hk >/dev/null 2>&1
		$L ./run-dropbearmulti dropbearkey -t ed25519 -f id 2>/dev/null | grep '^ssh-' > ak
		mkdir -m 700 "$KEYS/$T"; cp ak "$KEYS/$T/authorized_keys"; chmod 600 "$KEYS/$T/authorized_keys"
		./run-dropbearmulti dropbear -F -E -r hk -p 127.0.0.1:$((BASE + 1)) -D "$KEYS/$T" >db.log 2>&1 & local dp=$!
		up $((BASE + 1)); local got; got="$($L ./run-dropbearmulti dbclient -y -y -i id -p $((BASE + 1)) "$(id -un)@127.0.0.1" 'echo in-$((40+2))' 2>dc.log </dev/null)"
		[ "$got" = in-42 ]; r 'dropbear logs in with a key and runs a command' $?
		kill $dp 2>/dev/null
	else skip dropbear; fi

	if b rsync rsync; then
		mkdir -p rs; cp "$TMP/www/blob" rs/; printf 'x' >> rs/blob
		$L ./run-rsync -a -z -e "$D/fakessh" --rsync-path="$D/run-rsync" "$TMP/www/" host:"$D/rs/" 2>/dev/null
		cmp -s rs/blob "$TMP/www/blob"; r 'rsync updates a tree through a remote shell' $?
	else skip rsync; fi

	if b socat socat; then
		./run-socat TCP-LISTEN:$((BASE + 2)),bind=127.0.0.1,reuseaddr,fork EXEC:cat >/dev/null 2>&1 & local sp=$!
		up $((BASE + 2)); [ "$(echo relay | $L ./run-socat -t 3 - TCP:127.0.0.1:$((BASE + 2)))" = relay ]; r 'socat relays' $?
		kill $sp 2>/dev/null
	else skip socat; fi

	if b ncat ncat; then
		./run-ncat -l --keep-open --sh-exec 'cat' 127.0.0.1 $((BASE + 3)) >/dev/null 2>&1 & local np=$!
		up $((BASE + 3)); # stdin stays open for the reply: the server side drops its child at EOF.
		[ "$( { echo netcat; sleep 3; } | $L ./run-ncat -i 8 127.0.0.1 $((BASE + 3)) 2>/dev/null)" = netcat ]; r 'ncat serves and connects' $?
		kill $np 2>/dev/null
	else skip ncat; fi

	if b iperf3 iperf3; then
		./run-iperf3 -s -1 -B 127.0.0.1 -p $((BASE + 4)) >/dev/null 2>&1 & local ip=$!
		up $((BASE + 4)); $L ./run-iperf3 -c 127.0.0.1 -p $((BASE + 4)) -n 1M -J 2>/dev/null | python3 -I -c 'import json,sys; sys.exit(json.load(sys.stdin)["end"]["sum_received"]["bytes"] < 500000)'; r 'iperf3 measures' $?
		kill $ip 2>/dev/null
	else skip iperf3; fi

	for v in -lean -full; do
		b nmap nmap $v || { [ $v = -full ] || skip nmap; continue; }
		$L ./run-nmap$v --datadir "nmap$v/share/nmap" -Pn -n -sT -p "${URL##*:}" 127.0.0.1 2>/dev/null | grep -q '/tcp *open'; r "nmap$v finds an open port" $?
		[ $v = -full ] || continue
		$L ./run-nmap$v --datadir "nmap$v/share/nmap" -Pn -n -sT -p "${URL##*:}" --script ssl-cert 127.0.0.1 2>/dev/null | grep -q 'commonName=localhost'; r 'nmap-full reads a certificate' $?
	done

	if b openvpn openvpn; then
		$L ./run-openvpn --genkey secret sk >/dev/null 2>&1; $L ./run-openvpn --test-crypto --secret sk --allow-deprecated-insecure-static-crypto --cipher AES-256-CBC >ov.log 2>&1; r 'openvpn passes its crypto self-test' $?
	else skip openvpn; fi

	if b wireguard-tools wg; then
		local k; k="$($L ./run-wg genkey)"; [ "$(printf %s "$k" | $L ./run-wg pubkey | wc -c)" = 45 ]; r 'wg derives a key' $?
	else skip wireguard-tools; fi

	if b tcpdump tcpdump; then
		# One hand-made UDP packet, 127.0.0.1:1234 -> 127.0.0.1:53.
		printf '\324\303\262\241\002\000\004\000\000\000\000\000\000\000\000\000\377\377\000\000\145\000\000\000\000\000\000\000\000\000\000\000\040\000\000\000\040\000\000\000\105\000\000\040\000\001\000\000\100\021\174\312\177\000\000\001\177\000\000\001\004\322\000\011\000\014\000\000abcd' > p.pcap
		$L ./run-tcpdump -n -r p.pcap 'udp port 9' 2>/dev/null | grep -q '127.0.0.1.1234 > 127.0.0.1.9'; r 'tcpdump filters and decodes a capture' $?
	else skip tcpdump; fi

	if b busybox busybox; then
		[ "$($L ./run-busybox sha256sum "$TMP/www/blob" | cut -d' ' -f1)" = "$(sha256sum "$TMP/www/blob" | cut -d' ' -f1)" ] \
			&& tar czf bb.tgz -C "$TMP" www && mkdir -p bb && $L ./run-busybox tar xzf bb.tgz -C bb && cmp -s bb/www/blob "$TMP/www/blob"; r 'busybox hashes and unpacks' $?
		$L ./run-busybox ash "$HERE/../install.sh" --help | grep -q 'staticbox installer'; r 'busybox ash runs the installer' $?
	else skip busybox; fi

	if b dsvpn dsvpn; then
		head -c 32 /dev/urandom > vk; $L ./run-dsvpn 2>&1 | grep -q DSVPN; r 'dsvpn starts' $?
	else skip dsvpn; fi

	if b croc croc; then
		mkdir -p cs cr; cp "$TMP/www/blob" cs/blob
		( cd cs && HOME="$D/cs" CROC_SECRET="1234-local-$T-test" exec timeout 50 ../run-croc --yes --ignore-stdin relay --host 127.0.0.1 --ports $((BASE + 5)),$((BASE + 6)),$((BASE + 7)) >/dev/null 2>&1 ) & local cp1=$!
		up $((BASE + 5)); up $((BASE + 6)); up $((BASE + 7))
		( cd cs && HOME="$D/cs" CROC_SECRET="1234-local-$T-test" exec timeout 50 ../run-croc --yes --ignore-stdin --relay 127.0.0.1:$((BASE + 5)) send --no-local blob >../cs.log 2>&1 ) & local cp2=$!
		sleep 3; ( cd cr && HOME="$D/cr" CROC_SECRET="1234-local-$T-test" timeout 45 ../run-croc --yes --ignore-stdin --relay 127.0.0.1:$((BASE + 5)) >../cr.log 2>&1 )
		cmp -s cr/blob "$TMP/www/blob"; r 'croc sends a file through a relay' $?
		kill $cp1 $cp2 2>/dev/null
	else skip croc; fi
	for p in speedtest wireguard-go; do
		if b $p $p; then $L ./run-$p --version 2>&1 | grep -qi "${p%-go}"; r "$p starts" $?; else skip $p; fi
	done
	if b ffmpeg ffmpeg; then
		$L ./run-ffmpeg -hide_banner -loglevel error -f lavfi -i sine=d=1 -f lavfi -i testsrc=size=64x64:rate=5:d=1 -c:v mpeg2video -c:a mp2 -f mpegts -y o.ts && $L ./run-ffmpeg -hide_banner -loglevel error -i o.ts -f null - ; r 'ffmpeg writes and reads a transport stream' $?
	else skip ffmpeg; fi
}

# rsync's "remote shell": drops the host name and runs the rest here.
TARGETS="${*:-$(sb_targets_enabled)}"
if [ -n "${OLD_KERNEL:-}" ]; then
	command -v strace >/dev/null && command -v setarch >/dev/null || { echo 'functional.sh: OLD_KERNEL needs strace and setarch' >&2; exit 2; }
	# Prove the imitation first, or a pass would mean nothing.
	setarch --uname-2.6 strace -qqq -o /dev/null -e inject=getrandom:error=ENOSYS \
		python3 -I -c 'import os, sys
try: os.getrandom(1)
except OSError: sys.exit(not os.uname().release.startswith("2.6."))
sys.exit(1)' || { echo 'functional.sh: cannot imitate an old kernel here' >&2; exit 2; }
	TARGETS=x86_64
fi
# A block of ports nobody is listening in, below the range that the kernel
# hands out for outgoing connections. Where to start looking differs from run to
# run, so that two at once do not settle on the same one.
PORTS=''
for i in $(seq 0 59); do
	p=$((20000 + ($$ + i) % 60 * 200))
	ss -ltnH | awk -v a="$p" '{n = split($4, x, ":"); if (x[n] >= a && x[n] < a + 200) bad = 1} END {exit bad}' && { PORTS=$p; break; }
done
[ -n "$PORTS" ] || { echo 'functional.sh: no free block of ports' >&2; exit 2; }
n=0; pids=''
for t in $TARGETS; do
	mkdir -p "$TMP/$t"
	printf '#!/bin/sh\nshift; exec sh -c "$*"\n' > "$TMP/$t/fakessh"; chmod 755 "$TMP/$t/fakessh"
	run_target "$t" $((PORTS + n * 20)) > "$TMP/$t.log" 2>"$TMP/$t.err" & pids="$pids $!"
	n=$((n + 1))
	# Four at a time: enough to finish in about a minute, without starving the
	# emulated programs into their own time limits.
	# Never a bare "wait": that would wait for the https server too, forever.
	[ $((n % 4)) -ne 0 ] || { wait $pids; pids=''; }
done
[ -z "$pids" ] || wait $pids
for t in $TARGETS; do cat "$TMP/$t.log"; done
if [ -n "${OLD_KERNEL:-}" ]; then
	echo "refused:$(grep -oE '[a-z_0-9]+\(.*INJECTED' "$TMP/x86_64/injected" 2>/dev/null | sed 's/(.*//' | sort | uniq -c | awk '{printf " %s(%s)", $2, $1}')"
fi
if [ -n "${KEEP:-}" ]; then cp -r "$TMP" "$KEEP"; fi
! grep -h '^FAIL' "$TMP"/*.log >/dev/null
