# ppcCode: a Claude chat client for PowerPC Macs (10.4+), fat g3/g4/g5.
#
#   make              # build/ppcCode.app (Growl + Sparkle in Contents/Frameworks)
#   make dist         # build/ppcCode-<version>.zip
#   make test         # CodeKit's tests (engine + files + tools) + clitest + uitest
#   make clitest      # the ppccode command-line tool against the fake API, every slice
#   make uitest       # the real app against CodeKit's fake API, fat app + every slice
#                     # (UI_RUNS="fat g4" ...); window snapshots in build/test/ui-<run>/
#   make live         # CodeKit against the real API (claude-haiku-5-5 only; ask first)
#
# The engine (API, streaming, conversations, Files API, attachments, keychain) is CodeKit
# (../codekit, linked with ../mk/codekit.mk); this directory is the app.
#
# Needs: ../tls/build.sh, make -C ../json-c, make -C ../md4c, make -C ../growl, make -C ../sparkle, make -C ../ssh
# (CodeKit is built as needed).
#
# The icon is our own art: `make icon-art` redraws icon/ppcCode.png + .icns (committed).
PRODUCT := ppcCode
VERSION := $(shell /usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Info.plist)
APP_SRCS    := src/PCRender.m src/PCSettings.m src/PCLibrary.m src/PCPending.m src/PCChatSession.m \
               src/PCUI.m src/PCNotifier.m src/PCPrefsWindow.m src/PCProjectWindow.m src/PCSearchWindow.m \
               src/PCFolderUI.m src/PCFoldersWindow.m src/PCSSHDialogs.m src/PCRemotePicker.m cli/main.m \
               src/PCMainWindow.m src/PCAppController.m src/PCUITest.m src/main.m
SRCS    := $(APP_SRCS)
CFLAGS  := -Isrc -fobjc-exceptions -F../growl/build -F../sparkle/build -DPPCCODE_VERSION='"$(VERSION)"'
BUNDLE  := build/$(PRODUCT).app
PYTHON  ?= /opt/local/bin/python2.7
GROWL_FW := ../growl/build/Growl.framework
FAKE_GROWL := ../growl/test/build/FakeGrowl.app
SPARKLE_FW := ../sparkle/build/Sparkle.framework

all: $(BUNDLE)
test: kittest clitest uitest

include ../mk/ppc.mk
include ../mk/tls.mk
include ../mk/json.mk
include ../mk/md4c.mk
include ../mk/codekit.mk

build/%/$(PRODUCT): LDFLAGS += -F../growl/build -F../sparkle/build -framework Growl -framework Sparkle -framework Cocoa -framework WebKit -framework Security -framework ApplicationServices -framework Quartz
# objects: rebuild all on a header change; the frameworks' headers must exist first
$(foreach c,$(CPUS),$(addprefix build/$(c)/,$(OBJNAMES))): $(wildcard src/*.h) $(CODEKIT_HEADERS) | $(GROWL_FW) $(SPARKLE_FW)
# relink when the kit changes
$(foreach c,$(CPUS),build/$(c)/$(PRODUCT)): $(CODEKIT_LIB)
$(SPARKLE_FW):
	$(MAKE) -C ../sparkle
$(GROWL_FW):
	$(MAKE) -C ../growl
$(FAKE_GROWL): $(GROWL_FW)
	$(MAKE) -C ../growl/test build/FakeGrowl.app

LICENSES := ../growl/build/Growl.framework/Versions/A/Resources/License.txt:Growl.txt \
            ../sparkle/src/Sparkle-*/License.txt:Sparkle.txt \
            ../json-c/dist/share/licenses/json-c-COPYING:json-c.txt \
            ../ssh/dist/share/licenses/libssh2-COPYING:libssh2.txt \
            $(MD4C_LICENSE):md4c.txt \
            ../tls/src/openssl-*/LICENSE.txt:OpenSSL.txt \
            ../tls/src/curl-*/COPYING:curl.txt \
            ../tls/src/zlib-*/LICENSE:zlib.txt

$(BUNDLE): build/$(PRODUCT) cli/ppccode.sh Info.plist icon/ppcCode.icns README.md $(TLS_CACERT) $(GROWL_FW) $(SPARKLE_FW)
	rm -rf $@
	mkdir -p $@/Contents/MacOS $@/Contents/Resources/Licenses $@/Contents/Frameworks
	cp Info.plist $@/Contents/Info.plist
	printf "APPL????" > $@/Contents/PkgInfo
	cp build/$(PRODUCT) $@/Contents/MacOS/$(PRODUCT)
	strip -x $@/Contents/MacOS/$(PRODUCT)
	cp -R $(GROWL_FW) $(SPARKLE_FW) $@/Contents/Frameworks/
	cp icon/ppcCode.icns $@/Contents/Resources/ppcCode.icns
	mkdir -p $@/Contents/Resources/bin
	cp cli/ppccode.sh $@/Contents/Resources/bin/ppccode
	chmod 755 $@/Contents/Resources/bin/ppccode
	cp $(TLS_CACERT) $@/Contents/Resources/cacert.pem
	for l in $(LICENSES); do cp $${l%%:*} $@/Contents/Resources/Licenses/$${l##*:}; done
	cp ../LICENSE $@/Contents/Resources/Licenses/ppcCode.txt
	cp README.md $@/Contents/Resources/README.txt
	../tools/check-slices $@/Contents/MacOS/$(PRODUCT) $@/Contents/Frameworks/Growl.framework/Versions/A/Growl \
	  $@/Contents/Frameworks/Sparkle.framework/Versions/A/Sparkle
	@du -sh $@

dist: $(BUNDLE)
	rm -f build/$(PRODUCT)-$(VERSION).zip
	cd build && ditto -c -k --keepParent $(PRODUCT).app $(PRODUCT)-$(VERSION).zip
	@ls -la build/$(PRODUCT)-$(VERSION).zip

# uitest: a copy with its own bundle id (own defaults + keychain item), then the same
# with a thin binary per slice (dyld really runs that slice). Fresh library each run.
UI_RUNS ?= fat $(CPUS)
uitest: $(BUNDLE) $(FAKE_GROWL)
	@set -e; for c in $(UI_RUNS); do \
	  d=$(CURDIR)/build/test/ui-$$c; t=$$d/ppcCode.app; rm -rf $$d; mkdir -p $$d; cp -R $(BUNDLE) $$t; \
	  /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier io.github.cmstuberg.ppcCode.uitest" $$t/Contents/Info.plist; \
	  defaults delete io.github.cmstuberg.ppcCode.uitest > /dev/null 2>&1 || true; \
	  defaults write io.github.cmstuberg.ppcCode.uitest "NSWindow Frame ppcCodeMain" "60 60 1100 762 0 0 1920 1178"; \
	  if [ $$c != fat ]; then cp build/$$c/$(PRODUCT) $$t/Contents/MacOS/$(PRODUCT); \
	    for f in Growl Sparkle; do g=$$t/Contents/Frameworks/$$f.framework/Versions/A/$$f; \
	      lipo $$g -thin $$(lipo -info build/$$c/$(PRODUCT) | sed 's/.*: //') -output $$g.thin; mv $$g.thin $$g; done; fi; \
	  echo "[$$c]"; ../tools/gui-run -t 300 /usr/bin/env PPCCODE_TEST_PYTHON=$(PYTHON) PPCCODE_TEST_FAKE=$(abspath $(CODEKIT_FAKE)) \
	    PPCCODE_TEST_FAKE_GROWL=$$(cd $(FAKE_GROWL) && pwd) \
	    PPCCODE_SUPPORT_DIR=$$d/support PPCCODE_CACHE_DIR=$$d/caches PPCCODE_CLI_INSTALL_DIR=$$d/bin \
	    $$t/Contents/MacOS/$(PRODUCT) --uitest $$d > $$d/log 2>&1 || { cat $$d/log; exit 1; }; \
	  if [ $$c = fat ]; then cat $$d/log; else tail -1 $$d/log; fi; \
	done

# clitest: the command-line tool (the app run with --cli, through the bundle's
# bin/ppccode script), fat + every slice, driven through stdin/stdout by test/clitest.py
CLI_RUNS ?= fat $(CPUS)
clitest: $(BUNDLE)
	@set -e; for c in $(CLI_RUNS); do \
	  d=$(CURDIR)/build/test/cli-$$c; t=$$d/ppcCode.app; rm -rf $$d; mkdir -p $$d; cp -R $(BUNDLE) $$t; \
	  if [ $$c != fat ]; then cp build/$$c/$(PRODUCT) $$t/Contents/MacOS/$(PRODUCT); \
	    for f in Growl Sparkle; do g=$$t/Contents/Frameworks/$$f.framework/Versions/A/$$f; \
	      lipo $$g -thin $$(lipo -info build/$$c/$(PRODUCT) | sed 's/.*: //') -output $$g.thin; mv $$g.thin $$g; done; fi; \
	  echo "[$$c]"; $(PYTHON) test/clitest.py $$t/Contents/Resources/bin/ppccode $(abspath $(CODEKIT_FAKE)) $$d; \
	done

# the kit's own tests (engine + files, every slice); live: the kit against the real API
kittest:
	$(MAKE) -C ../codekit test
live:
	$(MAKE) -C ../codekit live

clean:
	rm -rf build

.PHONY: all test kittest clitest uitest dist live icon-art clean
