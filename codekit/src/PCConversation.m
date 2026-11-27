#import "PCConversation.h"
#import "PCClientTools.h"
#import "PCSSH.h"
#import "PCJSON.h"
#import "PCModels.h"

#define BETA_FALLBACK @"server-side-fallback-2026-07-01"
#define BETA_BINDING  @"thinking-binding-controls-2026-08-01"
#define BETA_INLINE_TOOLS @"inline-tools-2026-09-15"

static NSString *newIdent (void) {
    CFUUIDRef u = CFUUIDCreate (NULL);
    NSString *s = (NSString *) CFUUIDCreateString (NULL, u);
    CFRelease (u);
    return [s autorelease];
}

@implementation PCMessage

+ (PCMessage *)messageWithRole:(NSString *)r json:(NSString *)j {
    PCMessage *m = [[[PCMessage alloc] init] autorelease];
    m->role = [r copy];
    m->json = [j copy];
    m->meta = [[NSMutableDictionary alloc] init];
    return m;
}

- (void)dealloc { [role release]; [json release]; [meta release]; [super dealloc]; }
- (NSString *)role { return role; }
- (NSString *)json { return json; }
- (NSMutableDictionary *)meta { return meta; }

- (NSArray *)content {
    NSDictionary *o = PCObjectFromJSONString (json);
    id c = [o isKindOfClass:[NSDictionary class]] ? [o objectForKey:@"content"] : nil;
    if ([c isKindOfClass:[NSString class]])
        return [NSArray arrayWithObject:[NSDictionary dictionaryWithObjectsAndKeys:@"text", @"type", c, @"text", nil]];
    return [c isKindOfClass:[NSArray class]] ? c : [NSArray array];
}

- (NSString *)text {
    NSMutableArray *parts = [NSMutableArray array];
    NSEnumerator *e = [[self content] objectEnumerator];
    NSDictionary *b;
    while ((b = [e nextObject]))
        if ([[b objectForKey:@"type"] isEqualToString:@"text"] && [b objectForKey:@"text"] != nil)
            [parts addObject:[b objectForKey:@"text"]];
    return [parts componentsJoinedByString:@""];
}

static BOOL isThinking (NSString *t) {
    return [t isEqualToString:@"thinking"] || [t isEqualToString:@"redacted_thinking"];
}

static NSString *fileIDOf (NSDictionary *b) {
    NSDictionary *src = [b objectForKey:@"source"];
    if (![src isKindOfClass:[NSDictionary class]] || ![[src objectForKey:@"type"] isEqual:@"file"]) return nil;
    return [src objectForKey:@"file_id"];
}

- (NSSet *)fileIDs {
    NSMutableSet *s = [NSMutableSet set];
    NSEnumerator *e = [[self content] objectEnumerator];
    NSDictionary *b;
    while ((b = [e nextObject])) if (fileIDOf (b) != nil) [s addObject:fileIDOf (b)];
    return s;
}

- (NSString *)replayJSON { return [self replayJSONMissing:nil]; }

- (NSString *)replayJSONMissing:(NSSet *)missing {
    if ([role isEqualToString:@"user"] && [missing count] > 0 && [[self fileIDs] intersectsSet:missing]) {
        NSMutableArray *out = [NSMutableArray array];
        NSEnumerator *e = [[self content] objectEnumerator];
        NSDictionary *b;
        while ((b = [e nextObject])) {
            if (fileIDOf (b) != nil && [missing containsObject:fileIDOf (b)]) {
                NSString *t = [b objectForKey:@"title"] != nil ? [b objectForKey:@"title"] : ([[b objectForKey:@"type"] isEqual:@"image"] ? @"an image" : @"a document");
                b = [NSDictionary dictionaryWithObjectsAndKeys:@"text", @"type",
                     [NSString stringWithFormat:@"[The user attached %@ here. It has since been deleted from storage, so it can't be shown again; earlier replies that used it saw the original.]", t], @"text", nil];
            }
            [out addObject:b];
        }
        return PCJSONFromObject ([NSDictionary dictionaryWithObjectsAndKeys:role, @"role", out, @"content", nil]);
    }
    if (![role isEqualToString:@"assistant"]) return json;
    NSArray *blocks = [self content];
    NSMutableArray *out = [NSMutableArray array];
    BOOL textOnly = [[meta objectForKey:@"textOnly"] boolValue];
    unsigned i, n = [blocks count], lastFallback = 0;
    BOOL hasFallback = NO;
    NSMutableSet *results = [NSMutableSet set];   /* tool_use_ids that have a result */
    for (i = 0; i < n; i++) {
        NSDictionary *b = [blocks objectAtIndex:i];
        NSString *t = [b objectForKey:@"type"];
        if ([t isEqualToString:@"fallback"]) { lastFallback = i; hasFallback = YES; }
        if ([t hasSuffix:@"_tool_result"] && [b objectForKey:@"tool_use_id"] != nil)
            [results addObject:[b objectForKey:@"tool_use_id"]];
    }
    for (i = 0; i < n; i++) {
        NSDictionary *b = [blocks objectAtIndex:i];
        NSString *t = [b objectForKey:@"type"];
        if (textOnly) {
            if ([t isEqualToString:@"text"] && [[b objectForKey:@"text"] length] > 0)
                [out addObject:[NSDictionary dictionaryWithObjectsAndKeys:@"text", @"type", [b objectForKey:@"text"], @"text", nil]];
            continue;
        }
        if (isThinking (t)) {
            if (hasFallback && i < lastFallback) continue;
            if ([t isEqualToString:@"thinking"] && [[b objectForKey:@"signature"] length] == 0) continue;
        }
        if ([t isEqualToString:@"tool_use"] && hasFallback && i < lastFallback) continue;
        if ([t isEqualToString:@"server_tool_use"] && ![results containsObject:[b objectForKey:@"id"]]) continue;
        if ([t isEqualToString:@"text"] && [[b objectForKey:@"text"] length] == 0 && [b objectForKey:@"citations"] == nil) continue;
        [out addObject:b];
    }
    /* nothing but a fallback marker / thinking is not a reply */
    BOOL any = NO;
    NSEnumerator *e = [out objectEnumerator];
    NSDictionary *b;
    while ((b = [e nextObject])) {
        NSString *t = [b objectForKey:@"type"];
        if (!isThinking (t) && ![t isEqualToString:@"fallback"]) { any = YES; break; }
    }
    if (!any) return nil;
    return PCJSONFromObject ([NSDictionary dictionaryWithObjectsAndKeys:@"assistant", @"role", out, @"content", nil]);
}

- (NSDictionary *)plist {
    return [NSDictionary dictionaryWithObjectsAndKeys:role, @"role", json, @"json", meta, @"meta", nil];
}

+ (PCMessage *)messageWithPlist:(NSDictionary *)p {
    NSString *r = [p objectForKey:@"role"], *j = [p objectForKey:@"json"];
    if (![r isKindOfClass:[NSString class]] || ![j isKindOfClass:[NSString class]]) return nil;
    PCMessage *m = [PCMessage messageWithRole:r json:j];
    NSDictionary *mt = [p objectForKey:@"meta"];
    if ([mt isKindOfClass:[NSDictionary class]]) [m->meta addEntriesFromDictionary:mt];
    return m;
}
@end

NSArray *PCUserContent (NSString *text, NSArray *files) {
    NSMutableArray *c = [NSMutableArray array];
    NSEnumerator *e = [files objectEnumerator];
    NSDictionary *f;
    while ((f = [e nextObject])) {
        NSString *kind = [[f objectForKey:@"kind"] isEqualToString:@"image"] ? @"image" : @"document";
        NSDictionary *src = [NSDictionary dictionaryWithObjectsAndKeys:@"file", @"type", [f objectForKey:@"file_id"], @"file_id", nil];
        NSMutableDictionary *b = [NSMutableDictionary dictionaryWithObjectsAndKeys:kind, @"type", src, @"source", nil];
        if ([kind isEqualToString:@"document"] && [[f objectForKey:@"name"] length] > 0)
            [b setObject:[f objectForKey:@"name"] forKey:@"title"];
        [c addObject:b];
    }
    if ([text length] > 0)
        [c addObject:[NSDictionary dictionaryWithObjectsAndKeys:@"text", @"type", text, @"text", nil]];
    return c;
}

@implementation PCConversation

- (id)init {
    if ((self = [super init])) {
        ident = [newIdent () retain];
        title = [@"New Chat" retain];
        model = [PC_DEFAULT_MODEL retain];
        effort = [@"medium" retain];
        system = [@"" retain];
        prefixMismatch = [@"drop_block" retain];
        created = [[NSDate date] retain];
        modified = [created retain];
        messages = [[NSMutableArray alloc] init];
        extra = [[NSDictionary alloc] init];
        missing = [[NSMutableSet alloc] init];
    }
    return self;
}

- (void)setPreambleFiles:(NSArray *)records { if (!locked) { [preamble release]; preamble = [records copy]; } }
- (NSArray *)preambleFiles { return preamble; }
- (void)queueFiles:(NSArray *)records { [preamble release]; preamble = [records count] > 0 ? [records copy] : nil; }
- (void)markFileMissing:(NSString *)fid { if (fid != nil) [missing addObject:fid]; }
- (NSSet *)missingFiles { return missing; }

- (NSSet *)fileIDsInUse {
    NSMutableSet *s = [NSMutableSet set];
    NSEnumerator *e = [messages objectEnumerator];
    PCMessage *m;
    while ((m = [e nextObject])) [s unionSet:[m fileIDs]];
    e = [preamble objectEnumerator];
    NSDictionary *r;
    while ((r = [e nextObject])) if ([r objectForKey:@"file_id"]) [s addObject:[r objectForKey:@"file_id"]];
    return s;
}

- (void)dealloc {
    [ident release]; [title release]; [model release]; [effort release]; [system release];
    [pendingSystem release]; [pendingFolders release]; [prefixMismatch release]; [created release]; [modified release];
    [messages release]; [extra release]; [preamble release]; [missing release];
    [super dealloc];
}

#define SETTER(var, val) do { if (val != var) { [var release]; var = [val copy]; } } while (0)

- (NSString *)ident { return ident; }
- (NSString *)title { return title; }
- (void)setTitle:(NSString *)t { SETTER (title, t); }
- (NSString *)model { return model; }
- (void)setModel:(NSString *)m { SETTER (model, m); }
- (NSString *)effort { return effort; }
- (void)setEffort:(NSString *)e { SETTER (effort, e); }
- (BOOL)showThinking { return showThinking; }
- (void)setShowThinking:(BOOL)b { showThinking = b; }
- (BOOL)webTools { return webTools; }
- (BOOL)setWebTools:(BOOL)b { if (locked) return b == webTools; webTools = b; return YES; }
- (NSString *)system { return system; }
- (BOOL)isLocked { return locked; }
- (NSDate *)created { return created; }
- (NSDate *)modified { return modified; }
- (NSArray *)messages { return messages; }
- (NSDictionary *)extra { return extra; }
- (void)setExtra:(NSDictionary *)d { SETTER (extra, d); }
- (NSString *)prefixMismatch { return prefixMismatch; }
- (void)setPrefixMismatch:(NSString *)s { SETTER (prefixMismatch, s); }

- (void)setInstructions:(NSString *)s {
    if (s == nil) s = @"";
    if (!locked) { SETTER (system, s); return; }
    SETTER (pendingSystem, s);
}

- (NSString *)currentInstructions {
    if (pendingSystem != nil) return pendingSystem;
    int i;
    for (i = (int) [messages count] - 1; i >= 0; i--) {
        PCMessage *m = [messages objectAtIndex:i];
        if ([[m role] isEqual:@"system"] && [[m meta] objectForKey:@"instructions"] != nil) return [[m meta] objectForKey:@"instructions"];
    }
    return system;
}

- (void)touch { [modified release]; modified = [[NSDate date] retain]; }

- (PCMessage *)append:(PCMessage *)m {
    [messages addObject:m];
    [self touch];
    return m;
}

/* --- shared folders --- */

- (NSDictionary *)lastNoteWith:(NSString *)key {
    int i;
    for (i = (int) [messages count] - 1; i >= 0; i--) {
        PCMessage *m = [messages objectAtIndex:i];
        if ([[m role] isEqual:@"system"] && [[m meta] objectForKey:key] != nil) return [m meta];
    }
    return nil;
}

- (NSArray *)toldFolders { return [[self lastNoteWith:@"folders"] objectForKey:@"folders"] ?: [NSArray array]; }
- (NSArray *)activeClientTools { return [[self lastNoteWith:@"tools"] objectForKey:@"tools"] ?: [NSArray array]; }
- (NSArray *)folders { return pendingFolders != nil ? pendingFolders : [self toldFolders]; }

- (NSArray *)folderPaths {
    NSMutableArray *a = [NSMutableArray array];
    NSEnumerator *e = [[self folders] objectEnumerator];
    NSDictionary *f;
    while ((f = [e nextObject])) if ([f objectForKey:@"path"] != nil) [a addObject:[f objectForKey:@"path"]];
    return a;
}

- (void)setFolders:(NSArray *)states {
    if (states == nil) states = [NSArray array];
    [pendingFolders release];
    pendingFolders = [states isEqual:[self toldFolders]] ? nil : [states copy];
}

static NSString *macOSVersion (void) {
    NSDictionary *v = [NSDictionary dictionaryWithContentsOfFile:@"/System/Library/CoreServices/SystemVersion.plist"];
    return [v objectForKey:@"ProductVersion"] ?: @"10.x";
}

/* the system message telling Claude about the folders and the tools it now has */
- (NSMutableArray *)folderNoteBlocks:(NSArray **)toolsOut {
    NSArray *fs = pendingFolders;
    BOOL anyCommands = NO;
    NSEnumerator *e = [fs objectEnumerator];
    NSDictionary *f;
    while ((f = [e nextObject])) if (![[f objectForKey:@"commands"] isEqual:@"Never"]) anyCommands = YES;
    NSMutableArray *want = [NSMutableArray array];
    if ([fs count] > 0) [want addObject:@"str_replace_based_edit_tool"];
    if (anyCommands) [want addObject:@"bash"];
    NSArray *have = [self activeClientTools];
    NSMutableArray *blocks = [NSMutableArray array];
    e = [have objectEnumerator];
    NSString *t;
    while ((t = [e nextObject])) if (![want containsObject:t])
        [blocks addObject:[NSDictionary dictionaryWithObjectsAndKeys:@"tool_removal", @"type",
            [NSDictionary dictionaryWithObjectsAndKeys:@"tool_reference", @"type", t, @"name", nil], @"tool", nil]];
    e = [want objectEnumerator];
    while ((t = [e nextObject])) if (![have containsObject:t]) {
        NSDictionary *def = [t isEqual:@"bash"]
            ? [NSDictionary dictionaryWithObjectsAndKeys:@"bash_20250124", @"type", @"bash", @"name", nil]
            : [NSDictionary dictionaryWithObjectsAndKeys:@"text_editor_20250728", @"type", t, @"name", nil];
        [blocks addObject:[NSDictionary dictionaryWithObjectsAndKeys:@"tool_addition", @"type",
            [NSDictionary dictionaryWithObjectsAndKeys:@"tool_definition", @"type", def, @"definition", nil], @"tool", nil]];
    }
    NSMutableString *text = [NSMutableString string];
    if ([fs count] == 0)
        [text appendString:@"The user has stopped sharing folders with you in this conversation: you can no longer read or change their files or run commands."];
    else {
        [text appendString:@"The user has shared these folders on their Mac with you:\n"];
        e = [fs objectEnumerator];
        BOOL anyRemote = NO;
        NSDictionary *shellAt = nil;   /* commands run on the machine of the first folder allowing them */
        while ((f = [e nextObject])) {
            NSString *c = [f objectForKey:@"commands"], *spec = nil;
            if (shellAt == nil && ![c isEqual:@"Never"]) shellAt = f;
            NSString *where = @"";
            if (PCSplitRemote ([f objectForKey:@"path"], &spec, NULL)) {
                anyRemote = YES;
                where = [NSString stringWithFormat:@" (on the machine %@%@)", spec,
                         [f objectForKey:@"system"] ? [NSString stringWithFormat:@": %@", [f objectForKey:@"system"]] : @""];
            }
            [text appendFormat:@"- %@%@: %@; %@\n", PCRemoteDisplay ([f objectForKey:@"path"]), where,
                [[f objectForKey:@"write"] boolValue] ? @"read and write" : @"read only",
                [c isEqual:@"Never"] ? @"no shell commands" : ([c isEqual:@"Always"] ? @"shell commands allowed"
                                                                : @"shell commands run once the user approves each one")];
        }
        [text appendString:@"Use str_replace_based_edit_tool to look at and change files, with absolute paths inside these folders"];
        if (anyCommands) [text appendString:@", and bash for shell commands (it starts in the first folder that allows them)"];
        [text appendFormat:@". Anything outside these folders is refused. This Mac runs Mac OS X %@ on PowerPC.", macOSVersion ()];
        if (anyRemote)
            [text appendString:@" Folders on other machines are reached over SSH: write their paths as machine:/path (as listed above) for str_replace_based_edit_tool."];
        NSString *shellSpec = nil;
        if (anyCommands && PCSplitRemote ([shellAt objectForKey:@"path"], &shellSpec, NULL))
            [text appendFormat:@" Shell commands run on %@ (%@), starting in %@, and can only reach that machine's files.", shellSpec,
                [shellAt objectForKey:@"system"] ?: @"over SSH", PCRemoteDisplay ([shellAt objectForKey:@"path"])];
        else if (anyCommands)
            [text appendFormat:@" Shell: %@. Keep commands simple and portable.", PCShellDescription ()];
    }
    [blocks addObject:[NSDictionary dictionaryWithObjectsAndKeys:@"text", @"type", text, @"text", nil]];
    *toolsOut = want;
    return blocks;
}

/* tool_use blocks (client tools) in the last reply with no result after them */
- (NSArray *)unansweredToolUses {
    int i;
    for (i = (int) [messages count] - 1; i >= 0; i--) {
        PCMessage *m = [messages objectAtIndex:i];
        if ([[m role] isEqual:@"system"]) continue;
        if (![[m role] isEqual:@"assistant"]) return [NSArray array];
        NSString *r = [m replayJSONMissing:missing];
        NSArray *content = r != nil ? [PCObjectFromJSONString (r) objectForKey:@"content"] : nil;
        NSMutableArray *uses = [NSMutableArray array];
        NSEnumerator *e = [content objectEnumerator];
        NSDictionary *b;
        while ((b = [e nextObject])) if ([[b objectForKey:@"type"] isEqual:@"tool_use"]) [uses addObject:b];
        return uses;
    }
    return [NSArray array];
}

- (PCMessage *)appendToolResults:(NSArray *)results {
    NSString *j = PCJSONFromObject ([NSDictionary dictionaryWithObjectsAndKeys:@"user", @"role", results, @"content", nil]);
    PCMessage *m = [self append:[PCMessage messageWithRole:@"user" json:j]];
    [[m meta] setObject:[NSDate date] forKey:@"date"];
    [[m meta] setObject:[NSNumber numberWithBool:YES] forKey:@"toolResults"];
    return m;
}

- (PCMessage *)appendUserContent:(NSArray *)content {
    NSArray *unanswered = [self unansweredToolUses];
    if ([unanswered count] > 0) {   /* every tool call gets a result, first */
        NSMutableArray *c = [NSMutableArray array];
        NSEnumerator *e = [unanswered objectEnumerator];
        NSDictionary *u;
        while ((u = [e nextObject]))
            [c addObject:[NSDictionary dictionaryWithObjectsAndKeys:@"tool_result", @"type", [u objectForKey:@"id"], @"tool_use_id",
                          @"Not run: the reply stopped before this tool call ran.", @"content", [NSNumber numberWithBool:YES], @"is_error", nil]];
        [c addObjectsFromArray:content];
        content = c;
    }
    if ([preamble count] > 0) {   /* project files go first, once */
        NSMutableArray *c = [NSMutableArray arrayWithArray:PCUserContent (nil, preamble)];
        [c addObjectsFromArray:content];
        content = c;
    }
    [preamble release];
    preamble = nil;
    locked = YES;
    NSString *j = PCJSONFromObject ([NSDictionary dictionaryWithObjectsAndKeys:@"user", @"role", content, @"content", nil]);
    PCMessage *m = [self append:[PCMessage messageWithRole:@"user" json:j]];
    [[m meta] setObject:[NSDate date] forKey:@"date"];
    if (pendingSystem != nil || pendingFolders != nil) {
        /* a mid-conversation system message must follow a user message; one message
         * carries both an instructions change and a folders change */
        NSString *note = pendingSystem == nil ? nil : ([pendingSystem length] > 0
            ? [NSString stringWithFormat:@"The user changed the instructions for this conversation. From now on, follow these instead of the earlier ones:\n\n%@", pendingSystem]
            : @"The user removed the custom instructions for this conversation. From now on, ignore the earlier ones.");
        id body = note;
        NSArray *nowTools = nil;
        if (pendingFolders != nil) {
            NSMutableArray *blocks = [self folderNoteBlocks:&nowTools];
            if (note != nil) [blocks addObject:[NSDictionary dictionaryWithObjectsAndKeys:@"text", @"type", note, @"text", nil]];
            body = blocks;
        }
        NSString *sj = PCJSONFromObject ([NSDictionary dictionaryWithObjectsAndKeys:@"system", @"role", body, @"content", nil]);
        PCMessage *s = [self append:[PCMessage messageWithRole:@"system" json:sj]];
        if (pendingSystem != nil) [[s meta] setObject:pendingSystem forKey:@"instructions"];
        if (pendingFolders != nil) {
            [[s meta] setObject:pendingFolders forKey:@"folders"];
            [[s meta] setObject:nowTools forKey:@"tools"];
        }
        [pendingSystem release];
        pendingSystem = nil;
        [pendingFolders release];
        pendingFolders = nil;
    }
    return m;
}

- (PCMessage *)appendUserText:(NSString *)text {
    return [self appendUserContent:PCUserContent (text, nil)];
}

- (PCMessage *)appendAssistantJSON:(NSString *)j meta:(NSDictionary *)mt {
    PCMessage *m = [PCMessage messageWithRole:@"assistant" json:j];
    if (mt != nil) [[m meta] addEntriesFromDictionary:PCPlistSafe (mt)];
    if ([[m meta] objectForKey:@"date"] == nil) [[m meta] setObject:[NSDate date] forKey:@"date"];
    return [self append:m];
}

- (void)truncateToMessage:(PCMessage *)msg {
    unsigned i = [messages indexOfObjectIdenticalTo:msg];
    if (i == NSNotFound) return;
    [messages removeObjectsInRange:NSMakeRange (i, [messages count] - i)];
    [self touch];
}

- (BOOL)awaitingReply {
    int i;
    for (i = (int) [messages count] - 1; i >= 0; i--) {
        NSString *r = [[messages objectAtIndex:i] role];
        if ([r isEqualToString:@"system"]) continue;
        return [r isEqualToString:@"user"];
    }
    return NO;
}

- (BOOL)usesFallbacks { return [[PCModelInfo (model) objectForKey:@"fallbacks"] boolValue]; }

- (NSArray *)betas {
    NSMutableArray *b = [NSMutableArray arrayWithObject:BETA_BINDING];
    if ([self usesFallbacks]) [b addObject:BETA_FALLBACK];
    /* once tools were defined in a message, every later request needs the header */
    if ([self lastNoteWith:@"tools"] != nil) [b addObject:BETA_INLINE_TOOLS];
    return b;
}

- (NSArray *)tools {
    if (!webTools) return nil;
    return [NSArray arrayWithObjects:
        [NSDictionary dictionaryWithObjectsAndKeys:@"web_search_20260209", @"type", @"web_search", @"name", nil],
        [NSDictionary dictionaryWithObjectsAndKeys:@"web_fetch_20260209", @"type", @"web_fetch", @"name", nil], nil];
}

- (NSData *)requestBodyWithMaxTokens:(int)maxTokens {
    NSMutableDictionary *b = [NSMutableDictionary dictionary];
    [b setObject:model forKey:@"model"];
    [b setObject:[NSNumber numberWithInt:maxTokens] forKey:@"max_tokens"];
    [b setObject:[NSNumber numberWithBool:YES] forKey:@"stream"];
    /* automatic prompt caching: the whole history is the stable prefix */
    [b setObject:[NSDictionary dictionaryWithObject:@"ephemeral" forKey:@"type"] forKey:@"cache_control"];
    if ([system length] > 0)
        [b setObject:[NSArray arrayWithObject:[NSDictionary dictionaryWithObjectsAndKeys:@"text", @"type", system, @"text", nil]]
              forKey:@"system"];
    if ([self tools] != nil) [b setObject:[self tools] forKey:@"tools"];
    [b setObject:[NSDictionary dictionaryWithObjectsAndKeys:@"adaptive", @"type",
                  showThinking ? @"summarized" : @"omitted", @"display",
                  [NSDictionary dictionaryWithObject:prefixMismatch forKey:@"prefix_mismatch_behavior"], @"block_binding", nil]
          forKey:@"thinking"];
    [b setObject:[NSDictionary dictionaryWithObject:effort forKey:@"effort"] forKey:@"output_config"];
    if ([self usesFallbacks]) [b setObject:@"default" forKey:@"fallbacks"];

    /* Raw JSON, as stored. A system note must be followed by an assistant turn or
     * be last: if its reply never came (refused, cancelled), it moves past the user
     * messages that follow it. Done the same way every time, so it's stable. */
    NSMutableArray *msgs = [NSMutableArray array], *held = [NSMutableArray array];
    NSEnumerator *e = [messages objectEnumerator];
    PCMessage *m;
    while ((m = [e nextObject])) {
        NSString *r = [m replayJSONMissing:missing];
        if (r == nil) continue;
        NSData *d = [r dataUsingEncoding:NSUTF8StringEncoding];
        if ([[m role] isEqualToString:@"system"]) { [held addObject:d]; continue; }
        if ([[m role] isEqualToString:@"assistant"]) { [msgs addObjectsFromArray:held]; [held removeAllObjects]; }
        [msgs addObject:d];
    }
    [msgs addObjectsFromArray:held];
    [b setObject:msgs forKey:@"messages"];
    return [PCJSONFromObject (b) dataUsingEncoding:NSUTF8StringEncoding];
}

- (NSDictionary *)plist {
    NSMutableArray *ms = [NSMutableArray array];
    NSEnumerator *e = [messages objectEnumerator];
    PCMessage *m;
    while ((m = [e nextObject])) [ms addObject:[m plist]];
    NSMutableDictionary *p = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithInt:1], @"version", ident, @"id", title, @"title", model, @"model",
        effort, @"effort", system, @"system", created, @"created", modified, @"modified",
        [NSNumber numberWithBool:webTools], @"webTools", [NSNumber numberWithBool:showThinking], @"showThinking",
        [NSNumber numberWithBool:locked], @"locked", prefixMismatch, @"prefixMismatch", ms, @"messages",
        extra, @"extra", nil];
    if (pendingSystem != nil) [p setObject:pendingSystem forKey:@"pendingSystem"];
    if (pendingFolders != nil) [p setObject:pendingFolders forKey:@"pendingFolders"];
    if (preamble != nil) [p setObject:PCPlistSafe (preamble) forKey:@"preamble"];
    if ([missing count] > 0) [p setObject:[missing allObjects] forKey:@"missingFiles"];
    return p;
}

static id get (NSDictionary *p, NSString *k, Class c) {
    id v = [p objectForKey:k];
    return [v isKindOfClass:c] ? v : nil;
}

- (void)takeStateFrom:(PCConversation *)o {
    if (o == nil || o == self) return;
    SETTER (title, o->title); SETTER (model, o->model); SETTER (effort, o->effort); SETTER (system, o->system);
    SETTER (pendingSystem, o->pendingSystem); SETTER (prefixMismatch, o->prefixMismatch); SETTER (extra, o->extra);
    [pendingFolders release]; pendingFolders = [o->pendingFolders copy];
    [preamble release]; preamble = [o->preamble copy];
    [created release]; created = [o->created retain];
    [modified release]; modified = [o->modified retain];
    webTools = o->webTools; showThinking = o->showThinking; locked = o->locked;
    [messages setArray:o->messages];
    [missing setSet:o->missing];
}

+ (PCConversation *)conversationWithPlist:(NSDictionary *)p {
    if (![p isKindOfClass:[NSDictionary class]] || get (p, @"id", [NSString class]) == nil) return nil;
    PCConversation *c = [[[PCConversation alloc] init] autorelease];
    [c->ident release]; c->ident = [get (p, @"id", [NSString class]) copy];
    if (get (p, @"title", [NSString class])) [c setTitle:get (p, @"title", [NSString class])];
    if (get (p, @"model", [NSString class])) [c setModel:get (p, @"model", [NSString class])];
    if (get (p, @"effort", [NSString class])) [c setEffort:get (p, @"effort", [NSString class])];
    if (get (p, @"system", [NSString class])) { [c->system release]; c->system = [get (p, @"system", [NSString class]) copy]; }
    if (get (p, @"pendingSystem", [NSString class])) c->pendingSystem = [get (p, @"pendingSystem", [NSString class]) copy];
    if (get (p, @"pendingFolders", [NSArray class])) c->pendingFolders = [get (p, @"pendingFolders", [NSArray class]) copy];
    if (get (p, @"prefixMismatch", [NSString class])) [c setPrefixMismatch:get (p, @"prefixMismatch", [NSString class])];
    if (get (p, @"created", [NSDate class])) { [c->created release]; c->created = [get (p, @"created", [NSDate class]) retain]; }
    c->webTools = [get (p, @"webTools", [NSNumber class]) boolValue];
    c->showThinking = [get (p, @"showThinking", [NSNumber class]) boolValue];
    c->locked = [get (p, @"locked", [NSNumber class]) boolValue];
    if (get (p, @"extra", [NSDictionary class])) [c setExtra:get (p, @"extra", [NSDictionary class])];
    if (get (p, @"preamble", [NSArray class])) c->preamble = [get (p, @"preamble", [NSArray class]) copy];
    if (get (p, @"missingFiles", [NSArray class])) [c->missing addObjectsFromArray:get (p, @"missingFiles", [NSArray class])];
    NSEnumerator *e = [get (p, @"messages", [NSArray class]) objectEnumerator];
    NSDictionary *mp;
    while ((mp = [e nextObject])) {
        PCMessage *m = [PCMessage messageWithPlist:mp];
        if (m != nil) [c->messages addObject:m];
    }
    if (get (p, @"modified", [NSDate class])) { [c->modified release]; c->modified = [get (p, @"modified", [NSDate class]) retain]; }
    return c;
}
@end
