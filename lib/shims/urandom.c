/*
 * getrandom() and getentropy() that still work before Linux 3.17.
 *
 * The system call is newer than the devices this repository is for: a 2.6.32
 * or 3.13 kernel answers ENOSYS. Some programs carry a fallback of their own
 * (OpenSSL, dropbear, Go's runtime); git does not, and there it cannot create
 * a temporary file, so "git add" and everything after it fails.
 *
 * /dev/urandom is what programs read before the call existed. Unlike the call
 * it answers even when nothing has seeded the kernel's pool yet, which on a
 * device without a hardware generator is the case early in boot -- just when a
 * daemon makes its keys. So the first use waits until /dev/random is readable,
 * as getrandom() itself would and as OpenSSL does on these kernels, and with
 * GRND_NONBLOCK says EAGAIN instead.
 *
 * Used only when the kernel does not have the call; any other error is passed
 * on. A loose object in the link line, so it answers for every caller before
 * any archive is consulted, OpenSSL's included. A program that makes the
 * system call by itself is out of its reach and needs a patch, like dsvpn.
 *
 * Covered by urandom-test.c, which also builds this file with a call number no
 * kernel has.
 */
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stddef.h>
#include <sys/syscall.h>
#include <sys/types.h>
#include <unistd.h>

#define SB_GRND_NONBLOCK 1

static int
sb_wait_seeded(unsigned flags)
{
	/* Racing threads at worst both wait. */
	static volatile int seeded;
	struct pollfd       p;
	int                 n, saved;

	if (seeded)
		return 0;
	p.fd = open("/dev/random", O_RDONLY | O_CLOEXEC);
	if (p.fd >= 0) {
		p.events = POLLIN;
		p.revents = 0;
		n = poll(&p, 1, flags & SB_GRND_NONBLOCK ? 0 : -1);
		saved = n == 0 ? EAGAIN : errno;
		close(p.fd);
		if (n <= 0) {
			errno = saved;
			return -1;
		}
	}
	seeded = 1;
	return 0;
}

ssize_t
getrandom(void *buf, size_t len, unsigned flags)
{
	unsigned char *p = buf;
	size_t         left = len;
	ssize_t        n;
	int            fd, saved;

	n = syscall(SYS_getrandom, buf, len, flags);
	if (n >= 0 || errno != ENOSYS)
		return n;
	if (sb_wait_seeded(flags) != 0)
		return -1;

	fd = open("/dev/urandom", O_RDONLY | O_CLOEXEC);
	if (fd < 0)
		return -1;
	while (left > 0) {
		n = read(fd, p, left);
		if (n > 0) {
			p += n;
			left -= (size_t)n;
		} else if (n == 0 || errno != EINTR) {
			/* Never a short answer: callers of the real one do not
			 * expect it for small requests, and may not check. */
			saved = n == 0 ? EIO : errno;
			close(fd);
			errno = saved;
			return -1;
		}
	}
	close(fd);
	return (ssize_t)len;
}

int
getentropy(void *buf, size_t len)
{
	unsigned char *p = buf;
	ssize_t        n;

	if (len > 256) {
		errno = EIO;
		return -1;
	}
	while (len > 0) {
		n = getrandom(p, len, 0);
		if (n < 0) {
			if (errno == EINTR)
				continue;
			return -1;
		}
		p += n;
		len -= (size_t)n;
	}
	return 0;
}
