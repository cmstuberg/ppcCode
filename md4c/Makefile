# md4c (MIT): CommonMark + GFM tables/strikethrough/task lists -> HTML, in C.
# A fat g3/g4/g5 static library in md4c/dist (lib/libmd4c.a, include/, licence).
#
#   make            # fetch (pinned, checksummed) + build
#   include ../mk/md4c.mk in an app, then #include <md4c-html.h>
include versions.sh
D := src/md4c-release-$(MD4C_VERSION)/src
LIBRARY := libmd4c.a
SRCS := $(D)/md4c.c $(D)/md4c-html.c $(D)/entity.c
CFLAGS := -std=gnu99 -I$(D)
WARN := -w -Werror-implicit-function-declaration

all: dist/lib/libmd4c.a

$(SRCS): fetched
fetched: $(wildcard patches/md4c/*.diff)
	./fetch.sh
	touch $@

include ../mk/ppc.mk

dist/lib/libmd4c.a: build/$(LIBRARY)
	mkdir -p dist/lib dist/include dist/share/licenses
	cp build/$(LIBRARY) $@
	cp $(D)/md4c.h $(D)/md4c-html.h dist/include/
	cp src/md4c-release-$(MD4C_VERSION)/LICENSE.md dist/share/licenses/md4c-LICENSE.md

clean:
	rm -rf build dist
.PHONY: all clean
