/*
 * Semantics of urandom.c, in both worlds: linked beside this file as it is, on
 * a kernel that has the call, and included below as old_*, with a call number
 * that no kernel has -- which is what an old kernel looks like from here, and
 * what running under qemu on a new one would never show.
 */
#include <errno.h>
#include <string.h>
#include <sys/syscall.h>
#include <sys/types.h>

ssize_t getrandom(void *, size_t, unsigned);
int     getentropy(void *, size_t);

#undef SYS_getrandom
#define SYS_getrandom 99999
#define getrandom     old_getrandom
#define getentropy    old_getentropy
#include "urandom.c"
#undef getrandom
#undef getentropy

static int
check(ssize_t (*gr)(void *, size_t, unsigned), int (*ge)(void *, size_t))
{
	static unsigned char a[256], b[256], z[256];
	unsigned char        guard[8] = { 0 };

	if (gr(a, sizeof a, 0) != sizeof a || gr(b, sizeof b, 0) != sizeof b)
		return 1;
	if (!memcmp(a, b, sizeof a) || !memcmp(a, z, sizeof a))
		return 2;
	/* The tail is filled too, and nothing past it. */
	if (!memcmp(a + 224, z, 32))
		return 3;
	if (gr(guard, 4, 0) != 4 || guard[4] || guard[5] || guard[6] || guard[7])
		return 4;
	if (ge(b, sizeof b) != 0 || !memcmp(a, b, sizeof a))
		return 5;
	errno = 0;
	if (ge(b, 257) != -1 || errno != EIO)
		return 6;
	return 0;
}

int
main(void)
{
	int r;

	if ((r = check(getrandom, getentropy)) != 0)
		return r;
	if ((r = check(old_getrandom, old_getentropy)) != 0)
		return 10 + r;
	return 0;
}
