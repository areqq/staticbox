#!/bin/sh
# staticbox installer -- work out what this device is, show what can be put on
# it, and put the chosen things in /tmp.
#
#   wget -qO- https://raw.githubusercontent.com/areqq/staticbox/main/install.sh | sh
#   curl -fsSL https://raw.githubusercontent.com/areqq/staticbox/main/install.sh | sh
#
#   ./install.sh                 pick from a numbered list
#   ./install.sh busybox curl    install these, no questions
#   ./install.sh --all           install everything for this device
#   ./install.sh --detect        print the best target name and exit
#   ./install.sh --targets       print every target this device can run, best first
#   ./install.sh --list          print what is available and exit
#
# Options:
#   --dir DIR        where to install      (default: /tmp/staticbox)
#   --repo OWNER/NAME  where to fetch from (default: areqq/staticbox)
#   --target NAME    override the detection
#   --probe FILE     read the ELF header from this file instead of /bin/sh
#   --cpuinfo FILE   read CPU features from this file instead of /proc/cpuinfo
#
# Target environment: busybox ash on a device from around 2014, and
# deliberately poorer. Only sh, grep, sed, od, uname and one of wget/curl are
# assumed. No python, no mktemp, no id, no find -maxdepth, no arrays, no
# `local`. Every one of those is missing on at least one device this has to
# work on.
set -u

REPO='areqq/staticbox'
DEST='/tmp/staticbox'
PROBE=''
CPUINFO='/proc/cpuinfo'
FORCE_TARGET=''
MODE='interactive'
WANTED=''

while [ $# -gt 0 ]; do
	case "$1" in
		--detect)  MODE='detect' ;;
		--targets) MODE='targets' ;;
		--list)    MODE='list' ;;
		--all)     MODE='all' ;;
		--dir)     shift; DEST="${1:-$DEST}" ;;
		--repo)    shift; REPO="${1:-$REPO}" ;;
		--target)  shift; FORCE_TARGET="${1:-}" ;;
		--probe)   shift; PROBE="${1:-}" ;;
		--cpuinfo) shift; CPUINFO="${1:-}" ;;
		-h|--help) sed -n '2,28p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
		-*)        printf 'install.sh: unknown option: %s\n' "$1" >&2; exit 2 ;;
		*)         WANTED="$WANTED $1"; MODE='named' ;;
	esac
	shift
done

say()  { printf '%s\n' "$*"; }
# Everything a person reads goes to stderr. choose() runs inside a command
# substitution, so its stdout is the list of chosen numbers and nothing else --
# a prompt written there would be swallowed instead of shown.
tell() { printf '%s\n' "$*" >&2; }
warn() { printf 'install.sh: %s\n' "$*" >&2; }
die()  { printf 'install.sh: %s\n' "$*" >&2; exit 1; }

# `command -v` is POSIX, but at least one router in the wild (ASUSWRT-Merlin's
# busybox ash) does not have it and reports "command: not found".
have() {
	command -v "$1" >/dev/null 2>&1 && return 0
	which "$1" >/dev/null 2>&1
}

# ------------------------------------------------------------------ detection
#
# This is the only architecture detector in the project. There were two once,
# written independently, and they had drifted apart -- which is a large part of
# why this repo exists. There is not going to be a second one again.

arch="${SB_FAKE_UNAME:-$(uname -m 2>/dev/null || echo unknown)}"

# Pick a binary that is certainly native to this device and read its ELF
# header. uname -m cannot tell big- from little-endian MIPS: every MIPS device
# tested reports plain "mips" either way.
probe_file() {
	[ -n "$PROBE" ] && { printf '%s\n' "$PROBE"; return; }
	for p in /bin/sh /bin/busybox /bin/cat /bin/true; do
		[ -r "$p" ] && { printf '%s\n' "$p"; return; }
	done
	printf '\n'
}

# byte 4 = EI_CLASS (1 = 32-bit, 2 = 64-bit), byte 5 = EI_DATA (1 = LE, 2 = BE)
elf_byte() {
	if have od; then
		od -An -tu1 -j"$1" -N1 "$2" 2>/dev/null | tr -d ' \n'
	elif have hexdump; then
		hexdump -s "$1" -n 1 -e '1/1 "%d"' "$2" 2>/dev/null
	fi
}

PF="$(probe_file)"
elf_class=''
elf_data=''
if [ -n "$PF" ] && [ -r "$PF" ]; then
	elf_class="$(elf_byte 4 "$PF")"
	elf_data="$(elf_byte 5 "$PF")"
fi

# ARM feature flags live in /proc/cpuinfo "Features:". An aarch64 kernel running
# a 32-bit userland still lists them there, which is why the userland's ELF
# class decides the architecture and cpuinfo only decides the variant.
#
# It lists them under either vocabulary. A 32-bit process sees "vfp ... neon"
# only when its personality says so; otherwise it reads the 64-bit names, "fp"
# and "asimd", for the same two things.
has_feature() {
	grep -qiE "^(Features|flags)[[:space:]]*:.*[[:space:]]$1([[:space:]]|\$)" "$CPUINFO" 2>/dev/null
}

# Best first. A package may not publish every target -- a Go package has no
# NEON variant to offer, for instance -- so the installer walks this list and
# takes the first build that actually exists.
#
# armv7 is hard-float, so a part with no FPU -- a Cortex-A9 router SoC, for
# instance -- cannot run it at all, and the soft-float armv5 build is the one
# that works there.
arm_targets() {
	if has_feature neon || has_feature asimd; then printf 'armv7-neon\narmv7\n'
	elif has_feature 'vfp[a-z0-9]*' || has_feature fp; then printf 'armv7\n'
	else printf 'armv5\n'; fi
}

detect_targets() {
	[ -n "$FORCE_TARGET" ] && { printf '%s\n' "$FORCE_TARGET"; return 0; }
	case "$arch" in
		aarch64 | arm64)
			# A 64-bit kernel may run a 32-bit userland. Trust the userland: it
			# is what has to load our binary.
			if [ "$elf_class" = '2' ]; then printf 'aarch64\n'; else arm_targets; fi ;;
		armv7l | armv7 | armv8l | arm)  arm_targets ;;
		armv6l | armv5* | armv4*)       printf 'armv5\n' ;;
		mips | mipsel | mips64 | mips64el)
			# With neither od nor hexdump there is nothing to read the byte with.
		# Little-endian is the likelier answer, but it is a guess: say so.
		[ -n "$elf_data" ] || warn 'cannot read an ELF header here; assuming little-endian MIPS (use --target mips if not)'
		if [ "$elf_data" = '2' ]; then printf 'mips\n'; else printf 'mipsel\n'; fi ;;
		x86_64 | amd64)
			if [ "$elf_class" = '1' ]; then printf 'i686\n'; else printf 'x86_64\n'; fi ;;
		i386 | i486 | i586 | i686)      printf 'i686\n' ;;
		*) return 2 ;;
	esac
}

TARGETS="$(detect_targets)" || die "unsupported architecture: $arch"
TARGET="$(printf '%s\n' "$TARGETS" | sed -n 1p)"

describe_target() {
	case "$1" in
		x86_64)     say 'x86-64' ;;
		i686)       say '32-bit x86' ;;
		armv5)      say 'ARMv5TE, soft-float' ;;
		armv7)      say 'ARMv7-A, VFPv3-D16, no NEON' ;;
		armv7-neon) say 'ARMv7-A with NEON' ;;
		aarch64)    say 'ARM 64-bit' ;;
		mips)       say 'MIPS32 r1, big-endian, soft-float' ;;
		mipsel)     say 'MIPS32 r1, little-endian, soft-float' ;;
		*)          say "$1" ;;
	esac
}

if [ "$MODE" = 'detect' ]; then
	printf '%s\n' "$TARGET"
	exit 0
fi

# Every target this device can run, best first. Packages do not all cover the
# same targets -- a Go package has no NEON variant to offer -- so a NEON box has
# to be willing to take the plain armv7 build. The installer walks this list
# when building its catalogue; printing it is what makes that testable.
if [ "$MODE" = 'targets' ]; then
	printf '%s\n' "$TARGETS"
	exit 0
fi

# ------------------------------------------------------------------ downloads
#
# curl first, wget second. On an old box the wget is usually busybox's, which
# on some images cannot do HTTPS at all -- worth saying plainly rather than
# failing with an empty file.
if have curl; then
	fetch()    { curl -fsSL -o "$2" "$1"; }
	fetch_out() { curl -fsSL "$1"; }
elif have wget; then
	fetch()    { wget -q -O "$2" "$1"; }
	fetch_out() { wget -q -O - "$1"; }
else
	die 'neither curl nor wget is installed; cannot fetch anything'
fi

API="https://api.github.com/repos/$REPO/releases"

# One call, then everything is read out of it. GitHub's JSON puts each asset
# URL on its own "browser_download_url" field, which is regular enough to pull
# out with sed -- and sed is all a box of this vintage can be relied on to have.
say "staticbox -- fetching the package list"
ASSETS="$(fetch_out "$API?per_page=100" 2>/dev/null \
	| sed -n 's/.*"browser_download_url": *"\([^"]*\.tar\.gz\)".*/\1/p')"

[ -n "$ASSETS" ] || die "could not read the release list from $API (no network, no TLS in this wget, or GitHub's limit of 60 requests an hour)"

# <pkg>-<version>-<target>[-<variant>] taken apart: sets a_target, a_variant
# and a_rest. The target has to be recognised in full before it is compared
# with anything. Matching "*-armv7-*" instead reads curl-8.18.0-armv7-neon as
# armv7 with a variant called neon, and hands NEON code to a box without it.
# So every name is listed here, a longer one before the one it begins with.
split_asset() {
	for a_target in armv7-neon armv7-aes armv7 armv5 aarch64 x86_64 i686 mipsel mips; do
		case "$1" in
			*-"$a_target")   a_rest="${1%-$a_target}"; a_variant='-'; return 0 ;;
			*-"$a_target"-*) a_rest="${1%%-$a_target-*}"; a_variant="${1##*-$a_target-}"; return 0 ;;
		esac
	done
	return 1
}

# Which of the detected targets actually has builds, per package. A line here
# is: <package> <variant-or-dash> <version> <url>
#
# Targets on the outside, best first, so the first entry for a package is the
# best build it has; within one target GitHub lists the newest release first.
CATALOGUE=''
for t in $TARGETS; do
	for url in $ASSETS; do
		case "$url" in *-"$t"[-.]*) : ;; *) continue ;; esac
		stem="${url##*/}"; stem="${stem%.tar.gz}"
		split_asset "$stem" || continue
		[ "$a_target" = "$t" ] || continue
		# The version starts with a digit and holds no dash.
		pkg="${a_rest%-*}"; ver="${a_rest##*-}"
		case "$ver" in [0-9]*) : ;; *) continue ;; esac
		key="$pkg $a_variant"
		case "
$CATALOGUE" in *"
$key "*) continue ;; esac
		CATALOGUE="$CATALOGUE$key $ver $url
"
	done
done

[ -n "$CATALOGUE" ] || die "nothing is published for $TARGET yet"

# Sorted so the numbering is stable between runs.
CATALOGUE="$(printf '%s' "$CATALOGUE" | sort)"
COUNT="$(printf '%s\n' "$CATALOGUE" | grep -c .)"

show_list() {
	tell ''
	tell "  device : $arch  ->  $TARGET  ($(describe_target "$TARGET"))"
	tell "  install: $DEST"
	tell ''
	i=0
	printf '%s\n' "$CATALOGUE" | while read -r pkg variant ver url; do
		i=$((i + 1))
		label="$pkg"
		[ "$variant" = '-' ] || label="$pkg ($variant)"
		printf '  %2d) %-18s %s\n' "$i" "$label" "$ver" >&2
	done
	tell ''
}

if [ "$MODE" = 'list' ]; then
	show_list 2>&1
	exit 0
fi

# ------------------------------------------------------------------ selection
#
# Which entries to install, as a list of line numbers.
choose() {
	case "$MODE" in
	all)
		i=0
		while [ "$i" -lt "$COUNT" ]; do i=$((i + 1)); printf '%s\n' "$i"; done
		return 0 ;;
	named)
		for w in $WANTED; do
			n="$(printf '%s\n' "$CATALOGUE" | grep -n "^$w " | sed -n 's/^\([0-9]*\):.*/\1/p' | sed -n 1p)"
			[ -n "$n" ] || { warn "not available for $TARGET: $w"; printf 'missing:%s\n' "$w"; continue; }
			printf '%s\n' "$n"
		done
		return 0 ;;
	esac

	show_list

	# stdin is the script itself when this is run as `wget -qO- ... | sh`, so
	# reading from it would eat the rest of the program. The terminal is the
	# only safe place to ask.
	#
	# Opening it is the test, not [ -r /dev/tty ]: the path exists and looks
	# readable in a session with no controlling terminal, and the open then
	# fails with "No such device or address" -- which skipped this message and
	# printed a raw shell error instead.
	if ! ( exec < /dev/tty ) 2>/dev/null; then
		tell '  No terminal to ask on -- this was piped into sh.'
		tell '  Re-run naming what you want, for example:'
		tell ''
		tell "    wget -qO- https://raw.githubusercontent.com/$REPO/main/install.sh > /tmp/i.sh"
		tell '    sh /tmp/i.sh busybox curl'
		tell '    sh /tmp/i.sh --all'
		tell ''
		return 1
	fi

	printf '  which? (numbers, "a" for all, empty to quit): ' >&2
	read -r answer < /dev/tty || answer=''
	case "$answer" in
		'')    tell '  nothing chosen'; return 1 ;;
		a|all) i=0; while [ "$i" -lt "$COUNT" ]; do i=$((i + 1)); printf '%s\n' "$i"; done; return 0 ;;
	esac
	for n in $answer; do
		case "$n" in
			''|*[!0-9]*) warn "not a number: $n"; continue ;;
		esac
		[ "$n" -ge 1 ] && [ "$n" -le "$COUNT" ] || { warn "out of range: $n"; continue; }
		printf '%s\n' "$n"
	done
}

PICKED="$(choose)" || exit 1
[ -n "$PICKED" ] || { say '  nothing to do'; exit 0; }

# ------------------------------------------------------------------- install
#
# Done from inside the directory, with every path relative to it. Nothing that
# is removed below can then be anywhere else, whatever a variable holds.
mkdir -p "$DEST" && cd "$DEST" || die "cannot use $DEST"
DEST="$(pwd)"

INSTALLED=''
FAILED=''
HAVE_SUM=1
have sha256sum || { HAVE_SUM=0; warn 'no sha256sum here, so downloads cannot be checked'; }

# One package, into a directory beside the old one that takes its place only
# once it is whole: a box whose curl works must still have it after an upgrade
# that did not. Returns non-zero having said why.
install_one() {
	fetch "$url" "./$file" || { warn "download failed: $url"; return 1; }

	# Plenty of old busybox builds have no sha256sum, and refusing to install
	# on that basis would be worse than installing: the alternative is no tool
	# at all. A checksum that exists and cannot be fetched is different -- that
	# is a failed download, and is treated as one.
	if [ "$HAVE_SUM" = 1 ]; then
		fetch "$url.sha256" "./$file.sha256" \
			|| { warn "no checksum for $file -- not installing it"; return 1; }
		sha256sum -c "./$file.sha256" >/dev/null 2>&1 \
			|| { warn "checksum mismatch for $file -- not installing it"; return 1; }
	fi

	mkdir -p "./new.$pkg" && tar xzf "./$file" -C "./new.$pkg" 2>/dev/null \
		|| { warn "cannot unpack $file (damaged, or no space in $DEST)"; return 1; }
	for b in "./new.$pkg"/bin/*; do
		[ -f "$b" ] && chmod 755 "$b" 2>/dev/null
	done
	rm -rf "./$pkg"
	mv "./new.$pkg" "./$pkg" || { warn "cannot move $pkg into place"; return 1; }
}

for n in $PICKED; do
	case "$n" in missing:*) FAILED="$FAILED ${n#missing:}"; continue ;; esac
	line="$(printf '%s\n' "$CATALOGUE" | sed -n "${n}p")"
	pkg="$(printf '%s\n' "$line" | cut -d' ' -f1)"
	variant="$(printf '%s\n' "$line" | cut -d' ' -f2)"
	url="$(printf '%s\n' "$line" | cut -d' ' -f4)"
	file="${url##*/}"
	label="$pkg"
	[ "$variant" = '-' ] || label="$pkg ($variant)"

	# Variants of one package share a directory, so a second would only
	# overwrite the first. "full" sorts ahead of "lean".
	case "$INSTALLED " in *" $pkg "*)
		say "  skipping $label: another variant was just installed"; continue ;; esac

	say "  fetching $label"
	rm -rf "./new.$pkg"
	if install_one; then INSTALLED="$INSTALLED $pkg"; else FAILED="$FAILED $pkg"; fi
	rm -rf "./new.$pkg"
	rm -f "./$file" "./$file.sha256"
done

# --------------------------------------------------------------------- report
say ''
if [ -n "$INSTALLED" ]; then
	say "  installed in $DEST:"
	say ''
	for pkg in $INSTALLED; do
		for b in "$DEST/$pkg"/bin/*; do
			[ -f "$b" ] || continue
			sz="$(wc -c < "$b" 2>/dev/null | tr -d ' ')"
			printf '    %-42s %8s bytes\n' "$b" "${sz:-?}"
		done
		# nmap is useless without its data files and will not find them on its
		# own, so say the one thing its user needs to know.
		[ -d "$DEST/$pkg/share/nmap" ] && \
			printf '    %-42s (pass --datadir %s)\n' '' "$DEST/$pkg/share/nmap"
	done
	say ''
	say "  add them to PATH for this shell:"
	say ''
	printf '    PATH="'
	for pkg in $INSTALLED; do printf '%s/%s/bin:' "$DEST" "$pkg"; done
	printf '$PATH"; export PATH\n'
	say ''
fi
[ -z "$FAILED" ] || { say "  failed:$FAILED"; exit 1; }
exit 0
