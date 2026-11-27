# libssh2 for PowerPC Mac OS X 10.4+, a fat g3/g4/g5 static library on tls/'s OpenSSL 3.
#
#   make          # ./build.sh: fetch (pinned, SHA-256), build each slice, dist/
#   make test     # test/sshtest (each slice) against a modern and a 10.5 sshd started
#                 # here as this user on localhost; SSHTEST_REMOTE=host adds a handshake
# Apps link it with ../mk/ssh.mk.
CPUS ?= g3 g4 g5
SDK  := /Developer/SDKs/MacOSX10.4u.sdk
CC   := /usr/bin/gcc-4.0
CPUFLAGS_g3 := -arch ppc     -mcpu=G3 -mtune=G3
CPUFLAGS_g4 := -arch ppc7400 -mcpu=G4 -mtune=G4 -maltivec
CPUFLAGS_g5 := -arch ppc970  -mcpu=G5 -mtune=G5 -maltivec

all: dist/lib/libssh2.a
dist/lib/libssh2.a: build.sh versions.sh
	CPUS="$(CPUS)" ./build.sh

build/%/sshtest: test/sshtest.c dist/lib/libssh2.a
	@mkdir -p $(@D)
	$(CC) -isysroot $(SDK) -mmacosx-version-min=10.4 $(CPUFLAGS_$*) -O2 -Wall -Idist/include -o $@ test/sshtest.c \
	  build/$*/prefix/lib/libssh2.a ../tls/build/$*/prefix/lib/libssl.a ../tls/build/$*/prefix/lib/libcrypto.a ../tls/build/$*/prefix/lib/libz.a
test: $(foreach c,$(CPUS),build/$(c)/sshtest)
	../tools/check-slices build/g3/sshtest
	test/run-tests.sh $(foreach c,$(CPUS),$(CURDIR)/build/$(c)/sshtest)

clean:
	rm -rf build dist
.PHONY: all test clean
