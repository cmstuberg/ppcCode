#import "PCTurn.h"
#import "PCModels.h"

#define MAX_PARTS 6          /* pause_turn continuations */
#define MAX_TOOL_ROUNDS 100  /* then Claude is asked to stop and report */

@interface PCTurn (Private)
- (void)finish:(NSMutableDictionary *)info;
- (void)sendPart;
@end

@implementation PCTurn

- (id)initWithAPI:(PCAPI *)a conversation:(PCConversation *)c delegate:(id)d {
    if ((self = [super init])) {
        api = [a retain];
        conv = [c retain];
        delegate = d;
        maxTokens = 64000;
        stallSeconds = 120;
        maxRetries = 4;
        retryBase = 2;
    }
    return self;
}

- (void)dealloc { [api release]; [conv release]; [toolHandler release]; [super dealloc]; }
- (void)setToolHandler:(id)h { if (h != toolHandler) { [toolHandler release]; toolHandler = [h retain]; } }
- (BOOL)isWaitingForTools { return waitingTools; }
- (void)setMaxTokens:(int)n { maxTokens = n; }
- (void)setStallSeconds:(int)s maxRetries:(int)n retryBase:(double)b { stallSeconds = s; maxRetries = n; retryBase = b; }
- (BOOL)isDone { return done; }
- (PCConversation *)conversation { return conv; }

- (void)tell:(NSString *)kind info:(NSDictionary *)info {
    if ([delegate respondsToSelector:@selector(turn:event:info:)]) [delegate turn:self event:kind info:info];
}

- (void)sendPart {
    parts++;
    stream = [[PCStream alloc] initWithAPI:api body:[conv requestBodyWithMaxTokens:maxTokens]
                                     betas:[conv betas] delegate:self];
    [stream setStallSeconds:stallSeconds];
    [stream setMaxRetries:maxRetries];
    [stream setRetryBase:retryBase];
    [stream start];
}

- (void)start {
    if (parts > 0) return;
    [self retain];   /* until done */
    [self sendPart];
}

- (void)cancel {
    if (done) return;
    cancelled = YES;
    if (waitingTools) { if ([toolHandler respondsToSelector:@selector(cancelTools)]) [toolHandler cancelTools]; return; }
    [stream cancel];
}

/* error results for every call (no handler, or the round limit) */
static NSArray *errorResults (NSArray *uses, NSString *why) {
    NSMutableArray *r = [NSMutableArray array];
    NSEnumerator *e = [uses objectEnumerator];
    NSDictionary *u;
    while ((u = [e nextObject]))
        [r addObject:[NSDictionary dictionaryWithObjectsAndKeys:@"tool_result", @"type", [u objectForKey:@"id"] ?: @"", @"tool_use_id",
                      why, @"content", [NSNumber numberWithBool:YES], @"is_error", nil]];
    return r;
}

- (void)toolResults:(NSArray *)results {
    if (!waitingTools) return;
    waitingTools = NO;
    [conv appendToolResults:results];
    [self tell:@"toolResults" info:[NSDictionary dictionaryWithObject:results forKey:@"results"]];
    if (cancelled) {
        NSMutableDictionary *out = [NSMutableDictionary dictionaryWithObject:[NSNumber numberWithBool:YES] forKey:@"cancelled"];
        [self finish:out];
        return;
    }
    toolRounds++;
    [self sendPart];
}

- (void)finish:(NSMutableDictionary *)info {
    done = YES;
    [toolHandler release];
    toolHandler = nil;
    [info setObject:[NSNumber numberWithDouble:cost] forKey:@"cost"];
    [self tell:@"done" info:info];
    delegate = nil;
    [self autorelease];
}

- (void)stream:(PCStream *)s event:(NSString *)kind info:(NSDictionary *)info {
    if (![kind isEqualToString:@"finished"]) { [self tell:kind info:info]; return; }
    [stream release];
    stream = nil;

    NSString *json = [info objectForKey:@"messageJSON"];
    NSString *stop = [info objectForKey:@"stopReason"];
    NSString *model = [info objectForKey:@"model"] != nil ? [info objectForKey:@"model"] : [conv model];
    NSString *error = [info objectForKey:@"error"];
    BOOL wasCancelled = [[info objectForKey:@"cancelled"] boolValue];

    /* "File `file_x` not found.": the attachment was deleted or expired */
    NSString *emsg = [info objectForKey:@"errorMessage"];
    if (error != nil && json == nil && [[info objectForKey:@"errorType"] isEqual:@"not_found_error"] && recoveries < 5) {
        NSRange a = [emsg rangeOfString:@"`file_"];
        NSRange z = a.location != NSNotFound ? [emsg rangeOfString:@"`" options:0 range:NSMakeRange (a.location + 1, [emsg length] - a.location - 1)] : a;
        NSString *fid = z.location != NSNotFound ? [emsg substringWithRange:NSMakeRange (a.location + 1, z.location - a.location - 1)] : nil;
        if (fid != nil && [[conv fileIDsInUse] containsObject:fid] && ![[conv missingFiles] containsObject:fid]) {
            recoveries++;
            [conv markFileMissing:fid];
            [self tell:@"fileMissing" info:[NSDictionary dictionaryWithObject:fid forKey:@"file_id"]];
            parts--;
            [self sendPart];
            return;
        }
    }
    double partCost = PCCostForUsage (model, [info objectForKey:@"usage"]);
    cost += partCost;

    NSMutableDictionary *meta = [NSMutableDictionary dictionary];
    [meta setObject:model forKey:@"model"];
    [meta setObject:[NSNumber numberWithDouble:partCost] forKey:@"cost"];
    if ([conv effort] != nil) [meta setObject:[conv effort] forKey:@"effort"];
    NSString *keys[] = { @"usage", @"stopReason", @"stopDetails", @"inputTransformations", @"error", @"errorType" };
    int i;
    for (i = 0; i < 6; i++) if ([info objectForKey:keys[i]] != nil) [meta setObject:[info objectForKey:keys[i]] forKey:keys[i]];
    if (wasCancelled) [meta setObject:[NSNumber numberWithBool:YES] forKey:@"cancelled"];
    BOOL clean = error == nil && !wasCancelled;
    if (!clean || [stop isEqualToString:@"refusal"]) [meta setObject:[NSNumber numberWithBool:YES] forKey:@"textOnly"];

    PCMessage *m = nil;
    if (json != nil || (clean && [stop isEqualToString:@"refusal"])) {
        /* a refusal before any output still gets a (non-replayed) record */
        m = [conv appendAssistantJSON:json != nil ? json : @"{\"role\":\"assistant\",\"content\":[]}" meta:meta];
    }

    if (clean && [stop isEqualToString:@"pause_turn"] && !cancelled && pauses < MAX_PARTS - 1 && m != nil) {
        pauses++;
        [self tell:@"continuing" info:[NSDictionary dictionaryWithObject:[NSNumber numberWithInt:parts + 1] forKey:@"part"]];
        [self sendPart];
        return;
    }
    NSArray *uses = clean && [stop isEqualToString:@"tool_use"] && !cancelled && m != nil ? [conv unansweredToolUses] : nil;
    if ([uses count] > 0 && toolRounds <= MAX_TOOL_ROUNDS) {
        waitingTools = YES;
        [self tell:@"tools" info:[NSDictionary dictionaryWithObject:uses forKey:@"uses"]];
        if (toolRounds == MAX_TOOL_ROUNDS)
            [self toolResults:errorResults (uses, @"Not run: this reply has used tools many times. Stop here and tell the user what you've done so far.")];
        else if ([toolHandler respondsToSelector:@selector(turn:runTools:)]) [toolHandler turn:self runTools:uses];
        else [self toolResults:errorResults (uses, @"Tools aren't available here.")];
        return;
    }
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    if (m != nil) [out setObject:m forKey:@"message"];
    if (stop != nil) [out setObject:stop forKey:@"stopReason"];
    if ([info objectForKey:@"stopDetails"] != nil) [out setObject:[info objectForKey:@"stopDetails"] forKey:@"stopDetails"];
    if (error != nil) [out setObject:error forKey:@"error"];
    if (wasCancelled || cancelled) [out setObject:[NSNumber numberWithBool:YES] forKey:@"cancelled"];
    if ([[conv missingFiles] count] > 0) [out setObject:[[conv missingFiles] allObjects] forKey:@"missingFiles"];
    [self finish:out];
}
@end
