#import "PCChatSession.h"
#import "PCModels.h"

@interface PCChatSession (Private)
- (void)setStatus:(NSString *)s;
- (void)tell:(BOOL)full;
@end

@implementation PCChatSession

- (id)initWithConversation:(PCConversation *)c library:(PCLibrary *)l {
    if ((self = [super init])) {
        conv = [c retain]; library = [l retain];
        open = [[NSMutableSet alloc] init];
        testEvents = [[NSMutableArray alloc] init];
    }
    return self;
}

- (void)dealloc {
    [conv release]; [library release]; [live release]; [liveText release]; [status release]; [error release];
    [open release]; [testEvents release]; [tools release]; [toolFolders release];
    [super dealloc];
}

- (PCConversation *)conversation { return conv; }
- (void)setDelegate:(id)d { delegate = d; }
- (id)delegate { return delegate; }
- (BOOL)isBusy { return turn != nil; }
- (NSArray *)liveBlocks { return live; }
- (NSString *)status { return status; }
- (NSString *)error { return error; }
- (void)clearError { [error release]; error = nil; }
- (NSMutableSet *)openThinking { return open; }
- (NSMutableArray *)testEvents { return testEvents; }
- (PCToolCall *)pendingApproval { return [tools pendingApproval]; }
- (void)answer:(PCToolCall *)c allow:(BOOL)allow {
    [self setStatus:allow ? [[c summary] stringByAppendingString:@"..."] : @"Thinking..."];
    [tools answer:c allow:allow];
    [self tell:NO];
}

/* --- PCToolSession's approver --- */
- (void)toolSession:(PCToolSession *)s approve:(PCToolCall *)c {
    [self setStatus:@"Waiting for your OK to run a command"];
    [self tell:NO];
    if ([delegate respondsToSelector:@selector(session:needsApproval:)]) [delegate session:self needsApproval:c];
    else [s answer:c allow:NO];
}
- (void)toolSession:(PCToolSession *)s stoppedAsking:(PCToolCall *)c {
    if ([delegate respondsToSelector:@selector(session:stoppedAsking:)]) [delegate session:self stoppedAsking:c];
}
- (void)toolSession:(PCToolSession *)s willRun:(PCToolCall *)c {
    [self setStatus:[[c summary] stringByAppendingString:@"..."]];
    [self tell:NO];
}

- (void)setStatus:(NSString *)s { if (s != status) { [status release]; status = [s copy]; } }

- (void)tell:(BOOL)full {
    if ([delegate respondsToSelector:@selector(sessionChanged:full:)]) [delegate sessionChanged:self full:full];
}

- (BOOL)startWithAPI:(PCAPI *)api {
    if (turn != nil || api == nil || ![conv awaitingReply]) return NO;
    [library claim:conv by:@"ppcCode"];   /* the ppccode tool won't send here meanwhile */
    [self clearError];
    [live release]; live = [[NSMutableArray alloc] init];
    [liveText release]; liveText = [[NSMutableDictionary alloc] init];
    [self setStatus:@"Thinking..."];
    turn = [[PCTurn alloc] initWithAPI:api conversation:conv delegate:self];
    NSArray *fs = [conv folderPaths];
    if ([fs count] > 0 || [[conv activeClientTools] count] > 0) {
        if (tools == nil || ![fs isEqual:toolFolders]) {
            PCClientTools *ct = [[[PCClientTools alloc] initWithAccess:[library folderAccess] folders:fs] autorelease];
            [ct setBackupDir:[library backupsDir]];
            [tools release];
            tools = [[PCToolSession alloc] initWithTools:ct approver:self];
            [toolFolders release];
            toolFolders = [fs copy];
        }
        [turn setToolHandler:tools];
    }
    [turn start];
    [self tell:YES];
    return YES;
}

- (void)cancel { [turn cancel]; }

- (void)putBlock:(NSDictionary *)b at:(int)i {
    while ((int) [live count] <= i) [live addObject:[NSDictionary dictionary]];
    [live replaceObjectAtIndex:i withObject:b];
}

- (void)turn:(PCTurn *)t event:(NSString *)kind info:(NSDictionary *)info {
    [testEvents addObject:kind];
    int i = [[info objectForKey:@"index"] intValue];
    if ([kind isEqual:@"started"]) {          /* a retry starts over */
        [live removeAllObjects];
        [liveText removeAllObjects];
        [self setStatus:@"Thinking..."];
    } else if ([kind isEqual:@"block"]) {
        NSDictionary *b = [info objectForKey:@"block"];
        [self putBlock:b at:i];
        NSString *type = [b objectForKey:@"type"];
        if ([type isEqual:@"text"] || [type isEqual:@"thinking"])
            [liveText setObject:[NSMutableString stringWithString:[b objectForKey:type] ?: @""] forKey:[NSNumber numberWithInt:i]];
        [self setStatus:[type isEqual:@"thinking"] ? @"Thinking..." : ([type isEqual:@"server_tool_use"] ? @"Searching..." : nil)];
    } else if ([kind isEqual:@"delta"]) {
        NSMutableString *s = [liveText objectForKey:[NSNumber numberWithInt:i]];
        if (s == nil || i >= (int) [live count]) return;
        [s appendString:[info objectForKey:@"text"]];
        NSMutableDictionary *b = [NSMutableDictionary dictionaryWithDictionary:[live objectAtIndex:i]];
        [b setObject:s forKey:[[info objectForKey:@"kind"] isEqual:@"thinking"] ? @"thinking" : @"text"];
        [self putBlock:b at:i];
        if ([[info objectForKey:@"kind"] isEqual:@"text"]) [self setStatus:nil];
    } else if ([kind isEqual:@"blockDone"]) {
        [self putBlock:[info objectForKey:@"block"] at:i];
    } else if ([kind isEqual:@"retrying"]) {
        [self setStatus:[NSString stringWithFormat:@"%@ Trying again in %.0f s...", [info objectForKey:@"reason"],
                         MAX (1, [[info objectForKey:@"seconds"] doubleValue])]];
    } else if ([kind isEqual:@"continuing"]) {
        [self setStatus:@"Still working (searching)..."];
        [self tell:YES];   /* the paused part was saved */
        [live removeAllObjects];
        [liveText removeAllObjects];
        return;
    } else if ([kind isEqual:@"tools"] || [kind isEqual:@"toolResults"]) {
        /* the reply so far (with its tool calls), then their results, are stored */
        [self setStatus:[kind isEqual:@"tools"] ? @"Working in your folders..." : @"Thinking..."];
        [live removeAllObjects];
        [liveText removeAllObjects];
        [library save:conv];
        [self tell:YES];
        return;
    } else if ([kind isEqual:@"fileMissing"]) {
        [self setStatus:@"An attachment is no longer stored; carrying on without it..."];
    } else if ([kind isEqual:@"done"]) {
        [turn autorelease]; turn = nil;
        [live release]; live = nil;
        [liveText release]; liveText = nil;
        [self setStatus:nil];
        if ([info objectForKey:@"message"] == nil && [info objectForKey:@"error"] != nil) error = [[info objectForKey:@"error"] copy];
        [library save:conv];
        [library unclaim:conv];
        if ([delegate respondsToSelector:@selector(sessionEnded:cancelled:)])
            [delegate sessionEnded:self cancelled:[[info objectForKey:@"cancelled"] boolValue]];
        [self tell:YES];
        return;
    }
    [self tell:NO];
}
@end
