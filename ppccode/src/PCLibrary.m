#import "PCLibrary.h"
#import "PCSettings.h"
#include <signal.h>
#include <unistd.h>

NSString *PCLibraryCleanedNotification = @"PCLibraryCleaned";

static NSString *envDir (const char *var, NSString *fallback) {
    const char *v = getenv (var);
    return v != NULL && *v ? [NSString stringWithUTF8String:v] : fallback;
}

static int newestFirst (id a, id b, void *ctx) { return [[b modified] compare:[a modified]]; }

@implementation PCLibrary

- (id)init {
    if ((self = [super init])) {
        support = [envDir ("PPCCODE_SUPPORT_DIR", [@"~/Library/Application Support/ppcCode" stringByExpandingTildeInPath]) copy];
        caches = [envDir ("PPCCODE_CACHE_DIR", [@"~/Library/Caches/ppcCode" stringByExpandingTildeInPath]) copy];
        NSFileManager *fm = [NSFileManager defaultManager];
        NSString *cd = [support stringByAppendingPathComponent:@"Conversations"];
        [fm createDirectoryAtPath:support attributes:nil];
        [fm createDirectoryAtPath:cd attributes:nil];
        [fm createDirectoryAtPath:caches attributes:nil];
        conversations = [[NSMutableArray alloc] init];
        mtimes = [[NSMutableDictionary alloc] init];
        NSEnumerator *e = [[fm directoryContentsAtPath:cd] objectEnumerator];
        NSString *f;
        while ((f = [e nextObject])) {
            if (![[f pathExtension] isEqual:@"plist"]) continue;
            NSString *full = [cd stringByAppendingPathComponent:f];
            PCConversation *c = [PCConversation conversationWithPlist:[NSDictionary dictionaryWithContentsOfFile:full]];
            if (c == nil) continue;
            [conversations addObject:c];
            NSDate *m = [[fm fileAttributesAtPath:full traverseLink:NO] objectForKey:NSFileModificationDate];
            if (m != nil) [mtimes setObject:m forKey:[c ident]];
        }
        [conversations sortUsingFunction:newestFirst context:NULL];
        files = [[PCFileStore alloc] initWithPath:[support stringByAppendingPathComponent:@"files.plist"]];
        projects = [[NSMutableArray alloc] init];
        NSArray *pl = [[NSDictionary dictionaryWithContentsOfFile:[support stringByAppendingPathComponent:@"projects.plist"]] objectForKey:@"projects"];
        NSEnumerator *pe = [pl isKindOfClass:[NSArray class]] ? [pl objectEnumerator] : nil;
        NSDictionary *pd;
        while ((pd = [pe nextObject])) { PCProject *p = [PCProject projectWithPlist:pd]; if (p != nil) [projects addObject:p]; }
    }
    return self;
}

- (void)dealloc { [support release]; [caches release]; [conversations release]; [files release]; [projects release]; [mtimes release]; [folderAccess release]; [super dealloc]; }
- (NSArray *)projects { return projects; }

- (PCProject *)projectWithID:(NSString *)ident {
    NSEnumerator *e = [projects objectEnumerator];
    PCProject *p;
    while ((p = [e nextObject])) if ([[p ident] isEqual:ident]) return p;
    return nil;
}

- (PCProject *)projectOf:(PCConversation *)c { return [self projectWithID:[[c extra] objectForKey:@"project"]]; }
- (void)addProject:(PCProject *)p { [projects addObject:p]; [self saveProjects]; }
- (void)removeProject:(PCProject *)p { [projects removeObjectIdenticalTo:p]; [self saveProjects]; }

- (BOOL)saveProjects {
    NSMutableArray *a = [NSMutableArray array];
    NSEnumerator *e = [projects objectEnumerator];
    PCProject *p;
    while ((p = [e nextObject])) [a addObject:[p plist]];
    return [[NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithInt:1], @"version", a, @"projects", nil]
            writeToFile:[support stringByAppendingPathComponent:@"projects.plist"] atomically:YES];
}

- (double)totalCost {
    double t = 0;
    NSEnumerator *e = [conversations objectEnumerator];
    PCConversation *c;
    while ((c = [e nextObject])) {
        NSEnumerator *me = [[c messages] objectEnumerator];
        PCMessage *m;
        while ((m = [me nextObject])) t += [[[m meta] objectForKey:@"cost"] doubleValue];
    }
    return t;
}
- (NSArray *)conversations { return conversations; }
- (PCFileStore *)files { return files; }
- (NSString *)supportDir { return support; }
- (NSString *)backupsDir { return [support stringByAppendingPathComponent:@"Backups"]; }
- (PCFolderAccess *)folderAccess {
    if (folderAccess == nil) folderAccess = [[PCFolderAccess alloc] initWithFile:[support stringByAppendingPathComponent:@"Folders.plist"]];
    return folderAccess;
}
- (NSArray *)projectFolderPathsFor:(PCConversation *)c {
    PCProject *p = [self projectOf:c];
    return p != nil ? [p folders] : [NSArray array];
}

- (NSArray *)folderPathsFor:(PCConversation *)c {
    NSArray *given = [[c extra] objectForKey:@"projectFolders"] ?: [NSArray array];
    NSMutableArray *a = [NSMutableArray array];
    NSEnumerator *e = [[c folderPaths] objectEnumerator];
    NSString *p;
    while ((p = [e nextObject])) if (![given containsObject:p]) [a addObject:p];   /* shared in the chat itself */
    e = [[self projectFolderPathsFor:c] objectEnumerator];
    while ((p = [e nextObject])) if (![a containsObject:p]) [a addObject:p];
    return a;
}

- (void)applyProjectFolders:(PCConversation *)c {
    NSArray *paths = [self folderPathsFor:c], *pf = [self projectFolderPathsFor:c];
    [c setFolders:[self folderStatesFor:paths]];
    NSMutableDictionary *x = [NSMutableDictionary dictionaryWithDictionary:[c extra]];
    if ([pf count] > 0) [x setObject:[[pf copy] autorelease] forKey:@"projectFolders"]; else [x removeObjectForKey:@"projectFolders"];
    [c setExtra:x];
}

- (NSArray *)folderStatesFor:(NSArray *)paths {
    NSMutableArray *a = [NSMutableArray array];
    NSEnumerator *e = [paths objectEnumerator];
    NSString *p;
    while ((p = [e nextObject])) {
        PCFolderGrant *g = [[self folderAccess] grantForFolder:p];
        if (g != nil) [a addObject:[g state]];
    }
    return a;
}
- (NSString *)preparedDir { return [caches stringByAppendingPathComponent:@"prepared"]; }
- (NSString *)searchTextDir { return [support stringByAppendingPathComponent:@"SearchText"]; }

- (NSDictionary *)fileRecordForID:(NSString *)fid {
    NSDictionary *r;
    @synchronized (files) { r = [[[files recordForFileID:fid] retain] autorelease]; }
    return r;
}

- (NSString *)fileNameForID:(NSString *)fid {
    NSDictionary *r = [self fileRecordForID:fid];
    return [r objectForKey:@"originalName"] ?: [r objectForKey:@"name"];
}

- (NSString *)fileTextForID:(NSString *)fid {
    NSString *sha = [[self fileRecordForID:fid] objectForKey:@"sha256"];
    if ([sha length] == 0) return nil;
    NSData *d = [NSData dataWithContentsOfFile:[[self searchTextDir] stringByAppendingPathComponent:[sha stringByAppendingPathExtension:@"txt"]]];
    return d != nil ? [[[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] autorelease] : nil;
}

- (PCConversation *)conversationWithID:(NSString *)ident {
    NSEnumerator *e = [conversations objectEnumerator];
    PCConversation *c;
    while ((c = [e nextObject])) if ([[c ident] isEqual:ident]) return c;
    return nil;
}

- (PCConversation *)newConversation { return [self newConversationInProject:nil]; }

- (PCConversation *)newConversationInProject:(PCProject *)p {
    PCConversation *c = p != nil ? [p newConversationWithGlobalInstructions:[PCSettings instructions]]
                                 : [[[PCConversation alloc] init] autorelease];
    [c setModel:[PCSettings defaultModel]];
    [c setEffort:[PCSettings defaultEffort]];
    [c setShowThinking:[PCSettings showThinking]];
    [c setWebTools:[PCSettings webTools]];
    if (p == nil) [c setInstructions:[PCSettings instructions]];
    [c setPrefixMismatch:@"drop_block"];
    return c;
}

- (NSString *)pathFor:(PCConversation *)c {
    return [[support stringByAppendingPathComponent:@"Conversations"] stringByAppendingPathComponent:[[c ident] stringByAppendingPathExtension:@"plist"]];
}

- (BOOL)save:(PCConversation *)c {
    if ([conversations indexOfObjectIdenticalTo:c] == NSNotFound) [conversations insertObject:c atIndex:0];
    else [conversations sortUsingFunction:newestFirst context:NULL];
    BOOL ok = [[c plist] writeToFile:[self pathFor:c] atomically:YES];
    NSDate *m = [[[NSFileManager defaultManager] fileAttributesAtPath:[self pathFor:c] traverseLink:NO] objectForKey:NSFileModificationDate];
    if (m != nil) [mtimes setObject:m forKey:[c ident]];
    return ok;
}

- (NSArray *)refreshFromDiskSkipping:(NSSet *)skip {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *cd = [support stringByAppendingPathComponent:@"Conversations"];
    NSMutableArray *changed = [NSMutableArray array];
    NSEnumerator *e = [[fm directoryContentsAtPath:cd] objectEnumerator];
    NSString *f;
    while ((f = [e nextObject])) {
        if (![[f pathExtension] isEqual:@"plist"]) continue;
        NSString *full = [cd stringByAppendingPathComponent:f], *ident = [f stringByDeletingPathExtension];
        NSDate *m = [[fm fileAttributesAtPath:full traverseLink:NO] objectForKey:NSFileModificationDate];
        NSDate *known = [mtimes objectForKey:ident];
        if (m == nil || (known != nil && [m compare:known] != NSOrderedDescending) || [skip containsObject:ident]) continue;
        PCConversation *fresh = [PCConversation conversationWithPlist:[NSDictionary dictionaryWithContentsOfFile:full]];
        if (fresh == nil) continue;
        PCConversation *have = [self conversationWithID:ident];
        if (have != nil) [have takeStateFrom:fresh];
        else { [conversations addObject:fresh]; have = fresh; }
        [mtimes setObject:m forKey:ident];
        [changed addObject:have];
    }
    if ([changed count] > 0) [conversations sortUsingFunction:newestFirst context:NULL];
    return changed;
}

- (NSString *)lockPathFor:(PCConversation *)c {
    return [[[self pathFor:c] stringByDeletingPathExtension] stringByAppendingPathExtension:@"lock"];
}

- (void)claim:(PCConversation *)c by:(NSString *)program {
    [[NSString stringWithFormat:@"%d\n%@\n", (int) getpid (), program] writeToFile:[self lockPathFor:c] atomically:YES
                                                                         encoding:NSUTF8StringEncoding error:NULL];
}

- (void)unclaim:(PCConversation *)c {
    NSString *p = [self lockPathFor:c];
    NSArray *l = [[NSString stringWithContentsOfFile:p encoding:NSUTF8StringEncoding error:NULL] componentsSeparatedByString:@"\n"];
    if ([l count] > 0 && [[l objectAtIndex:0] intValue] == (int) getpid ()) [[NSFileManager defaultManager] removeFileAtPath:p handler:nil];
}

- (NSString *)claimantOf:(PCConversation *)c {
    NSString *p = [self lockPathFor:c];
    NSArray *l = [[NSString stringWithContentsOfFile:p encoding:NSUTF8StringEncoding error:NULL] componentsSeparatedByString:@"\n"];
    if ([l count] < 2) return nil;
    int pid = [[l objectAtIndex:0] intValue];
    if (pid <= 0 || pid == (int) getpid ()) return nil;
    if (kill (pid, 0) != 0) { [[NSFileManager defaultManager] removeFileAtPath:p handler:nil]; return nil; }   /* it's gone */
    return [l objectAtIndex:1];
}

- (PCConversation *)latestChatInFolder:(NSString *)path {
    NSEnumerator *e = [conversations objectEnumerator];   /* newest first */
    PCConversation *c;
    while ((c = [e nextObject])) if ([[c folderPaths] containsObject:path]) return c;
    return nil;
}

- (void)remove:(PCConversation *)c {
    [[NSFileManager defaultManager] removeFileAtPath:[self pathFor:c] handler:nil];
    [mtimes removeObjectForKey:[c ident]];
    [conversations removeObjectIdenticalTo:c];
}

- (NSSet *)fileIDsInUseWith:(NSSet *)extra {
    NSMutableSet *s = [NSMutableSet setWithSet:extra != nil ? extra : [NSSet set]];
    NSEnumerator *e = [conversations objectEnumerator];
    PCConversation *c;
    while ((c = [e nextObject])) [s unionSet:[c fileIDsInUse]];
    NSEnumerator *pe = [projects objectEnumerator];
    PCProject *p;
    while ((p = [pe nextObject])) {
        NSEnumerator *fe = [[p files] objectEnumerator];
        NSDictionary *f;
        while ((f = [fe nextObject])) if ([f objectForKey:@"file_id"]) [s addObject:[f objectForKey:@"file_id"]];
    }
    return s;
}

- (void)cleanUpFilesKeeping:(NSSet *)extra {
    PCAPI *api = [PCSettings api];
    if (api == nil) return;
    NSArray *job = [NSArray arrayWithObjects:api, [self fileIDsInUseWith:extra], nil];
    [NSThread detachNewThreadSelector:@selector(cleanJob:) toTarget:self withObject:job];
}

- (void)cleanJob:(NSArray *)job {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSArray *bad = nil;
    NSArray *gone;
    @synchronized (files) {
        gone = [[files deleteUnusedExcept:[job objectAtIndex:1] api:[job objectAtIndex:0] errors:&bad] retain];
        [files save];
    }
    [self performSelectorOnMainThread:@selector(cleaned:) withObject:gone waitUntilDone:NO];
    [gone release];
    [pool release];
}

- (void)cleaned:(NSArray *)gone {
    [[NSNotificationCenter defaultCenter] postNotificationName:PCLibraryCleanedNotification object:self
                                                      userInfo:[NSDictionary dictionaryWithObject:gone forKey:@"deleted"]];
}
@end
