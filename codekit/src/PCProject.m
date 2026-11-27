#import "PCProject.h"
#import "PCFiles.h"
#import "PCJSON.h"

NSString *PCCombinedInstructions (NSString *global, NSString *project) {
    NSString *g = [global stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *p = [project stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([g length] > 0 && [p length] > 0) return [NSString stringWithFormat:@"%@\n\n%@", g, p];
    return [g length] > 0 ? g : (p != nil ? p : @"");
}

@implementation PCProject

- (id)initWithName:(NSString *)n {
    if ((self = [super init])) {
        CFUUIDRef u = CFUUIDCreate (NULL);
        ident = (NSString *) CFUUIDCreateString (NULL, u);
        CFRelease (u);
        name = [n copy];
        instructions = [@"" retain];
        files = [[NSMutableArray alloc] init];
        folders = [[NSMutableArray alloc] init];
        created = [[NSDate date] retain];
    }
    return self;
}

- (void)dealloc { [ident release]; [name release]; [instructions release]; [files release]; [folders release]; [created release]; [super dealloc]; }
- (NSArray *)folders { return [[folders copy] autorelease]; }   /* a snapshot: callers keep it */
- (void)addFolder:(NSString *)p { if (p != nil && ![folders containsObject:p]) [folders addObject:p]; }
- (void)removeFolder:(NSString *)p { [folders removeObject:p]; }
- (NSString *)ident { return ident; }
- (NSString *)name { return name; }
- (void)setName:(NSString *)n { if (n != name) { [name release]; name = [n copy]; } }
- (NSString *)instructions { return instructions; }
- (void)setInstructions:(NSString *)s { if (s != instructions) { [instructions release]; instructions = [(s ? s : @"") copy]; } }
- (NSArray *)files { return files; }

- (void)addFile:(NSDictionary *)r {
    NSEnumerator *e = [files objectEnumerator];
    NSDictionary *f;
    while ((f = [e nextObject])) if ([[f objectForKey:@"file_id"] isEqual:[r objectForKey:@"file_id"]]) return;
    [files addObject:PCPlistSafe (r)];
}

- (void)removeFileID:(NSString *)fid {
    int i;
    for (i = (int) [files count] - 1; i >= 0; i--)
        if ([[[files objectAtIndex:i] objectForKey:@"file_id"] isEqual:fid]) [files removeObjectAtIndex:i];
}

- (double)estimatedTokens {
    double t = 0;
    NSEnumerator *e = [files objectEnumerator];
    NSDictionary *f;
    while ((f = [e nextObject])) t += PCEstimateTokens (f);
    return t;
}

- (PCConversation *)newConversationWithGlobalInstructions:(NSString *)global {
    PCConversation *c = [[[PCConversation alloc] init] autorelease];
    [c setInstructions:PCCombinedInstructions (global, instructions)];
    [c setPreambleFiles:files];
    [c setExtra:[NSDictionary dictionaryWithObject:ident forKey:@"project"]];
    return c;
}

- (NSDictionary *)plist {
    return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithInt:1], @"version", ident, @"id", name, @"name",
            instructions, @"instructions", files, @"files", folders, @"folders", created, @"created", nil];
}

+ (PCProject *)projectWithPlist:(NSDictionary *)p {
    if (![[p objectForKey:@"id"] isKindOfClass:[NSString class]]) return nil;
    PCProject *pr = [[[PCProject alloc] initWithName:[p objectForKey:@"name"] ? [p objectForKey:@"name"] : @"Project"] autorelease];
    [pr->ident release]; pr->ident = [[p objectForKey:@"id"] copy];
    if ([[p objectForKey:@"instructions"] isKindOfClass:[NSString class]]) [pr setInstructions:[p objectForKey:@"instructions"]];
    NSEnumerator *e = [[p objectForKey:@"files"] isKindOfClass:[NSArray class]] ? [[p objectForKey:@"files"] objectEnumerator] : nil;
    NSDictionary *f;
    while ((f = [e nextObject])) if ([f isKindOfClass:[NSDictionary class]] && [f objectForKey:@"file_id"]) [pr->files addObject:f];
    NSEnumerator *fe = [[p objectForKey:@"folders"] isKindOfClass:[NSArray class]] ? [[p objectForKey:@"folders"] objectEnumerator] : nil;
    NSString *fp;
    while ((fp = [fe nextObject])) if ([fp isKindOfClass:[NSString class]]) [pr addFolder:fp];
    if ([[p objectForKey:@"created"] isKindOfClass:[NSDate class]]) { [pr->created release]; pr->created = [[p objectForKey:@"created"] retain]; }
    return pr;
}
@end
