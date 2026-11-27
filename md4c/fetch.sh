#!/bin/sh
# Fetch + verify + extract the pinned md4c source into md4c/src/.
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
SRC=$HERE/src; PATCHES=$HERE/patches
. "$HERE/versions.sh"
. "$HERE/../tools/fetch-src.sh"
fetch_get md4c "$MD4C_URL" "$MD4C_SHA256" md4c
fetch_prepare md4c "md4c-release-$MD4C_VERSION" tar -xzf "$SRC/release-$MD4C_VERSION.tar.gz" -C "$SRC"
