#!/bin/sh
# Build libssh2 as a static library for each CPU slice (g3/g4/g5), targeting Mac OS X
# 10.4, against tls/'s OpenSSL 3 and zlib for the same slice, then merge into a fat
# library in ssh/dist/. Mac OS X 10.4/10.5's own ssh is too old for today's servers
# (key exchange, host keys); this gives apps a modern SSH client (SFTP + exec).
#
#   ./build.sh            # everything (needs ../tls/build.sh first)
#   CPUS=g5 ./build.sh    # one slice while iterating
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
. "$HERE/versions.sh"
CPUS=${CPUS:-"g3 g4 g5"}
JOBS=${JOBS:-4}
SDK=/Developer/SDKs/MacOSX10.4u.sdk
MIN_OS=10.4
CC=${CC:-/usr/bin/gcc-4.0}
SRC=$HERE/src; B=$HERE/build; DIST=$HERE/dist; PATCHES=$HERE/patches
TLS=$HERE/../tls/build

cpuflags() {
  case $1 in
    g3) echo "-arch ppc -mcpu=G3 -mtune=G3" ;;
    g4) echo "-arch ppc7400 -mcpu=G4 -mtune=G4 -maltivec" ;;
    g5) echo "-arch ppc970 -mcpu=G5 -mtune=G5 -maltivec" ;;
    *) echo "unknown cpu $1" >&2; exit 1 ;;
  esac
}
log() { echo "==> [$1] $2"; }

. "$HERE/../tools/fetch-src.sh"
fetch_get libssh2 "$LIBSSH2_URL" "$LIBSSH2_SHA256" libssh2
fetch_prepare libssh2 "libssh2-$LIBSSH2_VERSION" tar -xzf "$SRC/libssh2-$LIBSSH2_VERSION.tar.gz" -C "$SRC"
export PATH=/usr/bin:/bin:/usr/sbin:/sbin   # keep MacPorts out of the build
unset PKG_CONFIG_PATH CPATH LIBRARY_PATH

build() {
  cpu=$1; d=$B/$cpu/libssh2; p=$B/$cpu/prefix; t=$TLS/$cpu/prefix
  f="$(cpuflags $cpu) -isysroot $SDK -mmacosx-version-min=$MIN_OS"
  [ -f "$t/lib/libcrypto.a" ] || { echo "tls/ not built for $cpu: run ../tls/build.sh" >&2; exit 1; }
  if [ -f "$p/lib/libssh2.a" ]; then log $cpu "libssh2: already built"; return; fi
  log $cpu "libssh2 $LIBSSH2_VERSION: configure"
  rm -rf "$d"; mkdir -p "$d"; cd "$d"
  CC=$CC CFLAGS="$f -O2" LDFLAGS="$f -Wl,-search_paths_first" AWK=awk \
    "$SRC/libssh2-$LIBSSH2_VERSION/configure" --prefix="$p" \
      --disable-shared --enable-static --disable-examples-build --disable-docker-tests \
      --with-crypto=openssl --with-libssl-prefix="$t" --with-libz --with-libz-prefix="$t" \
      > configure.log 2>&1 || { tail -40 configure.log; exit 1; }
  log $cpu "libssh2: make"
  make -j$JOBS -C src > make.log 2>&1 || { grep -E "error|Error" make.log | head -30; tail -20 make.log; exit 1; }
  make -C src install > install.log 2>&1 && make install-data > install-data.log 2>&1 || { tail -20 install.log install-data.log; exit 1; }
  log $cpu "libssh2: done"
}

make_dist() {
  log fat "merging $CPUS into $DIST"
  rm -rf "$DIST"; mkdir -p "$DIST/lib" "$DIST/include" "$DIST/share/licenses"
  first=$(echo $CPUS | awk '{print $1}')
  for c in $CPUS; do
    diff -r "$B/$first/prefix/include" "$B/$c/prefix/include" > /dev/null || { echo "headers differ between $first and $c" >&2; exit 1; }
  done
  cp -R "$B/$first/prefix/include/" "$DIST/include/"
  lipo -create $(for c in $CPUS; do echo "$B/$c/prefix/lib/libssh2.a"; done) -output "$DIST/lib/libssh2.a"
  cp "$SRC/libssh2-$LIBSSH2_VERSION/COPYING" "$DIST/share/licenses/libssh2-COPYING"
  printf 'libssh2 %s\nslices %s\n' "$LIBSSH2_VERSION" "$CPUS" > "$DIST/VERSIONS"
  echo "libssh2.a: $(lipo -info "$DIST/lib/libssh2.a" | sed 's/.*: //')"
  "$HERE/../tools/check-slices" "$DIST/lib/libssh2.a"
}

for c in $CPUS; do build $c; done
make_dist
