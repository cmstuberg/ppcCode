/* CodeKit: the Claude API for PowerPC Mac apps (10.4+, fat g3/g4/g5), from ppcCode.
 * One header for everything:
 *   PCAPI          base URL, key, user agent, headers (curl from our TLS stack)
 *   PCHTTP         plain requests (files, models) with retries
 *   PCStream       a streamed Messages request (SSE), retries before output
 *   PCTurn         one reply: send, stream, append, continue pause_turn, cost
 *   PCConversation append-only history, replayed byte for byte (preserved thinking)
 *   PCProject      shared instructions + files for conversations
 *   PCFiles        Files API uploads, remembered by SHA-256; file types
 *   PCAttachPrep   images scaled/converted, documents to text (AppKit)
 *   PCModels       models, prices, cost of a usage block
 *   PCJSON         json-c <-> Foundation, deterministic output
 *   PCKeychain     the API key in the login keychain
 *   PCFolderAccess folders shared with Claude, with their permissions
 *   PCClientTools  Claude's file editor and shell, run inside those folders
 *   PCToolSession  runs a reply's tool calls (approvals, worker threads) for PCTurn
 * Link with mk/codekit.mk (after mk/tls.mk and mk/json.mk). See README.md. */
#import "PCAPI.h"
#import "PCHTTP.h"
#import "PCJSON.h"
#import "PCModels.h"
#import "PCConversation.h"
#import "PCStream.h"
#import "PCTurn.h"
#import "PCProject.h"
#import "PCFiles.h"
#import "PCAttachPrep.h"
#import "PCKeychain.h"
#import "PCFolderAccess.h"
#import "PCClientTools.h"
#import "PCToolSession.h"
