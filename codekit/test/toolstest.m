/* toolstest: shared folders and client tools (PCFolderAccess, PCClientTools,
 * PCToolSession, PCTurn's tool loop, PCConversation's folder notes), part on their
 * own in a scratch folder, part against test/fake-anthropic.py.
 *
 *   toolstest <python> <fake-anthropic.py> <scratch dir>
 *
 * Prints one line per check; exits 1 if any fails. */
#import "CodeKit.h"
#include "ppctls.h"
#include <stdarg.h>
#include <unistd.h>
#include <signal.h>
#include <sys/stat.h>

static int failures = 0, checks = 0;
static void CHECK (BOOL cond, const char *fmt, ...) {
    va_list ap;
    checks++;
    if (cond) printf ("ok   "); else { printf ("FAIL "); failures++; }
    va_start (ap, fmt); vprintf (fmt, ap); va_end (ap);
    printf ("\n"); fflush (stdout);
}

static NSString *base;
static PCAPI *api;

static size_t appendCb (char *p, size_t s, size_t n, void *ctx) { [(NSMutableData *) ctx appendBytes:p length:s * n]; return s * n; }

static id ctl (NSString *method, NSString *path, id body) {
    NSMutableData *d = [NSMutableData data];
    CURL *h = curl_easy_init ();
    curl_easy_setopt (h, CURLOPT_URL, [[base stringByAppendingString:path] UTF8String]);
    curl_easy_setopt (h, CURLOPT_WRITEFUNCTION, appendCb);
    curl_easy_setopt (h, CURLOPT_WRITEDATA, d);
    curl_easy_setopt (h, CURLOPT_TIMEOUT, 10L);
    curl_easy_setopt (h, CURLOPT_NOSIGNAL, 1L);
    NSData *b = nil;
    if ([method isEqualToString:@"POST"]) {
        b = [(body != nil ? PCJSONFromObject (body) : @"") dataUsingEncoding:NSUTF8StringEncoding];
        curl_easy_setopt (h, CURLOPT_POSTFIELDS, [b bytes]);
        curl_easy_setopt (h, CURLOPT_POSTFIELDSIZE, (long) [b length]);
    }
    curl_easy_perform (h);
    curl_easy_cleanup (h);
    return PCObjectFromJSONString ([[[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] autorelease]);
}
static void script (NSArray *a) { ctl (@"POST", @"/_ctl/script", a); }
static void reset (void) { ctl (@"POST", @"/_ctl/reset", nil); }
static NSArray *reqlog (void) { return ctl (@"GET", @"/_ctl/log", nil); }
static NSDictionary *D (id first, ...) {   /* D(key, value, ..., nil) */
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    va_list ap; va_start (ap, first);
    id k = first;
    while (k != nil) { id v = va_arg (ap, id); [d setObject:v forKey:k]; k = va_arg (ap, id); }
    va_end (ap);
    return d;
}
#define YESNUM [NSNumber numberWithBool:YES]
#define INT(n) [NSNumber numberWithInt:(n)]
#define DBL(n) [NSNumber numberWithDouble:(n)]

static void spin (double secs) {
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:secs]];
}

/* --- a recording turn delegate --- */
@interface Rec : NSObject {
@public
    NSMutableArray *events;
    NSMutableString *text, *thinking;
    NSDictionary *doneInfo;
    int retries, continuing, deltas;
}
@end
@implementation Rec
- (id)init { if ((self = [super init])) { events = [[NSMutableArray alloc] init]; text = [[NSMutableString alloc] init]; thinking = [[NSMutableString alloc] init]; } return self; }
- (void)dealloc { [events release]; [text release]; [thinking release]; [doneInfo release]; [super dealloc]; }
- (void)turn:(PCTurn *)t event:(NSString *)kind info:(NSDictionary *)info {
    [events addObject:kind];
    if ([kind isEqualToString:@"delta"]) {
        deltas++;
        if ([[info objectForKey:@"kind"] isEqualToString:@"text"]) [text appendString:[info objectForKey:@"text"]];
        else [thinking appendString:[info objectForKey:@"text"]];
    } else if ([kind isEqualToString:@"retrying"]) retries++;
    else if ([kind isEqualToString:@"continuing"]) continuing++;
    else if ([kind isEqualToString:@"done"]) doneInfo = [info retain];
}
@end

/* Run one turn to completion. */
static Rec *runTurn (PCConversation *c, double timeout, BOOL cancelSoon) {
    Rec *r = [[[Rec alloc] init] autorelease];
    PCTurn *t = [[[PCTurn alloc] initWithAPI:api conversation:c delegate:r] autorelease];
    [t setMaxTokens:4000];
    [t setStallSeconds:3 maxRetries:3 retryBase:0.2];
    [t start];
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:timeout];
    BOOL cancelled = NO;
    while (r->doneInfo == nil && [end timeIntervalSinceNow] > 0) {
        spin (0.02);
        if (cancelSoon && !cancelled && r->deltas > 0) { [t cancel]; cancelled = YES; }
    }
    return r;
}

static PCConversation *newConv (NSString *model) {
    PCConversation *c = [[[PCConversation alloc] init] autorelease];
    [c setModel:model];
    [c setPrefixMismatch:@"error"];   /* any history edit fails the turn */
    return c;
}


static NSDictionary *lastReq (void) { return [reqlog () lastObject]; }
static NSString *scratch;
static NSString *P (NSString *rel) { return [scratch stringByAppendingPathComponent:rel]; }
static void put (NSString *rel, NSString *s) {
    [[NSFileManager defaultManager] createDirectoryAtPath:[P (rel) stringByDeletingLastPathComponent] attributes:nil];
    [s writeToFile:P (rel) atomically:NO encoding:NSUTF8StringEncoding error:NULL];
}
static NSString *get (NSString *rel) { return [NSString stringWithContentsOfFile:P (rel) encoding:NSUTF8StringEncoding error:NULL]; }
static NSDictionary *use (NSString *name, NSDictionary *input) {
    static int n = 0;
    return D (@"type", @"tool_use", @"id", [NSString stringWithFormat:@"toolu_t%d", ++n], @"name", name, @"input", input, nil);
}
static PCToolCall *runTool (PCClientTools *t, NSString *name, NSDictionary *input) {
    PCToolCall *c = [t prepare:use (name, input)];
    if (![c isDone] && ![c needsApproval]) [t run:c];
    return c;
}
static BOOL has (id s, NSString *x) {   /* text, or a list of texts (the fake logs some headers as lists) */
    if ([s isKindOfClass:[NSArray class]]) s = [s componentsJoinedByString:@","];
    return [s isKindOfClass:[NSString class]] && [s rangeOfString:x].location != NSNotFound;
}

/* ---------- on their own ---------- */

static PCFolderAccess *grants;
static NSString *proj, *ro, *outside;

static void testPaths (void) {
    NSFileManager *fm = [NSFileManager defaultManager];
    put (@"proj/README.md", @"# Proj\nA test.\n");
    put (@"proj/src/main.c", @"int main (void) {\n    return 0;\n}\n");
    put (@"proj/.hidden", @"secret");
    put (@"docs/notes.txt", @"one\ntwo\n");
    put (@"private/secret.txt", @"do not read");
    proj = [PCResolvePath (P (@"proj"), nil) retain];
    ro = [PCResolvePath (P (@"docs"), nil) retain];
    outside = [PCResolvePath (P (@"private"), nil) retain];
    [fm createSymbolicLinkAtPath:P (@"proj/escape") pathContent:outside];
    [fm createSymbolicLinkAtPath:P (@"proj/inside") pathContent:@"src"];
    CHECK ([PCResolvePath (@"/tmp/x/../y", nil) isEqual:@"/private/tmp/y"], "paths: /tmp resolves to /private/tmp, .. removed (%s)", [PCResolvePath (@"/tmp/x/../y", nil) UTF8String]);
    CHECK ([PCResolvePath (@"src/../README.md", proj) isEqual:[proj stringByAppendingPathComponent:@"README.md"]], "paths: relative to the folder");
    CHECK ([PCResolvePath (@"escape/secret.txt", proj) isEqual:[outside stringByAppendingPathComponent:@"secret.txt"]], "paths: a symlink is followed (out of the folder)");
    CHECK ([PCResolvePath (@"inside/new/file.c", proj) isEqual:[proj stringByAppendingPathComponent:@"src/new/file.c"]], "paths: symlinked folder + parts that don't exist yet");
    CHECK ([PCResolvePath (@"../../../../../../../../../etc/passwd", proj) isEqual:@"/private/etc/passwd"], "paths: .. can't climb above / (%s)",
           [PCResolvePath (@"../../../../../../../../../etc/passwd", proj) UTF8String]);

    NSString *file = P (@"folders.plist");
    grants = [[PCFolderAccess alloc] initWithFile:file];
    PCFolderGrant *g = [grants grantFolder:P (@"proj") write:YES commands:PCCommandsAsk];
    [grants grantFolder:P (@"docs") write:NO commands:PCCommandsNever];
    CHECK (g != nil && [[g path] isEqual:proj] && [[grants grants] count] == 2, "access: two folders granted");
    CHECK ([grants grantFolder:P (@"proj/README.md") write:YES commands:PCCommandsAsk] == nil, "access: a file can't be granted");
    CHECK ([grants save] && [[[fm fileAttributesAtPath:file traverseLink:NO] objectForKey:NSFilePosixPermissions] intValue] == 0600, "access: saved, mode 600");
    PCFolderAccess *again = [[[PCFolderAccess alloc] initWithFile:file] autorelease];
    CHECK ([[again grants] count] == 2 && ![[again grantForFolder:P (@"docs")] canWrite] && [[again grantForFolder:P (@"proj")] commands] == PCCommandsAsk,
           "access: read back, same settings");
    [again grantFolder:P (@"proj/src") write:NO commands:PCCommandsNever];
    CHECK ([[[again grantContaining:[proj stringByAppendingPathComponent:@"src/main.c"]] path] hasSuffix:@"/src"], "access: the innermost grant wins");
    [again revokeFolder:P (@"proj/src")];
    CHECK ([[again grants] count] == 2, "access: revoked");
}

static void testEditor (void) {
    PCClientTools *t = [[[PCClientTools alloc] initWithAccess:grants folders:[NSArray arrayWithObjects:proj, ro, nil]] autorelease];
    [t setBackupDir:P (@"backups")];
    PCToolCall *c = runTool (t, PC_TOOL_EDITOR, D (@"command", @"view", @"path", [proj stringByAppendingPathComponent:@"src/main.c"], nil));
    CHECK (![c isError] && has ([c result], @"     1\tint main (void) {\n") && has ([c result], @"     3\t}\n") && [[c summary] isEqual:@"Read proj/src/main.c"],
           "view: numbered lines, summary (%s)", [[c summary] UTF8String]);
    c = runTool (t, PC_TOOL_EDITOR, D (@"command", @"view", @"path", [proj stringByAppendingPathComponent:@"src/main.c"], @"view_range", [NSArray arrayWithObjects:INT (2), INT (-1), nil], nil));
    CHECK (![c isError] && !has ([c result], @"int main") && has ([c result], @"     2\t    return 0;"), "view: view_range [2, -1]");
    c = runTool (t, PC_TOOL_EDITOR, D (@"command", @"view", @"path", proj, nil));
    CHECK (![c isError] && has ([c result], @"README.md\n") && has ([c result], @"src/\nsrc/main.c\n") && !has ([c result], @".hidden"),
           "view: a folder, two levels, hidden left out (%s)", [[c result] UTF8String]);
    [[NSData dataWithBytes:"\x00\x01\x02" "bin" length:6] writeToFile:[proj stringByAppendingPathComponent:@"blob.bin"] atomically:NO];
    c = runTool (t, PC_TOOL_EDITOR, D (@"command", @"view", @"path", [proj stringByAppendingPathComponent:@"blob.bin"], nil));
    CHECK ([c isError] && has ([c result], @"binary"), "view: a binary file is refused");
    c = runTool (t, PC_TOOL_EDITOR, D (@"command", @"view", @"path", [proj stringByAppendingPathComponent:@"escape/secret.txt"], nil));
    CHECK ([c isError] && has ([c result], @"outside the folders"), "refused: through a symlink out of the folder");
    c = runTool (t, PC_TOOL_EDITOR, D (@"command", @"view", @"path", [outside stringByAppendingPathComponent:@"secret.txt"], nil));
    CHECK ([c isError] && has ([c result], @"outside"), "refused: a folder that isn't shared");
    c = runTool (t, PC_TOOL_EDITOR, D (@"command", @"view", @"path", [proj stringByAppendingPathComponent:@"../private/secret.txt"], nil));
    CHECK ([c isError], "refused: .. out of the folder");
    c = runTool (t, PC_TOOL_EDITOR, D (@"command", @"create", @"path", [ro stringByAppendingPathComponent:@"new.txt"], @"file_text", @"x", nil));
    CHECK ([c isError] && has ([c result], @"read-only") && ![[NSFileManager defaultManager] fileExistsAtPath:[ro stringByAppendingPathComponent:@"new.txt"]],
           "refused: writing in a read-only folder");
    c = runTool (t, PC_TOOL_EDITOR, D (@"command", @"view", @"path", [ro stringByAppendingPathComponent:@"notes.txt"], nil));
    CHECK (![c isError] && has ([c result], @"two"), "a read-only folder can be read");
    c = runTool (t, PC_TOOL_EDITOR, D (@"command", @"undo_edit", @"path", [proj stringByAppendingPathComponent:@"README.md"], nil));
    CHECK ([c isError] && has ([c result], @"Unknown command"), "unknown command");
    c = runTool (t, @"computer", [NSDictionary dictionary]);
    CHECK ([c isError] && has ([c result], @"Unknown tool"), "unknown tool");

    c = runTool (t, PC_TOOL_EDITOR, D (@"command", @"create", @"path", [proj stringByAppendingPathComponent:@"lib/util/strings.h"], @"file_text", @"#define X 1\n", nil));
    CHECK (![c isError] && [get (@"proj/lib/util/strings.h") isEqual:@"#define X 1\n"] && [[c summary] isEqual:@"Write proj/lib/util/strings.h"],
           "create: a new file, its folders made");
    c = runTool (t, PC_TOOL_EDITOR, D (@"command", @"str_replace", @"path", [proj stringByAppendingPathComponent:@"src/main.c"], @"old_str", @"return 0;", @"new_str", @"return 1;", nil));
    CHECK (![c isError] && has (get (@"proj/src/main.c"), @"return 1;") && [[[NSFileManager defaultManager] directoryContentsAtPath:P (@"backups")] count] == 1,
           "str_replace: one match replaced, a backup kept");
    c = runTool (t, PC_TOOL_EDITOR, D (@"command", @"str_replace", @"path", [proj stringByAppendingPathComponent:@"src/main.c"], @"old_str", @"nothing like it", @"new_str", @"x", nil));
    CHECK ([c isError] && has ([c result], @"No match"), "str_replace: no match");
    put (@"proj/twice.txt", @"a\na\n");
    c = runTool (t, PC_TOOL_EDITOR, D (@"command", @"str_replace", @"path", [proj stringByAppendingPathComponent:@"twice.txt"], @"old_str", @"a", @"new_str", @"b", nil));
    CHECK ([c isError] && has ([c result], @"Found 2 matches") && [get (@"proj/twice.txt") isEqual:@"a\na\n"], "str_replace: two matches, nothing changed");
    c = runTool (t, PC_TOOL_EDITOR, D (@"command", @"insert", @"path", [proj stringByAppendingPathComponent:@"twice.txt"], @"insert_line", INT (0), @"insert_text", @"top\n", nil));
    PCToolCall *c2 = runTool (t, PC_TOOL_EDITOR, D (@"command", @"insert", @"path", [proj stringByAppendingPathComponent:@"twice.txt"], @"insert_line", INT (3), @"insert_text", @"end", nil));
    CHECK (![c isError] && ![c2 isError] && [get (@"proj/twice.txt") isEqual:@"top\na\na\nend\n"], "insert: at the top and after the last line (%s)", [get (@"proj/twice.txt") UTF8String]);
    c = runTool (t, PC_TOOL_EDITOR, D (@"command", @"insert", @"path", [proj stringByAppendingPathComponent:@"twice.txt"], @"insert_line", INT (99), @"insert_text", @"x", nil));
    CHECK ([c isError] && has ([c result], @"Invalid insert_line"), "insert: a line past the end");

    /* an old Mac text file: Mac Roman, CR line endings, executable bit */
    NSString *cafe = [NSString stringWithUTF8String:"caf\xc3\xa9\rline two\r"];
    [[cafe dataUsingEncoding:NSMacOSRomanStringEncoding] writeToFile:[proj stringByAppendingPathComponent:@"old.txt"] atomically:NO];
    chmod ([[proj stringByAppendingPathComponent:@"old.txt"] fileSystemRepresentation], 0755);
    c = runTool (t, PC_TOOL_EDITOR, D (@"command", @"view", @"path", [proj stringByAppendingPathComponent:@"old.txt"], nil));
    CHECK (![c isError] && has ([c result], [NSString stringWithUTF8String:"     1\tcaf\xc3\xa9\n     2\tline two\n"]), "Mac Roman + CR: shown as text, one line each");
    c = runTool (t, PC_TOOL_EDITOR, D (@"command", @"str_replace", @"path", [proj stringByAppendingPathComponent:@"old.txt"], @"old_str", @"line two", @"new_str", @"line 2\nline 3", nil));
    NSData *d = [NSData dataWithContentsOfFile:[proj stringByAppendingPathComponent:@"old.txt"]];
    NSString *want = [NSString stringWithUTF8String:"caf\xc3\xa9\rline 2\rline 3\r"];
    CHECK (![c isError] && [d isEqual:[want dataUsingEncoding:NSMacOSRomanStringEncoding]], "Mac Roman + CR: kept when edited");
    CHECK ([[[[NSFileManager defaultManager] fileAttributesAtPath:[proj stringByAppendingPathComponent:@"old.txt"] traverseLink:NO] objectForKey:NSFilePosixPermissions] intValue] == 0755,
           "an edit keeps the file's permissions");
}

static BOOL alive (int pid) { return kill (pid, 0) == 0; }

static void testBash (void) {
    PCClientTools *t = [[[PCClientTools alloc] initWithAccess:grants folders:[NSArray arrayWithObjects:proj, ro, nil]] autorelease];
    PCToolCall *c = [t prepare:use (PC_TOOL_BASH, D (@"command", @"ls", nil))];
    CHECK (![c isDone] && [c needsApproval] && [[c summary] isEqual:@"Run: ls"] && [[c path] isEqual:proj], "bash: Ask folder -> needs approval, starts in the folder");
    [[grants grantForFolder:proj] setCommands:PCCommandsAlways];
    c = runTool (t, PC_TOOL_BASH, D (@"command", @"ls; echo err >&2", nil));
    CHECK (![c needsApproval] && ![c isError] && has ([c result], @"README.md") && has ([c result], @"err"), "bash: Always -> runs; stdout + stderr (%s)", [[c result] UTF8String]);
    c = runTool (t, PC_TOOL_BASH, D (@"command", @"cd src && pwd", nil));
    PCToolCall *c2 = runTool (t, PC_TOOL_BASH, D (@"command", @"ls", nil));
    CHECK (has ([c result], @"/proj/src") && has ([c2 result], @"main.c") && !has ([c2 result], @"README") && [[t workingFolder] hasSuffix:@"/proj/src"],
           "bash: the working folder carries over (%s)", [[c2 result] UTF8String]);
    c = runTool (t, PC_TOOL_BASH, D (@"command", @"echo \"$PATH\"; echo $BASH", nil));
    BOOL mp = [[NSFileManager defaultManager] fileExistsAtPath:@"/opt/local/bin"];
    CHECK ((!mp || [[c result] hasPrefix:@"/opt/local/bin:"]) && has ([c result], PCShellPath ()),
           "bash: MacPorts first on the PATH (when installed), the chosen shell runs (%s; %s)", [[c result] UTF8String], [PCShellDescription () UTF8String]);
    c = runTool (t, PC_TOOL_BASH, D (@"command", @"exit 3", nil));
    CHECK (![c isError] && has ([c result], @"[exit status 3]"), "bash: exit status reported (%s)", [[c result] UTF8String]);
    c = runTool (t, PC_TOOL_BASH, D (@"restart", YESNUM, nil));
    CHECK (has ([c result], @"restarted") && [[t workingFolder] isEqual:proj], "bash: restart goes back to the folder");
    c = runTool (t, PC_TOOL_BASH, D (@"command", @"cd /; pwd", nil));
    PCToolCall *out = [t prepare:use (PC_TOOL_BASH, D (@"command", @"ls", nil))];
    CHECK ([out needsApproval], "bash: a shell that left the folders needs approval again, even in an Always folder");
    runTool (t, PC_TOOL_BASH, D (@"restart", YESNUM, nil));
    [t setTimeout:1.5];
    put (@"pid", @"");
    NSDate *t0 = [NSDate date];
    c = runTool (t, PC_TOOL_BASH, D (@"command", [NSString stringWithFormat:@"sleep 300 & echo $! > %@; echo started; sleep 30", P (@"pid")], nil));
    int bg = [get (@"pid") intValue];
    usleep (300000);
    CHECK ([c isError] && has ([c result], @"started") && has ([c result], @"stopped") && [[NSDate date] timeIntervalSinceDate:t0] < 8,
           "bash: a command over its time limit is stopped (%.1f s)", [[NSDate date] timeIntervalSinceDate:t0]);
    CHECK (bg > 0 && !alive (bg), "bash: ... with what it started in the background");
    [t setTimeout:30];
    [t setMaxOutput:1000];
    c = runTool (t, PC_TOOL_BASH, D (@"command", @"i=0; while [ $i -lt 400 ]; do echo line$i; i=$((i+1)); done", nil));
    CHECK (has ([c result], @"line0\n") && has ([c result], @"line399") && has ([c result], @"characters left out") && [[c result] length] < 1200,
           "bash: long output keeps its start and end (%u chars)", (unsigned) [[c result] length]);
    [[grants grantForFolder:proj] setCommands:PCCommandsNever];
    c = [t prepare:use (PC_TOOL_BASH, D (@"command", @"ls", nil))];
    CHECK ([c isError] && has ([c result], @"hasn't allowed"), "bash: Never -> refused (%s)", [[c result] UTF8String]);
    [[grants grantForFolder:proj] setCommands:PCCommandsAsk];
}

/* ---------- the loop, against the fake API ---------- */

@interface Approver : NSObject {
@public
    int asked, ran, stopped;
    BOOL allow, cancelWhenAsked;
    PCTurn *turn;
    NSMutableArray *summaries;
}
@end
@implementation Approver
- (id)init { if ((self = [super init])) summaries = [[NSMutableArray alloc] init]; return self; }
- (void)dealloc { [summaries release]; [super dealloc]; }
- (void)toolSession:(PCToolSession *)s approve:(PCToolCall *)c {
    asked++;
    [summaries addObject:[c summary]];
    if (cancelWhenAsked) { [turn cancel]; return; }
    [s answer:c allow:allow];
}
- (void)toolSession:(PCToolSession *)s stoppedAsking:(PCToolCall *)c { stopped++; }
- (void)toolSession:(PCToolSession *)s didRun:(PCToolCall *)c { ran++; }
@end

static Rec *runToolTurn (PCConversation *c, PCToolSession *s, Approver *a) {
    Rec *r = [[[Rec alloc] init] autorelease];
    PCTurn *t = [[[PCTurn alloc] initWithAPI:api conversation:c delegate:r] autorelease];
    a->turn = t;
    [t setMaxTokens:4000];
    [t setStallSeconds:3 maxRetries:3 retryBase:0.2];
    [t setToolHandler:s];
    [t start];
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:30];
    while (r->doneInfo == nil && [end timeIntervalSinceNow] > 0) spin (0.02);
    return r;
}

static NSArray *roles (PCConversation *c) {
    NSMutableArray *a = [NSMutableArray array];
    NSEnumerator *e = [[c messages] objectEnumerator];
    PCMessage *m;
    while ((m = [e nextObject])) [a addObject:[m role]];
    return a;
}

/* the content of the last system message in a logged request */
static NSArray *noteBlocks (NSDictionary *req) {
    NSEnumerator *e = [[[req objectForKey:@"body"] objectForKey:@"messages"] reverseObjectEnumerator];
    NSDictionary *m;
    while ((m = [e nextObject])) if ([[m objectForKey:@"role"] isEqual:@"system"]) {
        id c = [m objectForKey:@"content"];
        return [c isKindOfClass:[NSArray class]] ? c : [NSArray arrayWithObject:D (@"type", @"text", @"text", c, nil)];
    }
    return nil;
}

static void testLoop (void) {
    reset ();
    PCConversation *c = newConv (@"claude-haiku-5-5");
    [c setShowThinking:YES];
    [c appendUserText:@"Hello"];
    Rec *r = runTurn (c, 15, NO);
    CHECK ([r->text isEqual:@"Echo: Hello"] && ![[c betas] containsObject:@"inline-tools-2026-09-15"], "loop: a plain first reply, no tools beta yet");

    [c setFolders:[NSArray arrayWithObjects:[[grants grantForFolder:proj] state], [[grants grantForFolder:ro] state], nil]];
    CHECK ([[c folderPaths] isEqual:[NSArray arrayWithObjects:proj, ro, nil]] && [[c toldFolders] count] == 0, "loop: folders set, not told yet");
    [c appendUserText:@"What's in README.md?"];
    PCClientTools *tools = [[[PCClientTools alloc] initWithAccess:grants folders:[c folderPaths]] autorelease];
    Approver *a = [[[Approver alloc] init] autorelease];
    PCToolSession *s = [[[PCToolSession alloc] initWithTools:tools approver:a] autorelease];
    script ([NSArray arrayWithObject:D (@"tool_use", [NSArray arrayWithObject:D (@"name", PC_TOOL_EDITOR, @"input",
             D (@"command", @"view", @"path", [proj stringByAppendingPathComponent:@"README.md"], nil), nil)], nil)]);
    r = runToolTurn (c, s, a);
    NSArray *log = reqlog ();
    NSDictionary *first = [log objectAtIndex:[log count] - 2], *second = [log lastObject];
    NSArray *note = noteBlocks (first);
    NSString *noteText = [[note lastObject] objectForKey:@"text"];
    CHECK ([note count] == 3 && [[[note objectAtIndex:0] objectForKey:@"type"] isEqual:@"tool_addition"] &&
           [[[[note objectAtIndex:0] objectForKey:@"tool"] objectForKey:@"definition"] isEqual:D (@"type", @"text_editor_20250728", @"name", PC_TOOL_EDITOR, nil)] &&
           [[[[note objectAtIndex:1] objectForKey:@"tool"] objectForKey:@"definition"] isEqual:D (@"type", @"bash_20250124", @"name", PC_TOOL_BASH, nil)],
           "loop: the note adds the editor and bash by value (proj asks before commands)");
    CHECK (has (noteText, proj) && has (noteText, @"read and write") && has (noteText, @"read only") && has (noteText, @"Mac OS X") && has (noteText, @"approves each one") &&
           has (noteText, PCShellDescription ()) && has (noteText, @"GNU bash "),
           "loop: the note names the folders and what's allowed (%s)", [noteText UTF8String]);
    CHECK (has ([[first objectForKey:@"headers"] objectForKey:@"anthropic-beta"], @"inline-tools-2026-09-15"), "loop: the inline-tools beta is sent");
    CHECK ([r->events containsObject:@"tools"] && [r->events containsObject:@"toolResults"] && [[r->doneInfo objectForKey:@"stopReason"] isEqual:@"end_turn"] &&
           [r->text hasSuffix:@"Results:      1\t# Proj\n     2\tA test.\n"], "loop: tool run, result sent, Claude answers from it (%s)", [r->text UTF8String]);
    CHECK ([[roles (c) componentsJoinedByString:@","] isEqual:@"user,assistant,user,system,assistant,user,assistant"],
           "loop: stored as user, system note, tool call, tool results, answer (%s)", [[roles (c) componentsJoinedByString:@","] UTF8String]);
    CHECK ([[second objectForKey:@"input_transformations"] count] == 0 && [[second objectForKey:@"status"] intValue] == 200, "loop: nothing earlier edited (error mode)");
    CHECK ([[c toldFolders] count] == 2 && [[c activeClientTools] isEqual:[NSArray arrayWithObjects:PC_TOOL_EDITOR, PC_TOOL_BASH, nil]],
           "loop: Claude now has the editor and bash (%s)", [[[c activeClientTools] description] UTF8String]);

    /* a command: Ask -> declined, then allowed */
    [c appendUserText:@"Run ls"];
    a->allow = NO;
    script ([NSArray arrayWithObject:D (@"tool_use", [NSArray arrayWithObject:D (@"name", PC_TOOL_BASH, @"input", D (@"command", @"ls", nil), nil)], nil)]);
    r = runToolTurn (c, s, a);
    CHECK (a->asked == 1 && [[a->summaries lastObject] isEqual:@"Run: ls"] && has (r->text, @"ERROR The user declined"), "approval: declined -> Claude is told (%s)", [r->text UTF8String]);
    [c appendUserText:@"Please, run ls"];
    a->allow = YES;
    script ([NSArray arrayWithObject:D (@"tool_use", [NSArray arrayWithObject:D (@"name", PC_TOOL_BASH, @"input", D (@"command", @"ls", nil), nil)], nil)]);
    r = runToolTurn (c, s, a);
    CHECK (a->asked == 2 && has (r->text, @"README.md") && !has (r->text, @"ERROR"), "approval: allowed -> runs (%s)", [r->text UTF8String]);

    /* two calls in one reply, then a reply that stops while asking */
    [c appendUserText:@"Two things"];
    NSArray *two = [NSArray arrayWithObjects:D (@"name", PC_TOOL_EDITOR, @"input", D (@"command", @"view", @"path", [ro stringByAppendingPathComponent:@"notes.txt"], nil), nil),
                    D (@"name", PC_TOOL_EDITOR, @"input", D (@"command", @"create", @"path", [ro stringByAppendingPathComponent:@"x.txt"], @"file_text", @"x", nil), nil), nil];
    script ([NSArray arrayWithObject:D (@"tool_use", two, nil)]);
    r = runToolTurn (c, s, a);
    CHECK (has (r->text, @"two") && has (r->text, @"| ERROR ") && has (r->text, @"read-only"), "two calls: both answered, in order; the refused one as an error");
    [c appendUserText:@"Stop me"];
    a->cancelWhenAsked = YES;
    script ([NSArray arrayWithObject:D (@"tool_use", [NSArray arrayWithObject:D (@"name", PC_TOOL_BASH, @"input", D (@"command", @"echo would-delete", nil), nil)], nil)]);
    r = runToolTurn (c, s, a);
    PCMessage *last = [[c messages] lastObject];
    CHECK ([[r->doneInfo objectForKey:@"cancelled"] boolValue] && a->stopped == 1 && [[last role] isEqual:@"user"] && [[last meta] objectForKey:@"toolResults"] != nil &&
           has ([last json], @"Not run"), "stopped while asking: the question is withdrawn, the call answered 'not run'");
    a->cancelWhenAsked = NO;
    [c appendUserText:@"Fine, never mind"];
    r = runTurn (c, 15, NO);
    CHECK ([r->text isEqual:@"Echo: Fine, never mind"] && [[lastReq () objectForKey:@"status"] intValue] == 200, "...and the chat goes on (the fake accepts the history)");

    /* a reply cut off with an unanswered call: the next message answers it first */
    NSString *aj = PCJSONFromObject (D (@"role", @"assistant", @"content", [NSArray arrayWithObject:D (@"type", @"tool_use", @"id", @"toolu_cut", @"name", PC_TOOL_BASH,
                                                                                                        @"input", D (@"command", @"ls", nil), nil)], nil));
    [c appendAssistantJSON:aj meta:D (@"stopReason", @"max_tokens", nil)];
    CHECK ([[[c unansweredToolUses] lastObject] objectForKey:@"id"] != nil, "an unanswered call is noticed");
    [c appendUserText:@"Go on"];
    NSArray *content = [[[c messages] lastObject] content];
    CHECK ([[[content objectAtIndex:0] objectForKey:@"type"] isEqual:@"tool_result"] && [[[content objectAtIndex:0] objectForKey:@"is_error"] boolValue] &&
           [[[content objectAtIndex:1] objectForKey:@"text"] isEqual:@"Go on"], "...the next message starts with an error result for it");
    r = runTurn (c, 15, NO);
    CHECK ([[lastReq () objectForKey:@"status"] intValue] == 200, "...and the API takes it");

    /* commands off for every folder: bash withdrawn */
    [[grants grantForFolder:proj] setCommands:PCCommandsNever];
    [c setFolders:[NSArray arrayWithObjects:[[grants grantForFolder:proj] state], [[grants grantForFolder:ro] state], nil]];
    [c appendUserText:@"No shell now"];
    r = runTurn (c, 15, NO);
    note = noteBlocks (lastReq ());
    CHECK ([note count] == 2 && [[[note objectAtIndex:0] objectForKey:@"type"] isEqual:@"tool_removal"] && [[[[note objectAtIndex:0] objectForKey:@"tool"] objectForKey:@"name"] isEqual:PC_TOOL_BASH] &&
           has ([[note lastObject] objectForKey:@"text"], @"no shell commands") && [[c activeClientTools] isEqual:[NSArray arrayWithObject:PC_TOOL_EDITOR]],
           "commands off everywhere: bash withdrawn by reference, the note says so");
    unsigned before = [[c messages] count];
    [c setFolders:[c folders]];
    [c appendUserText:@"Same as before"];
    CHECK ([[c messages] count] == before + 1, "the same folders again: no new note");
    r = runTurn (c, 15, NO);
    [[grants grantForFolder:proj] setCommands:PCCommandsAsk];
    [c setFolders:[NSArray arrayWithObjects:[[grants grantForFolder:proj] state], nil]];
    [c appendUserText:@"Shell back, docs gone"];
    r = runTurn (c, 15, NO);
    note = noteBlocks (lastReq ());
    CHECK ([note count] == 2 && [[[[note objectAtIndex:0] objectForKey:@"tool"] objectForKey:@"definition"] isEqual:D (@"type", @"bash_20250124", @"name", PC_TOOL_BASH, nil)] &&
           !has ([[note lastObject] objectForKey:@"text"], ro), "commands back: bash added again by value; the note lists only proj");

    /* saved and loaded: folders, tools and the beta come back */
    PCConversation *c2 = [PCConversation conversationWithPlist:[c plist]];
    CHECK ([[c2 toldFolders] isEqual:[c toldFolders]] && [[c2 activeClientTools] isEqual:[c activeClientTools]] && [[c2 betas] containsObject:@"inline-tools-2026-09-15"] &&
           [[c2 requestBodyWithMaxTokens:100] isEqual:[c requestBodyWithMaxTokens:100]], "saved + loaded: same folders, tools, beta and request");

    [c setFolders:[NSArray array]];
    [c appendUserText:@"Read README.md"];
    script ([NSArray arrayWithObject:D (@"tool_use", [NSArray arrayWithObject:D (@"name", PC_TOOL_EDITOR, @"input", D (@"command", @"view", @"path", @"/x", nil), nil)], nil)]);
    r = runTurn (c, 15, NO);
    note = noteBlocks (lastReq ());
    CHECK ([note count] == 3 && [[[note objectAtIndex:0] objectForKey:@"type"] isEqual:@"tool_removal"] && [[[note objectAtIndex:1] objectForKey:@"type"] isEqual:@"tool_removal"] &&
           has ([[note lastObject] objectForKey:@"text"], @"stopped sharing") && [[c activeClientTools] count] == 0 && has (r->text, @"don't have the tool"),
           "folders withdrawn: both tools removed; Claude can't call them (%s)", [r->text UTF8String]);
    CHECK ([[lastReq () objectForKey:@"input_transformations"] count] == 0, "...and still nothing earlier edited");
}

int main (int argc, char **argv) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    if (argc < 4) { fprintf (stderr, "usage: toolstest python fake-anthropic.py scratchdir\n"); return 2; }
    ppctls_global_init ();
    NSString *dir = [NSString stringWithUTF8String:argv[3]];
    [[NSFileManager defaultManager] removeFileAtPath:dir handler:nil];
    [[NSFileManager defaultManager] createDirectoryAtPath:[dir stringByDeletingLastPathComponent] attributes:nil];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir attributes:nil];
    scratch = [[dir stringByAppendingPathComponent:@"work"] retain];
    [[NSFileManager defaultManager] createDirectoryAtPath:scratch attributes:nil];
    NSString *portFile = [dir stringByAppendingPathComponent:@"port"];
    NSTask *fake = [[NSTask alloc] init];
    [fake setLaunchPath:[NSString stringWithUTF8String:argv[1]]];
    [fake setArguments:[NSArray arrayWithObjects:[NSString stringWithUTF8String:argv[2]], portFile, @"--key", @"sk-test-key", nil]];
    [fake launch];
    int i;
    NSString *port = nil;
    for (i = 0; i < 100 && port == nil; i++) { usleep (100000); port = [NSString stringWithContentsOfFile:portFile]; }
    if (port == nil) { fprintf (stderr, "fake API didn't start\n"); [fake terminate]; return 1; }
    base = [[NSString alloc] initWithFormat:@"http://127.0.0.1:%@", port];
    api = [[PCAPI apiWithBaseURL:base key:@"sk-test-key"] retain];
    printf ("[%s] fake API at %s\n", PPC_SLICE, [base UTF8String]);

    testPaths ();
    testEditor ();
    testBash ();
    testLoop ();

    ctl (@"POST", @"/_ctl/quit", nil);
    [fake waitUntilExit];
    [fake release];
    printf ("%d checks, %d failed\n", checks, failures);
    [pool release];
    return failures > 0;
}
