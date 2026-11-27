/* PCTurn: one reply in a conversation.
 *
 * Sends the conversation, streams the answer, and appends it. A "pause_turn"
 * (server tools hit their per-request step limit) is continued automatically by
 * sending the conversation again (no extra user message), up to 5 times; each
 * part is appended as its own assistant message.
 *
 * Refused / cancelled / failed replies with partial content are appended with
 * meta textOnly (only their text is ever replayed). With no content, nothing is
 * appended: the conversation stays "awaiting reply" and the turn can be retried.
 *
 * The delegate gets -turn:event:info: on the main thread: every PCStream event
 * ("started", "block", "delta", "blockDone", "retrying"; not "finished"), plus
 *   "continuing" {part}                     after a pause_turn
 *   "fileMissing" {file_id}                 the API lost an attachment: it's replaced
 *                                           by a note and the request is sent again
 *   "tools"      {uses}                     Claude asked for client tools (stop_reason
 *                                           tool_use); the tool handler runs them
 *   "toolResults" {results}                 their results, appended; the reply goes on
 *   "done"       {message (PCMessage, if appended), stopReason, stopDetails,
 *                 error, cancelled, missingFiles, cost (NSNumber USD for the whole turn)}
 *
 * Client tools (PCClientTools: files and shell in shared folders): when a part ends
 * with stop_reason "tool_use", the tool handler (-setToolHandler:, usually a
 * PCToolSession) gets -turn:runTools: and answers with -toolResults:, and the turn
 * sends the conversation again. Without a handler every call is answered with an
 * error. Stopping the turn while tools run stops them; every call still gets a
 * result, so the history stays valid. */
#import <Foundation/Foundation.h>
#import "PCAPI.h"
#import "PCConversation.h"
#import "PCStream.h"

@interface PCTurn : NSObject {
    PCAPI *api;
    PCConversation *conv;
    id delegate;
    PCStream *stream;
    int maxTokens, parts, pauses, toolRounds, stallSeconds, maxRetries, recoveries;
    id toolHandler;
    BOOL waitingTools;
    double retryBase, cost;
    BOOL cancelled, done;
}
- (id)initWithAPI:(PCAPI *)a conversation:(PCConversation *)c delegate:(id)d;
- (void)setMaxTokens:(int)n;                    /* default 64000 */
- (void)setStallSeconds:(int)s maxRetries:(int)n retryBase:(double)b;   /* tests */
- (void)setToolHandler:(id)h;                   /* retained until the turn is done */
- (void)start;
- (void)cancel;
/* the tool handler's answer: one tool_result block per tool_use, in order (main thread) */
- (void)toolResults:(NSArray *)results;
- (BOOL)isWaitingForTools;
- (BOOL)isDone;
- (PCConversation *)conversation;
@end

@interface NSObject (PCTurnDelegate)
- (void)turn:(PCTurn *)t event:(NSString *)kind info:(NSDictionary *)info;
@end

@interface NSObject (PCTurnToolHandler)
- (void)turn:(PCTurn *)t runTools:(NSArray *)uses;
- (void)cancelTools;
@end
