# ppcCode

A native Claude chat client for PowerPC Macs: Mac OS X 10.4 Tiger and 10.5 Leopard,
on G3, G4 and G5 (one fat binary with a slice for each).

- Talks to the Claude API directly over a modern TLS stack (OpenSSL 3 + curl, built in),
  with your own API key from console.anthropic.com, kept in your keychain. API usage is
  billed by Anthropic, separately from a Claude subscription.
- Replies stream in and are shown as Markdown (tables, code blocks with a Copy link).
  The chat view runs with JavaScript off and never loads remote content.
- Attachments: images, PDFs and text files, uploaded once with the Files API and reused.
  Other image formats are converted to PNG, large images are scaled down, and RTF, Word
  and HTML documents (and old Mac Roman text files) are converted to plain text.
- Conversations are saved in ~/Library/Application Support/ppcCode.
- Projects keep instructions and files for their chats; the sidebar lists each project
  (open or closed) with its chats, then the other chats. Right-click a project for a new
  chat in it; drag a chat into or out of a project.
- Search finds chats and projects by anything in them: titles, what was said, attachments
  (names, and the text of text files and PDFs), a project's instructions and files.
- Per-chat model, effort, thinking and web search.
- Shared folders: let Claude read and change files and run shell commands in folders you
  choose, per chat. Each folder asks first (by default Claude may change files, and every
  shell command waits for your OK); change or withdraw access any time in Chat > Shared
  Folders. Paths can't leave the folder (symlinks and .. included), files are backed up
  before Claude changes them, and old Mac Roman text and CR line endings are kept.
  Commands run in MacPorts' bash when it's installed, with MacPorts' tools first on the
  PATH; Claude is told which shell and tools it has. For the best results, run
  `sudo port install bash coreutils grep gsed findutils` (the system's tools from
  2005-07 lack options Claude often reaches for).
- Folders on other machines, over SSH (Folders > Share a Remote Folder...): pick a host from
  your ~/.ssh/config (or user@host), connect, browse to the folder. Claude reads and edits
  its files over SFTP and runs commands there, with the same permissions and safeguards
  (paths are checked on that machine, so links can't lead out; files are backed up here
  before they change). ppcCode uses your SSH keys or ssh-agent, asks for a passphrase or
  password when needed, shows a new machine's key fingerprint before connecting, and
  refuses to connect if a machine's key ever changes. Its own SSH (libssh2 on OpenSSL 3)
  talks to today's servers and to Mac OS X 10.4/10.5's.
- Projects can have folders (here or on other machines): every chat in the project gets
  them; remove one from the project and its chats lose it too.
- `ppccode`, the command-line tool: chat with Claude in Terminal (or over SSH) in the folder
  you're in, with the app's chats, settings, key and shared folders. Install it from
  Preferences (it goes in /usr/local/bin). `ppccode` shares the folder you're in (after
  asking) and opens a chat; `ppccode -p "question"` answers once; `-c` continues the last
  chat in this folder, `-r <words>` a chat by title, `-l` lists them. Inside, `/chats` lists
  your chats (and which share this folder), `/open 2` or `/open <words>` switches to one,
  `/history` shows what was said, `/share` adds the folder you're in; `/help` for the rest.
  Over SSH your login keychain is usually locked: ppccode asks for its password (or set
  ANTHROPIC_API_KEY). A chat open in the tool isn't sent from in the app meanwhile, and
  the app picks up what the tool saved when you come back to it.
- The sidebar: pin chats and projects to the top, rename chats and open a chat in a window
  of its own (right-click a chat or project).
- Optional Growl notices when a reply finishes while you're in another app or chat (on/off
  in Preferences; needs Growl 1.2 on Leopard or 1.1 on Tiger, and is simply skipped
  without it).
- Updates itself with Sparkle (ppc build with modern HTTPS and Ed25519-signed updates):
  ppcCode > Check for Updates.

## Download

Get the latest `ppcCode-<version>.zip` from
**[Releases](https://github.com/cmstuberg/ppcCode/releases/latest)**, unzip it and drag
ppcCode to Applications. After that it updates itself (ppcCode > Check for Updates).

You need:
- a PowerPC Mac (G3, G4 or G5) with Mac OS X 10.4.11 or 10.5.8;
- a Claude API key from [console.anthropic.com](https://console.anthropic.com). API use is
  paid for there, separately from any Claude subscription;
- optionally [Growl](http://growl.info) (1.2 on Leopard, 1.1 on Tiger) for notices.

## Building

On a PowerPC Mac with Xcode 3.1 (gcc-4.0 and the 10.4u SDK): build the TLS stack
(`tls/build.sh`), then `make -C json-c`, `make -C md4c`, `make -C growl`,
`make -C sparkle`, `make -C ssh`, and `make -C ppccode` (which builds CodeKit, the API library in
`codekit/`, as needed). `make -C ppccode test` runs the test suites against a local fake
of the API; see the comments at the top of `ppccode/Makefile` and `codekit/Makefile`.

## Licence

MIT, Copyright (c) 2026 Chris Stuberg. Bundled components keep their own licences
(OpenSSL, curl, zlib, json-c, md4c, libssh2, Growl, Sparkle); see `Contents/Resources/Licenses`
in the app. ppcCode is not affiliated with Anthropic or the Growl project.
