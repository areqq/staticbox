# Pitfalls

Every entry here is a failure this repo actually hit. They are written down
because none of them announces its cause: each one either looks like a bug in
the thing being built, or does not fail at all until the binary reaches a
device.

## Flags must reach every object, not just the ones you compile

Putting `-mcpu` in `CFLAGS` is not enough. A bundled library with its own build
rules never sees them. Dropbear bundles libtomcrypt and libtommath: with
`-mcpu=mips32` only in `CFLAGS`, their objects came out at the toolchain's
default ISA, and the linked binary was encoded `mips32r2` -- an illegal
instruction on a BCM7356.

The compiler wrapper carries the target and the CPU, so every invocation gets
them whatever build system produced it. sshd-tunnel learned this from a SIGILL
on real hardware; here the ISA gate caught it on a runner.

The same applies to anything that builds its own compiler name.
`--cross-compile-prefix` in OpenSSL constructs `<triple>-gcc` and runs it
directly, bypassing the wrapper entirely; it is configured through `CC` instead.

## qemu's binfmt handlers make autoconf think it is not cross-compiling

Given only `--host`, autoconf sets `cross_compiling=maybe` and settles the
question by running a test binary. With `qemu-user-static` installed its
binfmt_misc handlers are registered in the kernel, so that *succeeds* — and
autoconf concludes it is a native build and starts running its probes under
emulation.

curl's DNS probe hung there for an hour. The hang was the visible half; the
other half is that every run-test was answering for the emulator rather than
for the device.

Passing `--build` as well as `--host` settles it outright. Every autoconf
recipe here does.

## libtool removes `-static` from the link it generates

`-static` is one of libtool's own options, so it consumes it and does not pass
it to the compiler. `-all-static` is a no-op when no shared libtool libraries
are in the link. curl came out dynamically linked, which the gate caught and a
device would simply have refused to run.

`-XCClinker -static` is the escape hatch: pass the next flag straight to the
linking compiler. It cannot go in `configure`, where libtool is not yet in play
and the compiler sees it raw -- the first check then fails with "C compiler
cannot create executables".

## The host's `strip` refuses a foreign binary

`strip: Unable to recognise the format of the input file`. This is why a build
passes on x86_64 and fails on every other target: the host's strip handles its
own architecture and nothing else.

Stripping happens at link time instead, through `-Wl,-s` in `LDFLAGS`, which
needs nothing installed and keeps `.ARM.attributes` -- the section the ISA gate
reads. Build systems that run `strip` themselves are told not to
(`--disable-stripping` for ffmpeg), or given a shim that succeeds having done
nothing, because the linker already did it.

## Shim objects and build systems that link more than once

The toolchain adds objects to `LDFLAGS` to fix defects in zig's C runtime. A
build system that links in several passes then includes them twice:

- **kbuild** (busybox) computes partial-link flags as
  `filter-out -Wl,%, $(LDFLAGS)`, which keeps a bare object path. The shim is
  folded into `built-in.o` and handed to the final link as well -- "duplicate
  symbol" for everything it defines. Its `LDLIBS` is no better: `trylink`
  rewrites every entry not starting with a dash into `-l<entry>`, so an
  absolute path becomes an absolute system library. busybox compiles the shim
  as one of its own objects instead.
- **ffmpeg** takes `--extra-ldflags` *and* reads `LDFLAGS` from the
  environment. The recipe unsets the environment copy.

The two spellings that would dodge kbuild's filter, `-Wl,<object>` and
`-Wl,--start-lib`, are both rejected by zig's lld as unsupported linker args.

## One float ABI per target, or none

Bootlin publishes no soft-float MIPS toolchain. Its `mips32el` sysroot is
hard-float, so asking for `-msoft-float` objects against it produces an
ABI-mismatched binary, and building honestly hard-float produces one that takes
SIGILL on a MIPS part with no FPU. There is no third option there, which is why
everything MIPS is built with zig, whose `mipsel-linux-musleabi` is soft-float.

A binary is self-consistent or it is broken; two packages for the same target
disagreeing about the ABI is a trap for whoever debugs it later.

## clang assembles `.S` probes for the default architecture

ffmpeg decides which instruction-set extensions it may use by assembling a
small `.S` file. clang's integrated assembler assembles those for the default
architecture whatever `-mcpu` says, so every probe passed on armv5 and it
compiled `rev16` and `movt` into the binary -- ARMv6 and ARMv6T2 instructions
an arm926ej-s does not have.

Where the probes are unreliable, the answer is given rather than asked.

## zig's C runtime has two defects on these targets

Both are compensated in `lib/toolchain.sh`, so no recipe knows about them.

- **MIPS o32 `pipe()`**. The ABI returns both descriptors in registers, not
  through the pointer; zig's uses the ordinary convention. Measured:
  `pipe(fd)` yields 3 instead of 0. Code testing `< 0` survives, code testing
  `!= 0` does not, and the damage is quiet -- a session that opens,
  authenticates and produces no output.
- **ARMv5 atomics**. No LDREX/STREX, so clang emits the legacy `__sync_*`
  libcalls that compiler-rt does not implement, while zig's own allocator calls
  three of them. The shim covers word, halfword, byte and eight-byte operations; the
  eight-byte ones go through one global lock, because `__kuser_cmpxchg`
  exchanges a word and `__kuser_cmpxchg64` needs Linux 3.1, newer than these
  parts run.

Each shim carries a self-test that runs under qemu at build time. That matters
more than usual: a wrong result from either links cleanly and fails somewhere
else entirely.

## Upstream hosts are not always reachable from CI

dropbear's own host answers GitHub runners with a Cloudflare 525 while serving
a developer machine perfectly well. Every dropbear job failed in CI and none
failed locally.

`SOURCE` takes a list of URLs. A mirror costs nothing in trust: the checksum
decides whether the bytes are right, so where they came from does not matter.

## GitHub Actions ignores a push of more than three tags

Pushing nine release tags at once triggered no workflow at all. They have to go
one at a time.

## Grepping a build log for "error" hides the error

ffmpeg has `error.c` and `error_resilience.c`, so the filter matched twenty
compile lines and pushed the real message out of view -- CI showed nothing but
`make: Error 1` for six failing jobs. `sb_dump_log` shows genuine diagnostic
lines and then the tail, where a failing make puts the reason.

## A binary that runs perfectly and has lost half its job

git's Makefile decides at build time whether it found libcurl. When it did not,
nothing fails: every binary compiles, links, passes the architecture gate and
prints its own version. What is missing is the file `git-remote-https`, and the
first symptom is on the device, on the first clone, as `Unable to find remote
helper for 'https'`.

This is the shape the deep check exists for, and it is the same shape as nmap's
`full` variant quietly losing OpenSSL. The generic gate inspects the binaries a
recipe produced; it cannot know which ones were supposed to exist.

## A relocatable tarball needs the program's consent

Everything here is unpacked wherever the device has room, usually
`/tmp/staticbox/<pkg>`. A program that only ever looks at its own `argv[0]`
does not care. git does: it resolves its ~180 helper commands and its
templates through a prefix, and by default that prefix is compiled in.

`RUNTIME_PREFIX` makes it resolve them from `/proc/self/exe` instead. Without
it git still starts, still prints its version and still passes every check that
looks at one binary at a time -- and then cannot find a single subcommand that
is not a builtin. The deep check asserts `git --exec-path` lands inside the
staging directory, which is not the prefix it was configured with, so only a
run-time resolution can put it there.

## "busybox cannot do that" is a claim, not a fact

git installs its ~150 commands as hard links to one binary, and the first
instinct was to turn that off -- `NO_INSTALL_HARDLINKS` -- on the theory that
busybox tar would not restore them and would leave a silently broken install.

Checked instead of assumed, against the busybox this repo builds: a hard link
comes back with a link count of 2 and the right contents. The theory cost
5.4 MB on armv5 -- 27.1 MB installed against 21.7 MB -- on devices where /tmp
is RAM.

## "Off" does not mean "absent"

`NO_PERL` does not stop git installing its Perl commands. It installs a
108-byte shell script in their place that explains the feature was not built --
useful in `libexec/git-core`, where `git cvsserver` then says so instead of
"not a git command", and wrong in `bin/`, which is what goes on the device's
PATH. The gate refused it as a non-ELF file in `bin/`, correctly, and the
recipe removes that one copy rather than the mechanism.

## Every new git needs a toolchain git did not need before

git 2.55 builds part of `libgit` as a Rust staticlib and invokes `cargo` to do
it; the build stops with `cargo: not found` after compiling several hundred C
objects. `NO_RUST` turns it off, and upstream says that option disappears in
git 3.0 -- so following git past 2.x means a rustup toolchain plus a musl std
for all nine targets, beside the zig and Bootlin backends already here.

A smaller version of the same thing: `config.mak.uname` sets
`LINK_FUZZ_PROGRAMS` for every Linux build, so `make all` also links the
oss-fuzz harnesses -- with `--allow-multiple-definition`, which zig's linker
refuses outright. Scaffolding that is never installed, failing a build of
things that are.

## musl has no `REG_STARTEND`

git's `grep` needs it to match inside a buffer it does not own. Neither zig's
musl nor Bootlin's defines it, and `NO_REGEX` is the answer -- git then uses
the compat regex it carries for exactly this case. Checked in the headers
rather than inferred from a failed build, because the failure is a compile
error in a file that looks like it has nothing to do with the C library.

## A binary that lies about where it came from

OpenVPN stamps a git revision into the version banner whenever configure finds
itself inside a work tree. Unpacked under `.build`, it found *this* repository,
and the binary announced itself as `OpenVPN 2.7.7 [git:main/e9096b8fb4cd...]`
-- a staticbox commit, in the one string a person copies into a bug report.

Nothing fails. The build is clean, the gate passes, and the provenance is
false. `GIT_CEILING_DIRECTORIES` set to the work directory stops git walking
out of the source tree, so configure concludes there is no checkout and the
banner carries the release version alone.

Worth checking in any recipe whose upstream cares about being built from git:
the source is always unpacked inside this repository.

## An unavoidable dependency with nowhere to download it

OpenVPN 2.7 hard-fails configure on Linux without libcap-ng, and offers no
`--disable` for it. libcap-ng stopped publishing dist tarballs after 0.8.5 in
2021 and now ships git tags only, which carry no generated `configure`.

So one of the two had to give: an old library, or autotools on the build host.
The old library lost, because every release since 0.8.5 fixes `capng_change_id`
-- supplementary groups and thread safety in 0.9.6, setpcap handling in 0.9.3 --
and that is precisely the function OpenVPN calls. `autoconf`, `automake` and
`libtool` are now needed to build this one package, and the README says so.

## Choosing the crypto library is a build-time decision worth making

OpenVPN builds against OpenSSL, mbedTLS or wolfSSL. mbedTLS cross-builds in
about a minute where OpenSSL takes ten, which across this matrix is ten minutes
a release against eighty, and the binary is smaller.

It is not free: no PKCS#12, no `--capath`, X.509 usernames must be the CN, and
the subject line handed to scripts is formatted differently. Inline `<ca>`,
`<cert>` and `<key>` blocks -- what a .ovpn actually contains -- are unaffected.

The same question is worth asking of anything here that reaches for OpenSSL out
of habit.

## A tag push is a denial-of-service against your own upstreams

Pushing three release tags in a row, on top of a push to main that rebuilds
everything, started somewhere north of a hundred runner jobs inside a minute.
Every one of them reached for a source tarball, most of them from GitHub, and
GitHub answered several with `504`. Five jobs died across three releases --
`wireguard-go armv5`, `wireguard-tools` on two targets, `openvpn` on two more
-- none of them for any reason to do with the code.

`sb_fetch` had no retry: one bad second lost a job. It now passes `--retry 5
--retry-delay 2` to curl, whose retry set is 408, 429 and 5xx, so a real 404
still fails at once and the next mirror is tried without waiting.

Mirrors do not help here, which is worth understanding. `SOURCE` takes a list
because a checksum decides whether the bytes are right -- but that also means
every mirror has to serve the *identical* archive. For a GitHub tag tarball
there is no second host that does.

## pkg-config answers for the build host, not the target

wget's configure asks pkg-config whether libidn2 is available. On a runner with
libidn2 installed the answer is yes -- about the *build machine* -- so
configure enables IRI support, and the cross compile then dies on a missing
`idn2.h` because no libidn2 was ever built for the target.

The failure names a header, which points at the sysroot and away from the
cause. Nothing in the message suggests a probe answered the wrong question.

`--disable-iri` settles it, and the same class of trap is waiting in any
configure that reaches for pkg-config: the answer describes the host unless
PKG_CONFIG_LIBDIR is pointed somewhere else. Where a library really is wanted,
the way through is the one packages/openvpn uses -- set the module's own
`*_CFLAGS` and `*_LIBS`, which makes PKG_CHECK_MODULES skip the probe entirely.

## The same directory as both -I and -isystem loses its priority

strace carries its own copy of the kernel headers and `--enable-bundled=yes`
says to use them. It was on, the bundled directory was on the compile line,
and the build still failed on `BTRFS_FEATURE_INCOMPAT_REMAP_TREE` -- a
constant that exists in strace's bundled `btrfs.h` and not in zig's, which is
older.

The cause is an include-path rule worth knowing. strace passes its bundled
directory as `-isystem`. Adding the *same* directory again as `-I` does not
promote it: clang removes the duplicate from the quoted/bracket chain and
keeps only the system entry, where zig's own headers are searched first. So
the `-I` is silently demoted and the toolchain's header wins anyway.

Handing the compiler a *copy* of those headers under a different path fixes
it, because a different path is a different directory as far as clang is
concerned and the `-I` keeps its place.

Three things were tried before that and all looked reasonable:
`CPPFLAGS` to configure (strace overwrites it), `CFLAGS` to configure (same),
and `CPPFLAGS` on the make command line (arrived, and was demoted).

## A generated parser is a build-host dependency

libpcap ships `grammar.y.in` and `scanner.l`, not the C they generate, so
`bison` and `flex` have to exist on the machine doing the build. It is the
second such case here after openvpn's autotools, and both are now in the CI
image and in the README.

Worth checking for in any new recipe: a release tarball that carries only the
`.y` or `.l` file is telling you it expects a parser generator, and configure
will say so only after several minutes of other checks have passed.

## A new compiler does not retire a workaround by itself

Moving to zig 0.17.0 (LLVM 22.1.8) was the obvious moment to ask whether the
two toolchain shims had become dead weight. Both were measured rather than
assumed, and both are still earning their place:

- **ARMv5 atomics.** A program that merely calls `malloc` still fails to link
  without the shim, with 30 undefined `__sync_*` symbols coming out of zig's
  own `compiler_rt/atomics.zig`.
- **MIPS o32 `pipe()`.** The shim's self-test still fails without it.

The ISA characteristics the gate depends on survived the LLVM jump unchanged:
armv7 still comes out VFPv3-D16 with no SIMD, armv7-neon VFPv4 with NEONv1,
and mips encodes `mips32` rather than r2. That was worth checking, because the
armv7 CPU model in targets.sh was chosen by measuring what the *previous*
compiler emitted.

The older checksums are kept in lib/toolchain.sh so `SB_ZIG_VER=0.17.0` still
resolves. Comparing two compilers is how a question like this gets answered,
and that costs nothing to keep.

## A path that exists only where it was built

The released curl could not verify a single https server. It had been given no
CA store -- its configure looks for one on the build machine and gives up when
cross-compiling -- so it asked OpenSSL, and OpenSSL answered with the
`--openssldir` it was compiled with: `/home/runner/work/.../prefix/ssl`.

Everything passed. The binary was static, ran on every target and printed its
version, and the comment in the recipe said that this was the arrangement that
would work. packages/git and packages/wget had each met the problem and each
solved it locally, without anyone going back to curl.

OpenSSL is now built in one place with a neutral prefix, and the gate rejects
any binary with the build directory inside it, whatever the path was for.

## A target name that begins another target's name

`armv7` is a prefix of `armv7-neon`. The installer split asset names with the
pattern `*-armv7-*`, meant to catch a variant as in `nmap-7.95-armv7-lean`, and
so read `curl-8.18.0-armv7-neon` as the armv7 build of a variant called "neon".
On a box without NEON it listed "curl (neon)", and `--all` installed it over
the right one: the exact SIGILL the two targets are kept apart to prevent.

A name has to be recognised whole, longest first, before it is compared.
tests/test-install.sh runs the installer against a fake release for this.

## hard-float needs an FPU, and ARMv7 does not promise one

"ARMv7" says nothing about floating point: Cortex-A9 parts were sold without an
FPU, router SoCs above all. The detector looked only for NEON and gave
everything else the hard-float baseline. `/proc/cpuinfo` lists `vfp` when there
is one; when it does not, the box gets the soft-float `armv5` build.

The names differ with the kernel. A 32-bit process on a 64-bit kernel can see
`fp asimd` where a 32-bit kernel says `vfp neon`.

## getrandom is newer than the devices

It arrived in Linux 3.17. On a 2.6.32 or 3.13 box the call answers ENOSYS, and
what happens next is up to each program. OpenSSL, dropbear and Go fall back to
`/dev/urandom`. git does not: `git add` ends in "unable to get random bytes for
temporary file", in every release this repository made. dsvpn aborts.

`lib/shims/urandom.c` is a `getrandom()` with that fallback, linked into every
C program. It waits for the pool to be seeded first, as the real call would. A
program that makes the system call by number bypasses it and needs a patch;
packages/dsvpn has one.

qemu-user cannot show any of this: it passes the call to the build machine's
kernel, where it works. `OLD_KERNEL=1 tests/functional.sh out` refuses the
newer calls with strace instead. The first version of that test refused the
calls and left `uname` alone, and reported curl and wget broken as well.
OpenSSL reads the kernel version before it trusts `/dev/urandom`, so on a real
old kernel both had been fine all along. An imitation has to be consistent
before its failures mean anything.

## Starting is not working

The gate runs `--version`. Everything below passed it, and was shipped:

- nmap without `nse_main.lua`. The recipe copied the scripts and not the engine
  that loads them, so every `--script`, `-sC` and `-A` stopped at once.
- curl that could verify no server (above).
- git that could not add a file on an old kernel (above).

`tests/functional.sh` has each tool do its job on every architecture, against
servers on loopback. It found the first of these on its first run.
