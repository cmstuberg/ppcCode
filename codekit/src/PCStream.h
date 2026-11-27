/* PCStream: one streamed Messages API request (SSE) on a worker thread.
 *
 * Retries 408/409/429/5xx/529, overloaded/api stream errors, network errors and
 * stalls with backoff, but only before any output (text, or a block other than
 * thinking) arrived: a retry after that would show the reply twice. A retry
 * sends "started" again, so a UI must reset the reply in progress on "started". Text
 * deltas are coalesced (at most every 80 ms per block) so a slow Mac isn't
 * flooded with tiny UI updates.
 *
 * The delegate gets, on the main thread, -stream:event:info: with
 *   "started"   {model}                         message_start (again after a retry)
 *   "block"     {index, block}                  content_block_start
 *   "delta"     {index, kind, text}             kind: text | thinking (coalesced)
 *   "blockDone" {index, block}                  the finished block
 *   "retrying"  {reason, seconds, attempt}
 *   "finished"  {message, messageJSON, model, stopReason, stopDetails, usage,
 *                inputTransformations, error, errorType, errorMessage, httpStatus,
 *                cancelled, partial}
 * "finished" always comes exactly once, last. messageJSON is
 * {"role":"assistant","content":[...]} built from the streamed blocks (nil if none). */
#import <Foundation/Foundation.h>
#import "PCAPI.h"
#include <json.h>

@interface PCStream : NSObject {
@public
    PCAPI *api;
    NSData *body;
    NSArray *betas;
    id delegate;
    volatile int cancelFlag;
    int stallSeconds, maxRetries;
    double retryBase;
    /* per attempt, worker thread only */
    long status;
    double retryAfter;
    NSMutableData *errBody, *line, *data;
    NSString *eventName;
    json_object *msg;              /* the message being built */
    NSMutableDictionary *bufs;     /* index -> NSMutableData (text / thinking / partial_json) */
    BOOL gotOutput, gotStop, stalled;
    double lastData;
    NSString *streamErrType, *streamErrMsg;
    NSMutableData *pending;        /* coalesced delta text */
    int pendingIndex;
    NSString *pendingKind;
    double lastFlush;
}
- (id)initWithAPI:(PCAPI *)a body:(NSData *)b betas:(NSArray *)bt delegate:(id)d;
- (void)setStallSeconds:(int)s;         /* default 120: no bytes at all for this long = dead */
- (void)setMaxRetries:(int)n;           /* default 4 */
- (void)setRetryBase:(double)secs;      /* default 2 (then 4, 8, ... capped at 30) */
- (void)start;
- (void)cancel;
@end

@interface NSObject (PCStreamDelegate)
- (void)stream:(PCStream *)s event:(NSString *)kind info:(NSDictionary *)info;
@end
