/* PCRender: conversation -> HTML for the chat view.
 *
 * Markdown goes through md4c with raw HTML turned off (MD_FLAG_NOHTML), so a
 * reply can never inject markup; the WebView also runs with JavaScript off and
 * remote loads blocked. Interactive bits are links on the "ppccode:" scheme that
 * the app handles itself:
 *   ppccode:toggle/<id>   show/hide a thinking block (element id "t-<id>")
 *   ppccode:copy/<msg>/<n> copy code block n of message msg
 *   ppccode:retry  ppccode:regenerate  ppccode:edit
 * Pages work in Safari 2 (Tiger) and 3+ (Leopard): no JS, simple CSS. */
#import <Foundation/Foundation.h>
#import "PCConversation.h"

NSString *PCHTMLEscape (NSString *s);
/* Markdown -> HTML; *codeBlocks (optional) gets the raw text of each fenced/indented
 * code block, in order. msgKey names the message in the copy links. */
NSString *PCMarkdownToHTML (NSString *markdown, NSString *msgKey, NSArray **codeBlocks);

/* The page skeleton: CSS + empty #msgs and #live containers. */
NSString *PCChatPageHTML (void);

/* One stored message. opts: index (NSNumber), last (BOOL: the conversation's last
 * reply: gets Regenerate), lastUser (BOOL: gets Edit), open (NSSet of open thinking ids),
 * busy (BOOL: a reply is being written, so no action links). codes (optional) gets
 * "<msg>.<block>" -> array of that text block's code block texts (for the Copy links). */
NSString *PCRenderMessage (PCMessage *m, NSDictionary *opts, NSMutableDictionary *codes);
/* The reply being streamed: blocks so far + a status line ("Thinking...", "Retrying..."). */
NSString *PCRenderLive (NSArray *blocks, NSString *status, NSSet *open, NSMutableDictionary *codes);
/* A failed turn with nothing to show: the error + Retry. */
NSString *PCRenderError (NSString *error);
/* The empty chat. */
NSString *PCRenderEmpty (NSString *hint);
