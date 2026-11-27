# CodeKit: the Claude API for PowerPC Mac apps (10.4+), a fat g3/g4/g5 static library.
#
#   make              # build/libcodekit.a (headers: src/, or just #import "CodeKit.h")
#   make test         # linktest + enginetest + filestest + toolstest + remotetest
#   make remotetest   # folders on other machines, against sshd servers it starts on localhost
#   make toolstest    # shared folders + client tools (editor, shell), the tool loop
#   make linktest     # CodeKit.h + the fat library, as an app uses them (every slice)
#   make enginetest   # the engine against test/fake-anthropic.py, on every slice
#   make filestest    # attachments (conversion), Files API, projects, on every slice
#   make live         # against the real API: claude-haiku-5-5 only, a few cents' worth at
#                     # most; key from ~/.config/ppc/ppccode-api-key (LIVE_KEYFILE=...).
#                     # Run only when asked.
#
# Needs: ../tls/build.sh, make -C ../json-c, make -C ../ssh. Apps link it with ../mk/codekit.mk.
LIBRARY := libcodekit.a
SRCS    := src/PCJSON.m src/PCModels.m src/PCAPI.m src/PCConversation.m src/PCStream.m src/PCTurn.m \
           src/PCHTTP.m src/PCFiles.m src/PCProject.m src/PCAttachPrep.m src/PCKeychain.m \
           src/PCFolderAccess.m src/PCClientTools.m src/PCToolSession.m src/PCSSH.m
CFLAGS  := -Isrc -fobjc-exceptions
PYTHON  ?= /opt/local/bin/python2.7
# what a program linking the kit needs besides the kit (tls.mk and json.mk add theirs)
KIT_FRAMEWORKS := -framework Foundation -framework AppKit -framework ApplicationServices -framework Security

all: build/$(LIBRARY)
test: linktest enginetest filestest toolstest remotetest

include ../mk/ppc.mk
include ../mk/tls.mk
include ../mk/json.mk
include ../mk/ssh.mk

$(foreach c,$(CPUS),$(addprefix build/$(c)/,$(OBJNAMES))): $(wildcard src/*.h)

# the tests link the kit itself (each slice's archive), as an app does
build/%/linktest: test/linktest.m build/%/$(LIBRARY) $(wildcard src/*.h)
	$(CC) $(COMMON) $(CPUFLAGS_$*) -O2 $(WARN) $(CFLAGS) -o $@ test/linktest.m build/$*/$(LIBRARY) \
	  $(LDFLAGS) $(KIT_FRAMEWORKS)
linktest: $(foreach c,$(CPUS),build/$(c)/linktest)
	@set -e; for c in $(CPUS); do echo "[$$c]"; build/$$c/linktest | tail -1; done

build/%/enginetest: test/enginetest.m build/%/$(LIBRARY)
	$(CC) $(COMMON) $(CPUFLAGS_$*) -O2 $(WARN) $(CFLAGS) -o $@ test/enginetest.m build/$*/$(LIBRARY) \
	  $(LDFLAGS) $(KIT_FRAMEWORKS)
enginetest: $(foreach c,$(CPUS),build/$(c)/enginetest)
	$(if $(filter g3,$(CPUS)),../tools/check-slices build/g3/enginetest)
	@set -e; for c in $(CPUS); do \
	  echo "[$$c]"; mkdir -p build/test/engine-$$c; \
	  build/$$c/enginetest $(PYTHON) $$(pwd)/test/fake-anthropic.py $$(pwd)/build/test/engine-$$c; \
	done

build/%/filestest: test/filestest.m build/%/$(LIBRARY)
	$(CC) $(COMMON) $(CPUFLAGS_$*) -O2 $(WARN) $(CFLAGS) -o $@ test/filestest.m build/$*/$(LIBRARY) \
	  $(LDFLAGS) $(KIT_FRAMEWORKS)
filestest: $(foreach c,$(CPUS),build/$(c)/filestest)
	$(if $(filter g3,$(CPUS)),../tools/check-slices build/g3/filestest)
	@set -e; for c in $(CPUS); do \
	  echo "[$$c]"; mkdir -p build/test/files-$$c; \
	  build/$$c/filestest $(PYTHON) $$(pwd)/test/fake-anthropic.py $$(pwd)/build/test/files-$$c; \
	done

build/%/toolstest: test/toolstest.m build/%/$(LIBRARY) $(wildcard src/*.h)
	$(CC) $(COMMON) $(CPUFLAGS_$*) -O2 $(WARN) $(CFLAGS) -o $@ test/toolstest.m build/$*/$(LIBRARY) \
	  $(LDFLAGS) $(KIT_FRAMEWORKS)
toolstest: $(foreach c,$(CPUS),build/$(c)/toolstest)
	@set -e; for c in $(CPUS); do \
	  echo "[$$c]"; build/$$c/toolstest $(PYTHON) $$(pwd)/test/fake-anthropic.py $$(pwd)/build/test/tools-$$c; \
	done

build/%/remotetest: test/remotetest.m build/%/$(LIBRARY) $(wildcard src/*.h)
	$(CC) $(COMMON) $(CPUFLAGS_$*) -O2 $(WARN) $(CFLAGS) -o $@ test/remotetest.m build/$*/$(LIBRARY) \
	  $(LDFLAGS) $(KIT_FRAMEWORKS)
remotetest: $(foreach c,$(CPUS),build/$(c)/remotetest)
	@set -e; for c in $(CPUS); do \
	  echo "[$$c]"; build/$$c/remotetest $(PYTHON) $$(pwd)/test/fake-anthropic.py $$(pwd)/build/test/remote-$$c; \
	done

build/%/livetest: test/livetest.m build/%/$(LIBRARY)
	$(CC) $(COMMON) $(CPUFLAGS_$*) -O2 $(WARN) $(CFLAGS) -o $@ test/livetest.m build/$*/$(LIBRARY) \
	  $(LDFLAGS) $(KIT_FRAMEWORKS)
LIVE_KEYFILE ?= $(HOME)/.config/ppc/ppccode-api-key
LIVE_CPUS ?= g4
live: $(foreach c,$(LIVE_CPUS),build/$(c)/livetest)
	@set -e; for c in $(LIVE_CPUS); do echo "[$$c]"; PPC_TLS_CAFILE=$(TLS_CACERT) build/$$c/livetest $(LIVE_KEYFILE); done

clean:
	rm -rf build

.PHONY: all test linktest enginetest filestest toolstest remotetest live clean
