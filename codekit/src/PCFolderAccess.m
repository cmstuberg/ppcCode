#import "PCFolderAccess.h"
#import "PCSSH.h"
#include <sys/stat.h>
#include <sys/param.h>
#include <stdlib.h>

NSString *PCCommandsName (PCCommandsMode c) {
    return c == PCCommandsAlways ? @"Always" : (c == PCCommandsNever ? @"Never" : @"Ask");
}

static NSString *normalizeRemote (NSString *url) {
    NSString *spec, *p;
    if (!PCSplitRemote (url, &spec, &p)) return nil;
    NSMutableArray *parts = [NSMutableArray array];
    NSEnumerator *e = [[p componentsSeparatedByString:@"/"] objectEnumerator];
    NSString *c;
    while ((c = [e nextObject])) {
        if ([c length] == 0 || [c isEqualToString:@"."]) continue;
        if ([c isEqualToString:@".."]) { if ([parts count] > 0) [parts removeLastObject]; continue; }
        [parts addObject:c];
    }
    return PCRemoteURL (spec, [@"/" stringByAppendingString:[parts componentsJoinedByString:@"/"]]);
}

NSString *PCResolvePath (NSString *path, NSString *base) {
    if ([path length] == 0) return nil;
    if ([path hasPrefix:@"ssh://"]) return normalizeRemote (path);
    if (![path isAbsolutePath] && [base hasPrefix:@"ssh://"]) return normalizeRemote ([[base stringByAppendingString:@"/"] stringByAppendingString:path]);
    if ([path hasPrefix:@"~"]) path = [path stringByExpandingTildeInPath];
    if (![path isAbsolutePath]) {
        if ([base length] == 0) return nil;
        path = [base stringByAppendingPathComponent:path];
    }
    /* remove "." and ".." by hand: standardizing alone may leave a leading ".." */
    NSMutableArray *parts = [NSMutableArray array];
    NSEnumerator *e = [[path pathComponents] objectEnumerator];
    NSString *c;
    while ((c = [e nextObject])) {
        if ([c isEqualToString:@"/"] || [c isEqualToString:@"."] || [c length] == 0) continue;
        if ([c isEqualToString:@".."]) { if ([parts count] > 0) [parts removeLastObject]; continue; }
        [parts addObject:c];
    }
    /* follow symlinks for the longest part that exists, then add the rest */
    NSFileManager *fm = [NSFileManager defaultManager];
    int n = (int) [parts count], k;
    for (k = n; k >= 0; k--) {
        NSString *head = [@"/" stringByAppendingString:[[parts subarrayWithRange:NSMakeRange (0, k)] componentsJoinedByString:@"/"]];
        if (k > 0 && ![fm fileExistsAtPath:head]) {
            /* a dangling symlink also counts as existing: follow it */
            struct stat st;
            if (lstat ([head fileSystemRepresentation], &st) != 0) continue;
        }
        NSString *real = k > 0 ? [head stringByResolvingSymlinksInPath] : @"/";
        /* stringByResolvingSymlinksInPath leaves /private off for /tmp, /var, /etc */
        if (k > 0) {
            char buf[PATH_MAX];
            if (realpath ([head fileSystemRepresentation], buf) != NULL)
                real = [fm stringWithFileSystemRepresentation:buf length:strlen (buf)];
        }
        NSArray *rest = [parts subarrayWithRange:NSMakeRange (k, n - k)];
        NSString *out = real;
        NSEnumerator *re = [rest objectEnumerator];
        while ((c = [re nextObject])) out = [out stringByAppendingPathComponent:c];
        return out;
    }
    return path;
}

@implementation PCFolderGrant

+ (PCFolderGrant *)grantWithPath:(NSString *)p write:(BOOL)w commands:(PCCommandsMode)c {
    PCFolderGrant *g = [[[PCFolderGrant alloc] init] autorelease];
    g->path = [PCResolvePath (p, nil) copy];
    g->write = w;
    g->commands = c;
    g->granted = [[NSDate date] retain];
    return g;
}

- (void)dealloc { [path release]; [granted release]; [system release]; [super dealloc]; }
- (BOOL)isRemote { return [path hasPrefix:@"ssh://"]; }
- (NSString *)remoteSpec { NSString *s = nil; return PCSplitRemote (path, &s, NULL) ? s : nil; }
- (NSString *)remotePath { NSString *p = nil; return PCSplitRemote (path, NULL, &p) ? p : nil; }
- (NSString *)displayPath { return [self isRemote] ? PCRemoteDisplay (path) : path; }
- (NSString *)system { return system; }
- (void)setSystem:(NSString *)s { if (s != system) { [system release]; system = [s copy]; } }
- (NSString *)path { return path; }
- (NSString *)name { return [path lastPathComponent]; }
- (BOOL)canWrite { return write; }
- (void)setCanWrite:(BOOL)b { write = b; }
- (PCCommandsMode)commands { return commands; }
- (void)setCommands:(PCCommandsMode)c { commands = c; }
- (NSDate *)granted { return granted; }

- (BOOL)contains:(NSString *)r {
    if (r == nil || path == nil) return NO;
    if ([r isEqualToString:path]) return YES;
    NSString *root = [path isEqualToString:@"/"] ? path : [path stringByAppendingString:@"/"];
    return [r hasPrefix:root];
}

- (NSDictionary *)state {
    NSMutableDictionary *d = [NSMutableDictionary dictionaryWithObjectsAndKeys:path, @"path", [NSNumber numberWithBool:write], @"write",
                              PCCommandsName (commands), @"commands", nil];
    if (system != nil) [d setObject:system forKey:@"system"];
    return d;
}

- (NSDictionary *)plist {
    NSMutableDictionary *d = [NSMutableDictionary dictionaryWithObjectsAndKeys:path, @"path", [NSNumber numberWithBool:write], @"write",
                              [NSNumber numberWithInt:commands], @"commands", granted, @"granted", nil];
    if (system != nil) [d setObject:system forKey:@"system"];
    return d;
}

+ (PCFolderGrant *)grantWithPlist:(NSDictionary *)p {
    NSString *path = [p objectForKey:@"path"];
    if (![path isKindOfClass:[NSString class]] || (![path isAbsolutePath] && !PCSplitRemote (path, NULL, NULL))) return nil;
    PCFolderGrant *g = [[[PCFolderGrant alloc] init] autorelease];
    g->path = [path copy];
    g->write = [[p objectForKey:@"write"] boolValue];
    int c = [[p objectForKey:@"commands"] intValue];
    g->commands = c >= PCCommandsNever && c <= PCCommandsAlways ? c : PCCommandsAsk;
    g->granted = [([p objectForKey:@"granted"] ?: [NSDate date]) retain];
    if ([[p objectForKey:@"system"] isKindOfClass:[NSString class]]) g->system = [[p objectForKey:@"system"] copy];
    return g;
}
@end

@implementation PCFolderAccess

- (id)initWithFile:(NSString *)f {
    if ((self = [super init])) {
        file = [f copy];
        grants = [[NSMutableArray alloc] init];
        [self reload];
    }
    return self;
}

- (void)dealloc { [file release]; [grants release]; [super dealloc]; }

/* in place: a grant object someone holds (a tool call) stays the one in the list */
- (void)reload {
    if (file == nil) return;
    NSMutableArray *now = [NSMutableArray array];
    NSEnumerator *e = [[NSArray arrayWithContentsOfFile:file] objectEnumerator];
    NSDictionary *p;
    while ((p = [e nextObject])) {
        PCFolderGrant *g = [p isKindOfClass:[NSDictionary class]] ? [PCFolderGrant grantWithPlist:p] : nil;
        if (g == nil) continue;
        PCFolderGrant *old = [self grantForFolder:[g path]];
        if (old != nil) { [old setCanWrite:[g canWrite]]; [old setCommands:[g commands]]; [old setSystem:[g system]]; g = old; }
        [now addObject:g];
    }
    [grants setArray:now];
}

- (NSArray *)grants { return grants; }

- (PCFolderGrant *)grantForFolder:(NSString *)p {
    NSString *r = PCResolvePath (p, nil);
    NSEnumerator *e = [grants objectEnumerator];
    PCFolderGrant *g;
    while ((g = [e nextObject])) if ([[g path] isEqualToString:r]) return g;
    return nil;
}

- (PCFolderGrant *)grantContaining:(NSString *)r {
    PCFolderGrant *best = nil, *g;
    NSEnumerator *e = [grants objectEnumerator];
    while ((g = [e nextObject]))
        if ([g contains:r] && (best == nil || [[g path] length] > [[best path] length])) best = g;
    return best;
}

- (PCFolderGrant *)grantFolder:(NSString *)p write:(BOOL)w commands:(PCCommandsMode)c {
    BOOL dir = NO;
    NSString *r = PCResolvePath (p, nil);
    if (r == nil || ![[NSFileManager defaultManager] fileExistsAtPath:r isDirectory:&dir] || !dir) return nil;
    PCFolderGrant *old = [self grantForFolder:r];
    if (old != nil) { [old setCanWrite:w]; [old setCommands:c]; return old; }
    PCFolderGrant *g = [PCFolderGrant grantWithPath:r write:w commands:c];
    [grants addObject:g];
    return g;
}

- (PCFolderGrant *)grantRemoteFolder:(NSString *)url write:(BOOL)w commands:(PCCommandsMode)c system:(NSString *)sys {
    NSString *r = PCResolvePath (url, nil);
    if (r == nil || ![r hasPrefix:@"ssh://"]) return nil;
    PCFolderGrant *g = [self grantForFolder:r];
    if (g == nil) { g = [PCFolderGrant grantWithPath:r write:w commands:c]; [grants addObject:g]; }
    else { [g setCanWrite:w]; [g setCommands:c]; }
    [g setSystem:sys];
    return g;
}

- (void)revokeFolder:(NSString *)p {
    PCFolderGrant *g = [self grantForFolder:p];
    if (g != nil) [grants removeObjectIdenticalTo:g];
}

- (BOOL)save {
    if (file == nil) return YES;
    NSMutableArray *a = [NSMutableArray array];
    NSEnumerator *e = [grants objectEnumerator];
    PCFolderGrant *g;
    while ((g = [e nextObject])) [a addObject:[g plist]];
    [[NSFileManager defaultManager] createDirectoryAtPath:[file stringByDeletingLastPathComponent] attributes:nil];
    if (![a writeToFile:file atomically:YES]) return NO;
    chmod ([file fileSystemRepresentation], 0600);
    return YES;
}
@end
