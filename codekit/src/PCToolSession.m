#import "PCToolSession.h"
#import "PCTurn.h"

@implementation PCToolSession

- (id)initWithTools:(PCClientTools *)t approver:(id)a {
    if ((self = [super init])) {
        tools = [t retain];
        approver = a;
        calls = [[NSMutableArray alloc] init];
    }
    return self;
}

- (void)dealloc { [tools release]; [turn release]; [calls release]; [asking release]; [super dealloc]; }
- (PCClientTools *)tools { return tools; }
- (NSArray *)calls { return calls; }
- (PCToolCall *)pendingApproval { return asking; }

- (void)tell:(SEL)sel call:(PCToolCall *)c {
    if ([approver respondsToSelector:sel]) [approver performSelector:sel withObject:self withObject:c];
}

- (void)finishRound {
    NSMutableArray *results = [NSMutableArray array];
    NSEnumerator *e = [calls objectEnumerator];
    PCToolCall *c;
    while ((c = [e nextObject])) {
        if (![c isDone]) [c setResult:@"Not run: the user stopped the reply." error:YES];
        [results addObject:[c resultBlock]];
    }
    PCTurn *t = [turn autorelease];
    turn = nil;
    [t toolResults:results];
}

- (void)step {
    while (next < [calls count]) {
        PCToolCall *c = [calls objectAtIndex:next];
        if (cancelled) { [self finishRound]; return; }
        if ([c isDone]) { [self tell:@selector(toolSession:didRun:) call:c]; next++; continue; }   /* refused */
        if ([c needsApproval]) {
            if (![approver respondsToSelector:@selector(toolSession:approve:)]) {
                [c setResult:@"Not run: there's no one to approve shell commands here." error:YES];
                continue;
            }
            asking = [c retain];
            [approver toolSession:self approve:c];
            return;
        }
        [self tell:@selector(toolSession:willRun:) call:c];
        running = YES;
        [self retain];
        [NSThread detachNewThreadSelector:@selector(runOnThread:) toTarget:self withObject:c];
        return;
    }
    [self finishRound];
}

- (void)runOnThread:(PCToolCall *)c {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    [tools run:c];
    [self performSelectorOnMainThread:@selector(ran:) withObject:c waitUntilDone:NO];
    [pool release];
}

- (void)ran:(PCToolCall *)c {
    running = NO;
    [self tell:@selector(toolSession:didRun:) call:c];
    next++;
    [self step];
    [self release];
}

- (void)answer:(PCToolCall *)c allow:(BOOL)allow {
    if (c != asking) return;   /* stale (stopped meanwhile) */
    [asking autorelease];
    asking = nil;
    if (!allow) [c setResult:@"The user declined to run this command." error:YES];
    else c->needsApproval = NO;   /* approved: run it (not ask again) */
    [self step];
}

- (void)turn:(PCTurn *)t runTools:(NSArray *)uses {
    [turn release];
    turn = [t retain];
    [calls removeAllObjects];
    next = 0;
    cancelled = NO;
    NSEnumerator *e = [uses objectEnumerator];
    NSDictionary *u;
    while ((u = [e nextObject])) [calls addObject:[tools prepare:u]];
    [self step];
}

- (void)cancelTools {
    if (turn == nil) return;
    cancelled = YES;
    if (running) { [tools cancel]; return; }   /* -ran: then finishes the round */
    if (asking != nil) {
        PCToolCall *c = [asking autorelease];
        asking = nil;
        [self tell:@selector(toolSession:stoppedAsking:) call:c];
        [self finishRound];
    }
}
@end
