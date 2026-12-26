# deps.sh -- the libraries recipes link in, pinned once for all of them.
#
# Sourced before a package's meta by the build driver and the matrix. A meta
# says DEPS='zlib openssl' and nothing more; it can still declare its own
# DEP_SOURCE_<name> and DEP_SHA256_<name> for something only it uses.
#
# They live here because they used to live in every meta. Four packages carried
# their own copy of the OpenSSL version, which is four places to forget when
# the next advisory comes out.
#
# Read through eval in ./build, which the linter cannot see.
# shellcheck disable=SC2034

# 3.5 is the LTS line, supported until April 2030. 3.0 went out of support in
# September 2026.
DEP_SOURCE_openssl=https://github.com/openssl/openssl/releases/download/openssl-3.5.10/openssl-3.5.10.tar.gz
DEP_SHA256_openssl=809c73022dfbda5dc7c6c6908cb838d59cbbace61c02f4e6b5cbf0b3c456ca03

DEP_SOURCE_zlib=https://github.com/madler/zlib/releases/download/v1.4/zlib-1.4.tar.gz
DEP_SHA256_zlib=02dd159783677a749c04adbdd02b55b8a2bcc7e054f51b76b549199a916ad584

# The same release as packages/curl; tests/test-deps.sh holds the two together.
DEP_SOURCE_curl=https://curl.se/download/curl-8.24.0.tar.xz
DEP_SHA256_curl=fc2186817a3966cc99567da5d7284bcd5ed0538d654a634f666ebeeeebe4b174
