#import "PCClientTools.h"
#include <sys/types.h>
#include <sys/wait.h>
#include <sys/select.h>
#include <sys/stat.h>
#include <signal.h>
#include <unistd.h>
#include <fcntl.h>
#include <errno.h>
#include <string.h>

extern char **environ;

#define MAX_READ_BYTES (10 * 1024 * 1024)   /* view: bigger files are refused */
#define MAX_VIEW_CHARS 100000
#define MAX_DIR_ENTRIES 1000
#define CWD_MARK "__CODEKIT_CWD__="

static BOOL isFile (NSString *p) { return [[NSFileManager defaultManager] isExecutableFileAtPath:p]; }

NSString *PCShellPath (void) {
    NSString *o = [[[NSProcessInfo processInfo] environment] objectForKey:@"CODEKIT_SHELL"];   /* tests */
    if ([o length] > 0 && isFile (o)) return o;
    return isFile (@"/opt/local/bin/bash") ? @"/opt/local/bin/bash" : @"/bin/bash";
}

static BOOL hasMacPorts (void) { return [[NSFileManager defaultManager] fileExistsAtPath:@"/opt/local/bin"]; }

NSString *PCShellDescription (void) {
    static NSString *desc = nil;
    if (desc != nil) return desc;
    NSString *sh = PCShellPath (), *ver = nil;
    NSTask *t = [[[NSTask alloc] init] autorelease];
    NSPipe *p = [NSPipe pipe];
    [t setLaunchPath:sh];
    [t setArguments:[NSArray arrayWithObjects:@"-c", @"echo $BASH_VERSION", nil]];
    [t setStandardOutput:p];
    [t setStandardError:[NSFileHandle fileHandleWithNullDevice]];
    NS_DURING
        [t launch];
        NSData *d = [[p fileHandleForReading] readDataToEndOfFile];
        [t waitUntilExit];
        ver = [[[[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] autorelease]
               stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NS_HANDLER
    NS_ENDHANDLER
    if ([ver length] > 0) { NSRange r = [ver rangeOfString:@"("]; if (r.location != NSNotFound) ver = [ver substringToIndex:r.location]; }
    desc = [[NSString alloc] initWithFormat:@"GNU bash %@ (%@); %@", [ver length] > 0 ? ver : @"(version unknown)", sh,
            hasMacPorts () ? @"MacPorts tools in /opt/local/bin come first on the PATH, then the system's old BSD tools"
                           : @"the system's command-line tools are old BSD versions without GNU options"];
    return desc;
}

NSDictionary *PCEditorToolDefinition (void) {
    return [NSDictionary dictionaryWithObjectsAndKeys:@"text_editor_20250728", @"type", PC_TOOL_EDITOR, @"name", nil];
}
NSDictionary *PCBashToolDefinition (void) {
    return [NSDictionary dictionaryWithObjectsAndKeys:@"bash_20250124", @"type", PC_TOOL_BASH, @"name", nil];
}

static NSString *shortPath (NSString *p) {
    NSArray *c = [p pathComponents];
    if ([c count] <= 2) return p;
    return [[c subarrayWithRange:NSMakeRange ([c count] - 2, 2)] componentsJoinedByString:@"/"];
}

NSString *PCToolUseSummary (NSDictionary *u) {
    NSDictionary *in = [u objectForKey:@"input"];
    if (![in isKindOfClass:[NSDictionary class]]) in = [NSDictionary dictionary];
    NSString *name = [u objectForKey:@"name"];
    if ([name isEqual:PC_TOOL_BASH]) {
        if ([[in objectForKey:@"restart"] boolValue]) return @"Restarted the shell";
        NSString *c = [in objectForKey:@"command"];
        if (![c isKindOfClass:[NSString class]]) c = @"";
        c = [[c componentsSeparatedByString:@"\n"] objectAtIndex:0];
        if ([c length] > 90) c = [[c substringToIndex:87] stringByAppendingString:@"..."];
        return [@"Ran: " stringByAppendingString:c];
    }
    if ([name isEqual:PC_TOOL_EDITOR]) {
        NSString *cmd = [in objectForKey:@"command"], *p = [in objectForKey:@"path"];
        NSString *what = [p isKindOfClass:[NSString class]] ? shortPath (p) : @"a file";
        if ([cmd isEqual:@"view"]) return [@"Read " stringByAppendingString:what];
        if ([cmd isEqual:@"create"]) return [@"Wrote " stringByAppendingString:what];
        return [@"Edited " stringByAppendingString:what];
    }
    return [NSString stringWithFormat:@"Used %@", name];
}

@implementation PCToolCall
- (void)dealloc { [use release]; [path release]; [grant release]; [summary release]; [result release]; [super dealloc]; }
- (NSDictionary *)use { return use; }
- (NSString *)toolUseID { return [use objectForKey:@"id"]; }
- (NSString *)name { return [use objectForKey:@"name"]; }
- (NSDictionary *)input { id i = [use objectForKey:@"input"]; return [i isKindOfClass:[NSDictionary class]] ? i : [NSDictionary dictionary]; }
- (NSString *)path { return path; }
- (PCFolderGrant *)grant { return grant; }
- (NSString *)summary { return summary; }
- (NSString *)command {
    id c = [[self input] objectForKey:@"command"];
    return [[self name] isEqualToString:PC_TOOL_BASH] && [c isKindOfClass:[NSString class]] ? c : nil;
}
- (BOOL)needsApproval { return needsApproval; }
- (BOOL)writes { return writes; }
- (NSString *)result { return result; }
- (BOOL)isError { return isError; }
- (BOOL)isDone { return done; }
- (void)setResult:(NSString *)r error:(BOOL)e {
    if (r != result) { [result release]; result = [r copy]; }
    isError = e;
    done = YES;
}
- (NSDictionary *)resultBlock {
    NSMutableDictionary *b = [NSMutableDictionary dictionaryWithObjectsAndKeys:@"tool_result", @"type",
        [self toolUseID] ?: @"", @"tool_use_id", [result length] > 0 ? result : @"(no output)", @"content", nil];
    if (isError) [b setObject:[NSNumber numberWithBool:YES] forKey:@"is_error"];
    return b;
}
@end

/* --- text files: decode, keep encoding + line endings, encode back --- */

typedef struct { NSStringEncoding enc; NSString *eol; } PCTextFormat;

static NSString *decodeText (NSData *d, PCTextFormat *fmt) {
    NSString *s = [[[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] autorelease];
    fmt->enc = NSUTF8StringEncoding;
    if (s == nil) { s = [[[NSString alloc] initWithData:d encoding:NSMacOSRomanStringEncoding] autorelease]; fmt->enc = NSMacOSRomanStringEncoding; }
    if (s == nil) return nil;
    if ([s rangeOfString:@"\r\n"].location != NSNotFound) fmt->eol = @"\r\n";
    else if ([s rangeOfString:@"\r"].location != NSNotFound) fmt->eol = @"\r";
    else fmt->eol = @"\n";
    if (![fmt->eol isEqualToString:@"\n"]) {
        NSMutableString *m = [NSMutableString stringWithString:s];
        [m replaceOccurrencesOfString:@"\r\n" withString:@"\n" options:0 range:NSMakeRange (0, [m length])];
        [m replaceOccurrencesOfString:@"\r" withString:@"\n" options:0 range:NSMakeRange (0, [m length])];
        s = m;
    }
    return s;
}

static NSData *encodeText (NSString *s, PCTextFormat fmt) {
    if (![fmt.eol isEqualToString:@"\n"]) {
        NSMutableString *m = [NSMutableString stringWithString:s];
        [m replaceOccurrencesOfString:@"\n" withString:fmt.eol options:0 range:NSMakeRange (0, [m length])];
        s = m;
    }
    NSData *d = [s dataUsingEncoding:fmt.enc allowLossyConversion:NO];
    return d != nil ? d : [s dataUsingEncoding:NSUTF8StringEncoding];   /* new characters Mac Roman can't hold */
}

static BOOL looksBinary (NSData *d) {
    unsigned n = MIN ([d length], 8192u);
    return n > 0 && memchr ([d bytes], 0, n) != NULL;
}

static unsigned countOf (NSString *hay, NSString *needle) {
    unsigned n = 0, len = [hay length];
    NSRange r = NSMakeRange (0, len);
    for (;;) {
        NSRange f = [hay rangeOfString:needle options:NSLiteralSearch range:r];
        if (f.location == NSNotFound) return n;
        n++;
        r = NSMakeRange (f.location + 1, len - f.location - 1);
    }
}

static NSArray *linesOf (NSString *s) {
    NSArray *l = [s componentsSeparatedByString:@"\n"];
    if ([s hasSuffix:@"\n"]) l = [l subarrayWithRange:NSMakeRange (0, [l count] - 1)];
    return l;
}

@implementation PCClientTools

- (id)initWithAccess:(PCFolderAccess *)a folders:(NSArray *)paths {
    if ((self = [super init])) {
        access = [a retain];
        NSMutableArray *f = [NSMutableArray array];
        NSEnumerator *e = [paths objectEnumerator];
        NSString *p;
        while ((p = [e nextObject])) { NSString *r = PCResolvePath (p, nil); if (r != nil && ![f containsObject:r]) [f addObject:r]; }
        folders = [f copy];
        timeout = 120;
        maxOutput = 30000;
        killPID = 0;
    }
    return self;
}

- (void)dealloc { [access release]; [folders release]; [backupDir release]; [cwd release]; [super dealloc]; }
- (void)setBackupDir:(NSString *)d { if (d != backupDir) { [backupDir release]; backupDir = [d copy]; } }
- (void)setTimeout:(double)s { timeout = s; }
- (void)setMaxOutput:(unsigned)n { maxOutput = n; }
- (NSArray *)folders { return folders; }

/* the grant for a resolved path: granted, and one of this conversation's folders */
- (PCFolderGrant *)grantFor:(NSString *)r {
    PCFolderGrant *best = nil, *g;
    NSEnumerator *e = [[access grants] objectEnumerator];
    while ((g = [e nextObject]))
        if ([folders containsObject:[g path]] && [g contains:r] && (best == nil || [[g path] length] > [[best path] length])) best = g;
    return best;
}

- (PCFolderGrant *)firstCommandFolder {
    NSEnumerator *e = [folders objectEnumerator];
    NSString *f;
    while ((f = [e nextObject])) {
        PCFolderGrant *g = [self grantFor:f];
        if (g != nil && [g commands] != PCCommandsNever) return g;
    }
    return nil;
}

- (NSString *)workingFolder {
    if (cwd == nil) cwd = [[[self firstCommandFolder] path] copy];
    return cwd;
}

- (NSString *)display:(NSString *)r {
    PCFolderGrant *g = [self grantFor:r];
    if (g == nil) return r;
    if ([r isEqualToString:[g path]]) return [g name];
    return [[g name] stringByAppendingPathComponent:[r substringFromIndex:[[g path] length] + 1]];
}

static PCToolCall *refuse (PCToolCall *c, NSString *why) { [c setResult:why error:YES]; return c; }

/* Claude's path -> a resolved local path or a (standardized) ssh:// address */
- (NSString *)locate:(NSString *)p {
    NSEnumerator *e = [folders objectEnumerator];
    NSString *f, *spec, *rp;
    while ((f = [e nextObject]))   /* "mini:/Users/x/a.txt" */
        if (PCSplitRemote (f, &spec, NULL) && [p hasPrefix:[spec stringByAppendingString:@":"]])
            return PCResolvePath (PCRemoteURL (spec, [p substringFromIndex:[spec length] + 1]), nil);
    if ([p hasPrefix:@"ssh://"]) return PCResolvePath (p, nil);
    if ([p isAbsolutePath] || [p hasPrefix:@"~"]) {
        NSString *l = PCResolvePath (p, nil);
        if ([self grantFor:l] != nil) return l;
        e = [folders objectEnumerator];   /* a plain path in a remote folder */
        while ((f = [e nextObject]))
            if (PCSplitRemote (f, &spec, &rp)) {
                NSString *u = PCResolvePath (PCRemoteURL (spec, p), nil);
                if ([self grantFor:u] != nil) return u;
            }
        return l;
    }
    return PCResolvePath (p, [folders objectAtIndex:0]);
}

- (NSString *)shown:(NSArray *)paths {
    NSMutableArray *a = [NSMutableArray array];
    NSEnumerator *e = [paths objectEnumerator];
    NSString *p;
    while ((p = [e nextObject])) [a addObject:PCRemoteDisplay (p)];
    return [a componentsJoinedByString:@", "];
}

- (PCToolCall *)prepare:(NSDictionary *)u {
    PCToolCall *c = [[[PCToolCall alloc] init] autorelease];
    c->use = [u retain];
    NSString *name = [c name];
    NSDictionary *in = [c input];
    if ([folders count] == 0) return refuse (c, @"No folders are shared with you in this conversation.");

    if ([name isEqualToString:PC_TOOL_BASH]) {
        if ([[in objectForKey:@"restart"] boolValue]) { c->summary = [@"Restart the shell" retain]; return c; }
        NSString *cmd = [c command];
        if ([cmd length] == 0) return refuse (c, @"Missing \"command\".");
        PCFolderGrant *any = [self firstCommandFolder];
        if (any == nil) return refuse (c, @"The user hasn't allowed shell commands in the shared folders.");
        NSString *wd = [self workingFolder];
        PCFolderGrant *g = [self grantFor:wd];
        c->path = [wd copy];
        c->summary = [[NSString stringWithFormat:@"Run: %@", cmd] retain];
        c->writes = YES;
        if (g == nil) { c->needsApproval = YES; return c; }   /* the shell went outside the folders */
        c->grant = [g retain];
        if ([g commands] == PCCommandsNever)
            return refuse (c, [NSString stringWithFormat:@"The user hasn't allowed shell commands in %@.", [g displayPath]]);
        c->needsApproval = [g commands] == PCCommandsAsk;
        return c;
    }
    if (![name isEqualToString:PC_TOOL_EDITOR]) return refuse (c, [NSString stringWithFormat:@"Unknown tool \"%@\".", name]);

    NSString *command = [in objectForKey:@"command"], *p = [in objectForKey:@"path"];
    if (![command isKindOfClass:[NSString class]]) return refuse (c, @"Missing \"command\".");
    if (![p isKindOfClass:[NSString class]] || [p length] == 0) return refuse (c, @"Missing \"path\".");
    NSString *r = [self locate:p];
    PCFolderGrant *g = r != nil ? [self grantFor:r] : nil;
    if (g == nil)
        return refuse (c, [NSString stringWithFormat:@"%@ is outside the folders shared with you (%@).", p, [self shown:folders]]);
    c->path = [r copy];
    c->grant = [g retain];
    NSString *shown = [self display:r];
    if ([command isEqualToString:@"view"]) {
        c->summary = [[NSString stringWithFormat:@"Read %@", shown] retain];
        return c;
    }
    if (![command isEqualToString:@"create"] && ![command isEqualToString:@"str_replace"] && ![command isEqualToString:@"insert"])
        return refuse (c, [NSString stringWithFormat:@"Unknown command \"%@\" (use view, create, str_replace or insert).", command]);
    c->writes = YES;
    if (![g canWrite]) return refuse (c, [NSString stringWithFormat:@"%@ is shared read-only: you can't change files in it.", [g displayPath]]);
    c->summary = [[NSString stringWithFormat:@"%@ %@", [command isEqualToString:@"create"] ? @"Write" : @"Edit", shown] retain];
    return c;
}

/* --- editor --- */

/* --- files, here or on another machine --- */

- (PCSSHConnection *)connectionFor:(NSString *)url path:(NSString **)rp error:(NSString **)err {
    NSString *spec = nil;
    if (!PCSplitRemote (url, &spec, rp)) return nil;
    PCSSHConnection *c = [[PCSSHPool sharedPool] connectionTo:spec error:err];
    if (c == nil && err != nil && *err == nil) *err = [NSString stringWithFormat:@"Couldn't reach %@.", spec];
    return c;
}

- (BOOL)exists:(NSString *)r isDir:(BOOL *)dir {
    NSString *rp, *err = nil;
    *dir = NO;
    if (![r hasPrefix:@"ssh://"]) return [[NSFileManager defaultManager] fileExistsAtPath:r isDirectory:dir];
    NSDictionary *st = [[self connectionFor:r path:&rp error:&err] stat:rp];
    *dir = [[st objectForKey:@"isDir"] boolValue];
    return st != nil;
}

- (NSData *)dataAt:(NSString *)r error:(NSString **)err {
    NSString *rp;
    if ([r hasPrefix:@"ssh://"]) {
        PCSSHConnection *c = [self connectionFor:r path:&rp error:err];
        NSData *d = [c readFile:rp max:MAX_READ_BYTES error:err];
        if (d == nil && *err != nil) {   /* name it the way Claude does (10.4: no -stringByReplacing...) */
            NSMutableString *e2 = [NSMutableString stringWithString:*err];
            [e2 replaceOccurrencesOfString:rp withString:PCRemoteDisplay (r) options:0 range:NSMakeRange (0, [e2 length])];
            *err = e2;
        }
        return d;
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    BOOL dir = NO;
    if (![fm fileExistsAtPath:r isDirectory:&dir]) { *err = [NSString stringWithFormat:@"%@ doesn't exist.", r]; return nil; }
    if (dir) { *err = [NSString stringWithFormat:@"%@ is a folder.", r]; return nil; }
    unsigned long long size = [[[fm fileAttributesAtPath:r traverseLink:YES] objectForKey:NSFileSize] unsignedLongLongValue];
    if (size > MAX_READ_BYTES) { *err = [NSString stringWithFormat:@"%@ is too big to open as text (%llu bytes).", r, size]; return nil; }
    NSData *d = [NSData dataWithContentsOfFile:r];
    if (d == nil) *err = [NSString stringWithFormat:@"Couldn't read %@.", r];
    return d;
}

- (BOOL)putData:(NSData *)data at:(NSString *)r error:(NSString **)err {
    NSString *rp;
    if ([r hasPrefix:@"ssh://"]) {
        PCSSHConnection *c = [self connectionFor:r path:&rp error:err];
        return c != nil && [c writeFile:rp data:data error:err];
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    NSDictionary *attrs = [fm fileAttributesAtPath:r traverseLink:YES];
    NSString *dir = [r stringByDeletingLastPathComponent];
    BOOL isDir = NO;
    if (![fm fileExistsAtPath:dir isDirectory:&isDir]) {
        /* make the missing folders (all inside the granted folder: r is) */
        NSArray *parts = [dir pathComponents];
        NSString *at = @"/";
        unsigned i;
        for (i = 1; i < [parts count]; i++) {
            at = [at stringByAppendingPathComponent:[parts objectAtIndex:i]];
            if (![fm fileExistsAtPath:at] && ![fm createDirectoryAtPath:at attributes:nil]) { *err = [NSString stringWithFormat:@"Couldn't create the folder %@.", at]; return NO; }
        }
    } else if (!isDir) { *err = [NSString stringWithFormat:@"%@ isn't a folder.", dir]; return NO; }
    if (![data writeToFile:r atomically:YES]) { *err = [NSString stringWithFormat:@"Couldn't write %@.", r]; return NO; }
    if ([attrs objectForKey:NSFilePosixPermissions] != nil)   /* an atomic write makes a new file: keep its mode */
        [fm changeFileAttributes:[NSDictionary dictionaryWithObject:[attrs objectForKey:NSFilePosixPermissions] forKey:NSFilePosixPermissions] atPath:r];
    return YES;
}

/* [{name, isDir}], sorted */
- (NSArray *)entriesIn:(NSString *)r {
    NSString *rp, *err = nil;
    if ([r hasPrefix:@"ssh://"]) return [[self connectionFor:r path:&rp error:&err] list:rp];
    NSMutableArray *a = [NSMutableArray array];
    NSEnumerator *e = [[[[NSFileManager defaultManager] directoryContentsAtPath:r] sortedArrayUsingSelector:@selector(compare:)] objectEnumerator];
    NSString *name;
    while ((name = [e nextObject])) {
        BOOL dir = NO;
        [[NSFileManager defaultManager] fileExistsAtPath:[r stringByAppendingPathComponent:name] isDirectory:&dir];
        [a addObject:[NSDictionary dictionaryWithObjectsAndKeys:name, @"name", [NSNumber numberWithBool:dir], @"isDir", nil]];
    }
    return a;
}

/* a copy in backupDir before a file changes (remote files are copied here too) */
- (NSString *)backup:(NSString *)r {
    if (backupDir == nil) return nil;
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:backupDir attributes:nil];
    NSString *stamp = [[NSDate date] descriptionWithCalendarFormat:@"%Y%m%d-%H%M%S" timeZone:nil locale:nil];
    NSString *spec = nil, *dst;
    PCSplitRemote (r, &spec, NULL);
    int i = 0;
    do dst = [backupDir stringByAppendingPathComponent:[NSString stringWithFormat:@"%@-%d-%@%@", stamp, i++, spec ? [spec stringByAppendingString:@"-"] : @"", [r lastPathComponent]]];
    while ([fm fileExistsAtPath:dst]);
    if (spec == nil) return [fm copyPath:r toPath:dst handler:nil] ? dst : nil;
    NSString *err = nil;
    NSData *d = [self dataAt:r error:&err];
    return d != nil && [d writeToFile:dst atomically:YES] ? dst : nil;
}

- (BOOL)write:(NSString *)text to:(NSString *)r format:(PCTextFormat)fmt error:(NSString **)err {
    return [self putData:encodeText (text, fmt) at:r error:err];
}

/* the file as text, or nil and *err */
- (NSString *)readText:(NSString *)r format:(PCTextFormat *)fmt error:(NSString **)err {
    NSData *d = [self dataAt:r error:err];
    if (d == nil) return nil;
    if (looksBinary (d)) { *err = [NSString stringWithFormat:@"%@ is a binary file (%u bytes), not text.", PCRemoteDisplay (r), (unsigned) [d length]]; return nil; }
    NSString *s = decodeText (d, fmt);
    if (s == nil) *err = [NSString stringWithFormat:@"%@ isn't readable text.", PCRemoteDisplay (r)];
    return s;
}

- (void)listFolder:(NSString *)r into:(NSMutableString *)list prefix:(NSString *)prefix depth:(int)depth count:(int *)n {
    NSEnumerator *e = [[self entriesIn:r] objectEnumerator];
    NSDictionary *it;
    while ((it = [e nextObject])) {
        NSString *name = [it objectForKey:@"name"];
        if ([name hasPrefix:@"."]) continue;
        if (++*n > MAX_DIR_ENTRIES) return;
        BOOL dir = [[it objectForKey:@"isDir"] boolValue];
        NSString *rel = [prefix stringByAppendingPathComponent:name];
        [list appendFormat:@"%@%@\n", rel, dir ? @"/" : @""];
        if (dir && depth < 2) [self listFolder:[[r stringByAppendingString:@"/"] stringByAppendingString:name] into:list prefix:rel depth:depth + 1 count:n];
    }
}

- (void)view:(PCToolCall *)c {
    NSString *r = [c path], *err = nil;
    BOOL dir = NO;
    if ([self exists:r isDir:&dir] && dir) {
        NSMutableString *out = [NSMutableString stringWithFormat:@"Files and folders in %@ (two levels; hidden items left out):\n", PCRemoteDisplay (r)];
        int n = 0;
        [self listFolder:r into:out prefix:@"" depth:1 count:&n];
        if (n > MAX_DIR_ENTRIES) [out appendFormat:@"[more than %d items; view a subfolder to see the rest]\n", MAX_DIR_ENTRIES];
        else if (n == 0) [out appendString:@"(empty)\n"];
        [c setResult:out error:NO];
        return;
    }
    PCTextFormat fmt;
    NSString *s = [self readText:r format:&fmt error:&err];
    if (s == nil) { [c setResult:err error:YES]; return; }
    NSArray *lines = linesOf (s);
    int from = 1, to = (int) [lines count];
    id range = [[c input] objectForKey:@"view_range"];
    if ([range isKindOfClass:[NSArray class]] && [range count] == 2) {
        from = [[range objectAtIndex:0] intValue];
        to = [[range objectAtIndex:1] intValue];
        if (to == -1) to = (int) [lines count];
        if (from < 1 || from > (int) [lines count] + 1 || to < from - 1 || to > (int) [lines count]) {
            [c setResult:[NSString stringWithFormat:@"Invalid view_range [%d, %d]: the file has %u lines.", from, to, (unsigned) [lines count]] error:YES];
            return;
        }
    }
    NSMutableString *out = [NSMutableString string];
    int i;
    for (i = from; i <= to; i++) {
        [out appendFormat:@"%6d\t%@\n", i, [lines objectAtIndex:i - 1]];
        if ([out length] > MAX_VIEW_CHARS) {
            [out appendFormat:@"[cut off at line %d of %u: use view_range to see more]\n", i, (unsigned) [lines count]];
            break;
        }
    }
    if ([lines count] == 0) [out appendString:@"(empty file)\n"];
    [c setResult:out error:NO];
}

- (void)edit:(PCToolCall *)c {
    NSDictionary *in = [c input];
    NSString *command = [in objectForKey:@"command"], *r = [c path], *err = nil;
    PCTextFormat fmt = { NSUTF8StringEncoding, @"\n" };
    if ([command isEqualToString:@"create"]) {
        NSString *text = [in objectForKey:@"file_text"];
        if (![text isKindOfClass:[NSString class]]) { [c setResult:@"Missing \"file_text\"." error:YES]; return; }
        BOOL dir = NO, existed = [self exists:r isDir:&dir];
        if (dir) { [c setResult:[NSString stringWithFormat:@"%@ is a folder.", PCRemoteDisplay (r)] error:YES]; return; }
        if (existed) {
            NSString *old = [self readText:r format:&fmt error:&err];
            if (old == nil) fmt.enc = NSUTF8StringEncoding, fmt.eol = @"\n";   /* binary before: write as given */
            [self backup:r];
        }
        if (![self write:text to:r format:fmt error:&err]) { [c setResult:err error:YES]; return; }
        [c setResult:[NSString stringWithFormat:@"%@ %@.", existed ? @"Replaced" : @"Created", PCRemoteDisplay (r)] error:NO];
        return;
    }
    NSString *s = [self readText:r format:&fmt error:&err];
    if (s == nil) { [c setResult:err error:YES]; return; }
    NSString *out;
    if ([command isEqualToString:@"str_replace"]) {
        NSString *old = [in objectForKey:@"old_str"], *new = [in objectForKey:@"new_str"];
        if (![old isKindOfClass:[NSString class]] || [old length] == 0) { [c setResult:@"Missing \"old_str\"." error:YES]; return; }
        if (![new isKindOfClass:[NSString class]]) new = @"";
        unsigned n = countOf (s, old);
        if (n == 0) { [c setResult:@"No match found for replacement. Please check your text and try again." error:YES]; return; }
        if (n > 1) { [c setResult:[NSString stringWithFormat:@"Found %u matches for replacement text. Please provide more context to make a unique match.", n] error:YES]; return; }
        NSMutableString *ms = [NSMutableString stringWithString:s];   /* (10.4: no -stringByReplacing...) */
        [ms replaceOccurrencesOfString:old withString:new options:NSLiteralSearch range:NSMakeRange (0, [ms length])];
        out = ms;
    } else {   /* insert */
        id at = [in objectForKey:@"insert_line"];
        NSString *text = [in objectForKey:@"insert_text"];
        if (![text isKindOfClass:[NSString class]]) text = [in objectForKey:@"new_str"];
        if (![at isKindOfClass:[NSNumber class]] || ![text isKindOfClass:[NSString class]]) { [c setResult:@"Missing \"insert_line\" or \"insert_text\"." error:YES]; return; }
        NSMutableArray *lines = [NSMutableArray arrayWithArray:linesOf (s)];
        int line = [at intValue];
        if (line < 0 || line > (int) [lines count]) {
            [c setResult:[NSString stringWithFormat:@"Invalid insert_line %d: the file has %u lines.", line, (unsigned) [lines count]] error:YES];
            return;
        }
        if ([text hasSuffix:@"\n"]) text = [text substringToIndex:[text length] - 1];
        [lines insertObjects:[text componentsSeparatedByString:@"\n"] atIndexes:[NSIndexSet indexSetWithIndexesInRange:
            NSMakeRange (line, [[text componentsSeparatedByString:@"\n"] count])]];
        out = [lines componentsJoinedByString:@"\n"];
        if ([s hasSuffix:@"\n"] || [s length] == 0) out = [out stringByAppendingString:@"\n"];
    }
    [self backup:r];
    if (![self write:out to:r format:fmt error:&err]) { [c setResult:err error:YES]; return; }
    [c setResult:[NSString stringWithFormat:@"Edited %@.", PCRemoteDisplay (r)] error:NO];
}

/* --- bash --- */

static NSString *decodeOutput (NSData *d) {
    NSString *s = [[[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] autorelease];
    if (s == nil) s = [[[NSString alloc] initWithData:d encoding:NSMacOSRomanStringEncoding] autorelease];
    return s ?: @"";
}

- (NSString *)cap:(NSString *)s {
    if ([s length] <= maxOutput) return s;
    unsigned head = maxOutput / 3, tail = maxOutput - head;
    return [NSString stringWithFormat:@"%@\n[... %u characters left out ...]\n%@", [s substringToIndex:head],
            (unsigned) ([s length] - head - tail), [s substringFromIndex:[s length] - tail]];
}

/* a command on another machine: the same wrapper, through the user's shell there */
- (void)remoteBash:(PCToolCall *)c in:(NSString *)wd {
    NSString *spec = nil, *rwd = nil, *err = nil;
    PCSplitRemote (wd, &spec, &rwd);
    PCSSHConnection *conn = [[PCSSHPool sharedPool] connectionTo:spec error:&err];
    if (conn == nil) { [c setResult:err ?: @"Couldn't connect." error:YES]; return; }
    NSString *script = @"for d in /opt/homebrew/bin /usr/local/bin /opt/local/bin; do [ -d \"$d\" ] && PATH=\"$d:$PATH\"; done\n"
        "TERM=dumb PAGER=cat GIT_PAGER=cat; export PATH TERM PAGER GIT_PAGER\n"
        "cd \"$1\" 2>/dev/null || cd\n"
        "eval \"$2\" < /dev/null\n"
        "__codekit_s=$?\n"
        "printf '\\n%s%s\\n' '" CWD_MARK "' \"$(pwd)\"\n"
        "exit $__codekit_s\n";
    NSString *q = PCShellQuote (script), *qd = PCShellQuote (rwd), *qc = PCShellQuote ([c command]);
    NSString *line = [NSString stringWithFormat:@"if command -v bash >/dev/null 2>&1; then exec bash -c %@ bash %@ %@; else exec sh -c %@ sh %@ %@; fi",
                      q, qd, qc, q, qd, qc];
    NSMutableData *buf = [NSMutableData data];
    BOOL timedOut = NO;
    runningConn = [conn retain];
    int code = [conn run:line output:buf maxBytes:8 * 1024 * 1024 timeout:timeout timedOut:&timedOut error:&err];
    [runningConn release];
    runningConn = nil;
    NSString *out = decodeOutput (buf);
    NSRange m = [out rangeOfString:@"\n" CWD_MARK options:NSBackwardsSearch];
    if (m.location != NSNotFound) {
        NSString *nwd = [[[out substringFromIndex:NSMaxRange (m)] componentsSeparatedByString:@"\n"] objectAtIndex:0];
        if ([nwd hasPrefix:@"/"]) { [cwd release]; cwd = [PCResolvePath (PCRemoteURL (spec, nwd), nil) copy]; }
        out = [out substringToIndex:m.location];
    }
    out = [self cap:out];
    if (cancelled) { [c setResult:[out stringByAppendingString:@"\n[stopped by the user]"] error:YES]; return; }
    if (timedOut) { [c setResult:[out stringByAppendingFormat:@"\n[stopped: still running after %.0f seconds]", timeout] error:YES]; return; }
    if (code < 0 && err != nil) { [c setResult:err error:YES]; return; }
    if (code != 0) out = [out stringByAppendingFormat:@"%@[exit status %d]", [out length] > 0 ? @"\n" : @"", code];
    [c setResult:[out length] > 0 ? out : @"(no output)" error:NO];
}

- (void)bash:(PCToolCall *)c {
    if ([[[c input] objectForKey:@"restart"] boolValue]) {
        [cwd release]; cwd = nil;
        [c setResult:[NSString stringWithFormat:@"The shell was restarted (in %@).", [self workingFolder] ?: @"?"] error:NO];
        return;
    }
    NSString *wd = [self workingFolder];
    if ([wd hasPrefix:@"ssh://"]) { [self remoteBash:c in:wd]; return; }
    static const char *script =
        "cd \"$1\" 2>/dev/null || cd \"$HOME\"\n"
        "eval \"$2\"\n"
        "__codekit_s=$?\n"
        "printf '\\n%s%s\\n' '" CWD_MARK "' \"$(pwd)\"\n"
        "exit $__codekit_s\n";
    /* everything the child needs is made before fork (only exec-safe calls after) */
    const char *cwdC = [wd fileSystemRepresentation], *cmdC = [[c command] UTF8String];
    const char *shellC = [PCShellPath () fileSystemRepresentation];
    char *argv[] = { "bash", "-c", (char *) script, "bash", (char *) cwdC, (char *) cmdC, NULL };
    /* MacPorts first on the PATH when it's there */
    NSString *path = [[[NSProcessInfo processInfo] environment] objectForKey:@"PATH"] ?: @"/usr/bin:/bin:/usr/sbin:/sbin";
    if (hasMacPorts () && ![path hasPrefix:@"/opt/local/bin"]) path = [@"/opt/local/bin:/opt/local/sbin:" stringByAppendingString:path];
    const char *pathC = [[@"PATH=" stringByAppendingString:path] UTF8String];
    int nenv = 0;
    while (environ[nenv] != NULL) nenv++;
    char **envp = malloc (sizeof (char *) * (nenv + 5));
    int k = 0, j;
    for (j = 0; j < nenv; j++)
        if (strncmp (environ[j], "TERM=", 5) && strncmp (environ[j], "PAGER=", 6) && strncmp (environ[j], "GIT_PAGER=", 10) &&
            strncmp (environ[j], "PATH=", 5))
            envp[k++] = environ[j];
    envp[k++] = "TERM=dumb"; envp[k++] = "PAGER=cat"; envp[k++] = "GIT_PAGER=cat"; envp[k++] = (char *) pathC; envp[k] = NULL;

    int pfd[2];
    if (pipe (pfd) != 0) { free (envp); [c setResult:@"Couldn't start the shell (pipe)." error:YES]; return; }
    pid_t pid = fork ();
    if (pid == 0) {
        setpgid (0, 0);
        int nul = open ("/dev/null", O_RDONLY);
        dup2 (nul, 0); dup2 (pfd[1], 1); dup2 (pfd[1], 2);
        int fd;
        for (fd = 3; fd < 256; fd++) close (fd);
        execve (shellC, argv, envp);
        _exit (127);
    }
    free (envp);
    close (pfd[1]);
    if (pid < 0) { close (pfd[0]); [c setResult:@"Couldn't start the shell (fork)." error:YES]; return; }
    setpgid (pid, pid);
    killPID = pid;

    NSMutableData *buf = [NSMutableData data];
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
    BOOL timedOut = NO, exited = NO;
    int status = 0;
    double grace = 0;
    char tmp[16384];
    for (;;) {
        if (!exited && waitpid (pid, &status, WNOHANG) == pid) exited = YES;
        if (exited) { if (grace == 0) grace = CFAbsoluteTimeGetCurrent () + 0.5; else if (CFAbsoluteTimeGetCurrent () > grace) break; }
        if (cancelled || [deadline timeIntervalSinceNow] < 0) { timedOut = !cancelled; break; }
        fd_set rd;
        FD_ZERO (&rd); FD_SET (pfd[0], &rd);
        struct timeval tv = { 0, 100000 };
        int r = select (pfd[0] + 1, &rd, NULL, NULL, &tv);
        if (r > 0) {
            ssize_t got = read (pfd[0], tmp, sizeof tmp);
            if (got == 0) { if (exited) break; usleep (50000); continue; }   /* output closed, still running */
            if (got > 0 && [buf length] < 8 * 1024 * 1024) [buf appendBytes:tmp length:got];
        } else if (r < 0 && errno != EINTR) break;
    }
    if (!exited) {
        kill (-pid, SIGTERM);
        int i;
        for (i = 0; i < 20 && waitpid (pid, &status, WNOHANG) != pid; i++) usleep (100000);
        if (i == 20) { kill (-pid, SIGKILL); waitpid (pid, &status, 0); }
    } else kill (-pid, SIGTERM);   /* anything it left running in the background */
    killPID = 0;
    close (pfd[0]);

    NSString *out = decodeOutput (buf);
    NSRange m = [out rangeOfString:@"\n" CWD_MARK options:NSBackwardsSearch];
    if (m.location != NSNotFound) {
        NSString *rest = [out substringFromIndex:NSMaxRange (m)];
        NSString *nwd = [[rest componentsSeparatedByString:@"\n"] objectAtIndex:0];
        if ([nwd isAbsolutePath]) { [cwd release]; cwd = [PCResolvePath (nwd, nil) copy]; }
        out = [out substringToIndex:m.location];
    }
    out = [self cap:out];
    if (cancelled) { [c setResult:[out stringByAppendingString:@"\n[stopped by the user]"] error:YES]; return; }
    if (timedOut) {
        [c setResult:[out stringByAppendingFormat:@"\n[stopped: still running after %.0f seconds]", timeout] error:YES];
        return;
    }
    int code = WIFEXITED (status) ? WEXITSTATUS (status) : 128 + WTERMSIG (status);
    if (code != 0) out = [out stringByAppendingFormat:@"%@[exit status %d]", [out length] > 0 ? @"\n" : @"", code];
    [c setResult:[out length] > 0 ? out : @"(no output)" error:NO];
}

- (void)run:(PCToolCall *)c {
    if ([c isDone]) return;
    cancelled = NO;
    if ([[c name] isEqualToString:PC_TOOL_BASH]) { [self bash:c]; return; }
    NSString *spec = nil, *rp = nil, *err = nil;
    if (PCSplitRemote ([c path], &spec, &rp)) {   /* links resolved there: still inside the folder? */
        PCSSHConnection *conn = [[PCSSHPool sharedPool] connectionTo:spec error:&err];
        if (conn == nil) { [c setResult:err ?: @"Couldn't connect." error:YES]; return; }
        NSString *real = PCRemoteURL (spec, [conn resolve:rp]);
        if (![[c grant] contains:real]) {
            [c setResult:[NSString stringWithFormat:@"%@ leads outside the shared folder (through a link).", PCRemoteDisplay ([c path])] error:YES];
            return;
        }
        if (![real isEqualToString:[c path]]) { [c->path release]; c->path = [real copy]; }
    }
    NSString *command = [[c input] objectForKey:@"command"];
    if ([command isEqualToString:@"view"]) [self view:c];
    else [self edit:c];
}

- (void)cancel {
    cancelled = YES;
    [runningConn cancel];
    pid_t p = killPID;
    if (p > 0) kill (-p, SIGTERM);
}
@end
