#!/bin/sh
# Deep check for curl: it must know where a device keeps its CA certificates.
#
# Without a store compiled in, every https request ends in error 60, and
# --version, which is all the generic gate asks for, looks the same either way.
# That is how the first release went out.
set -eu
for path in /etc/ssl/certs/ca-certificates.crt /etc/ssl/certs; do
	grep -aqF "$path" "$OUT/bin/curl" \
		|| { printf 'verify: curl was built without the CA store %s\n' "$path" >&2; exit 1; }
done
