# CodeKit

The Claude API for PowerPC Mac apps: Mac OS X 10.4 Tiger and 10.5 Leopard on G3, G4 and
G5. It's one fat static library (a slice for each CPU family) in plain Objective-C 1 with
manual retain/release, taken out of [ppcCode](../ppccode) so later apps can use it too.

- **Modern HTTPS** through the bundled TLS stack (OpenSSL 3 + curl, `tls/`), so it works
  with today's API servers on a 2005 Mac.
- **Streaming** replies (server-sent events) on a worker thread. Events arrive on the
  main thread, and text updates are batched so a slow Mac keeps up. Overload, rate-limit,
  network and stall errors are retried with backoff, but only before any output arrived.
- **Conversations stored append-only** and replayed byte for byte. Current models tie
  their thinking to the exact conversation before it, so history never changes shape.
  Changed instructions go in as a mid-conversation system message, and "edit" or
  "regenerate" only cut the tail.
- **One reply at a time** (`PCTurn`): send, stream, append, continue `pause_turn` (web
  search), recover from a lost attachment, and work out what the reply cost.
- **Files API**: files are uploaded once and reused, remembered by SHA-256.
  `PCAttachPrep` scales or converts images and turns RTF, Word and HTML into text.
- **Projects**: shared instructions and files for a group of conversations.
- **Models and prices**, the cost of a reply from its usage, and the **API key in the
  login keychain**.

## Use it

    include ../mk/ppc.mk
    include ../mk/tls.mk
    include ../mk/json.mk
    include ../mk/codekit.mk

    build/%/$(PRODUCT): LDFLAGS += $(CODEKIT_FRAMEWORKS)

Then `#import "CodeKit.h"`. The kit is rebuilt when its sources change. An app ships
the CA bundle (`$(TLS_CACERT)`) in `Contents/Resources`.

    PCAPI *api = [PCAPI apiWithBaseURL:PC_API_BASE key:key];
    PCConversation *c = [[PCConversation alloc] init];
    [c setModel:@"claude-haiku-5-5"];
    [c appendUserText:@"Hello"];
    PCTurn *t = [[PCTurn alloc] initWithAPI:api conversation:c delegate:self];
    [t start];   /* -turn:event:info: on the main thread: "delta" ... "done" */

Each header describes its class. `ppccode/src` shows a whole app built on the kit.
A command-line tool that should share an app's key calls
`[PCKeychain setService:@"<the app's bundle id>"]`.

## Tests

    make test       # linktest + enginetest + filestest, on every slice
    make live       # against the real API, claude-haiku-5-5 only (costs a few cents)

`test/fake-anthropic.py` is a fake Messages and Files API (Python 2.7, no dependencies)
that can be scripted to stream, think, search, refuse, fail, stall or pause. Apps use it
for their own UI tests too.

## Licence

MIT, Copyright (c) 2026 Chris Stuberg. CodeKit isn't affiliated with Anthropic.
