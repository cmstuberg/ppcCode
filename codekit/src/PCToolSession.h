/* PCToolSession: runs a reply's tool calls for PCTurn (its tool handler).
 *
 * Calls run one at a time, in order, each on a worker thread. A call that needs the
 * user's approval (a shell command in a folder set to Ask, or a shell that has moved
 * outside the shared folders) goes to the approver first, on the main thread; it
 * answers with -answer:allow:. Refused, declined and failed calls still get a
 * result (is_error), so Claude can see why and carry on. Stopping the reply stops a
 * running command and answers every call left with "not run".
 *
 * The approver (the app) also hears about each call before and after it runs. */
#import <Foundation/Foundation.h>
#import "PCClientTools.h"

@class PCTurn;

@interface PCToolSession : NSObject {
    PCClientTools *tools;
    id approver;                 /* not retained */
    PCTurn *turn;                /* the turn waiting for results */
    NSMutableArray *calls;
    unsigned next;
    PCToolCall *asking;          /* waiting for the user */
    BOOL cancelled, running;
}
- (id)initWithTools:(PCClientTools *)t approver:(id)a;
- (PCClientTools *)tools;
- (NSArray *)calls;              /* this round's calls */
- (PCToolCall *)pendingApproval; /* the call waiting for the user, or nil */
/* The approver's answer (main thread). */
- (void)answer:(PCToolCall *)c allow:(BOOL)allow;
/* PCTurn's tool handler */
- (void)turn:(PCTurn *)t runTools:(NSArray *)uses;
- (void)cancelTools;
@end

@interface NSObject (PCToolSessionApprover)
- (void)toolSession:(PCToolSession *)s approve:(PCToolCall *)c;          /* required for Ask */
- (void)toolSession:(PCToolSession *)s stoppedAsking:(PCToolCall *)c;    /* the reply was stopped meanwhile */
- (void)toolSession:(PCToolSession *)s willRun:(PCToolCall *)c;
- (void)toolSession:(PCToolSession *)s didRun:(PCToolCall *)c;
@end
