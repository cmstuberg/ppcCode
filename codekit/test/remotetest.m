/* remotetest: folders on another machine (PCSSH, remote grants, PCClientTools over
 * SSH, the folder note), against sshd servers this test starts on 127.0.0.1 as this
 * user (MacPorts OpenSSH and Mac OS X 10.5's own), with its own HOME (~/.ssh/config,
 * keys, known_hosts), and test/fake-anthropic.py for the loop.
 *
 *   remotetest <python> <fake-anthropic.py> <scratch dir>
 *
 * Prints one line per check; exits 1 if any fails. Needs /opt/local/sbin/sshd. */
#import "CodeKit.h"
#import "PCSSH.h"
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
static BOOL has (id s, NSString *x) {
    if ([s isKindOfClass:[NSArray class]]) s = [s componentsJoinedByString:@","];
    return [s isKindOfClass:[NSString class]] && [s rangeOfString:x].location != NSNotFound;
}
static NSString *W;   /* scratch */
static NSString *me;
static NSString *P (NSString *rel) { return [W stringByAppendingPathComponent:rel]; }
static void put (NSString *rel, NSString *s) {
    [[NSFileManager defaultManager] createDirectoryAtPath:[P (rel) stringByDeletingLastPathComponent] attributes:nil];
    [s writeToFile:P (rel) atomically:NO encoding:NSUTF8StringEncoding error:NULL];
}
static int sh (NSString *cmd) { return system ([cmd UTF8String]); }

/* a prompter that answers from a script and remembers what it was asked */
@interface Prompter : NSObject <PCSSHPrompter> {
@public
    BOOL trust;
    NSMutableArray *secrets, *asked;
}
@end
@implementation Prompter
- (id)init { if ((self = [super init])) { trust = YES; secrets = [[NSMutableArray alloc] init]; asked = [[NSMutableArray alloc] init]; } return self; }
- (BOOL)sshTrustHost:(NSString *)host keyType:(NSString *)type fingerprint:(NSString *)fp {
    [asked addObject:[NSString stringWithFormat:@"trust %@ %@ %@", host, type, fp]];
    return trust;
}
- (NSString *)sshSecret:(NSString *)prompt forHost:(NSString *)host {
    [asked addObject:prompt];
    if ([secrets count] == 0) return nil;
    NSString *s = [[[secrets objectAtIndex:0] retain] autorelease];
    [secrets removeObjectAtIndex:0];
    return s;
}
@end

static void startServers (BOOL otherHostKey) {
    NSString *cfg = [NSString stringWithFormat:@"Port 2242\nListenAddress 127.0.0.1\nHostKey %@\nAuthorizedKeysFile %@\n"
        "PasswordAuthentication no\nKbdInteractiveAuthentication no\nUsePAM no\nStrictModes no\nPidFile %@\n"
        "Subsystem sftp /opt/local/libexec/sftp-server\n",
        P (otherHostKey ? @"srv/host_ed25519_b" : @"srv/host_ed25519"), P (@"srv/authorized_keys"), P (@"srv/modern.pid")];
    put (@"srv/modern.cfg", cfg);
    sh ([NSString stringWithFormat:@"/opt/local/sbin/sshd -f '%@' -E '%@'", P (@"srv/modern.cfg"), P (@"srv/modern.log")]);
    usleep (500000);
}
static void stopModern (void) { sh ([NSString stringWithFormat:@"kill $(cat '%@') 2>/dev/null; sleep 1", P (@"srv/modern.pid")]); }

static void setup (void) {
    me = [NSUserName () retain];
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:P (@"srv") attributes:nil];
    [fm createDirectoryAtPath:P (@"home") attributes:nil];
    [fm createDirectoryAtPath:P (@"home/.ssh") attributes:nil];
    chmod ([P (@"srv") fileSystemRepresentation], 0700);
    chmod ([P (@"home/.ssh") fileSystemRepresentation], 0700);
    NSString *kg = @"/opt/local/bin/ssh-keygen -q -N ''";
    sh ([NSString stringWithFormat:@"%@ -t ed25519 -f '%@' -C h1; %@ -t ed25519 -f '%@' -C h2; /usr/bin/ssh-keygen -q -N '' -t rsa -b 2048 -f '%@'",
         kg, P (@"srv/host_ed25519"), kg, P (@"srv/host_ed25519_b"), P (@"srv/host_rsa")]);
    sh ([NSString stringWithFormat:@"%@ -t ed25519 -f '%@' -C plain; /opt/local/bin/ssh-keygen -q -N 'open sesame' -t ed25519 -f '%@' -C locked; "
         "/usr/bin/ssh-keygen -q -N '' -t rsa -b 2048 -f '%@'",
         kg, P (@"home/.ssh/id_ed25519"), P (@"home/.ssh/id_locked"), P (@"home/.ssh/id_rsa_old")]);
    sh ([NSString stringWithFormat:@"cat '%@.pub' '%@.pub' '%@.pub' > '%@'; chmod 600 '%@'", P (@"home/.ssh/id_ed25519"), P (@"home/.ssh/id_locked"),
         P (@"home/.ssh/id_rsa_old"), P (@"srv/authorized_keys"), P (@"srv/authorized_keys")]);
    put (@"home/.ssh/config", [NSString stringWithFormat:@"# test config\nHost testbox\n    HostName 127.0.0.1\n    Port 2242\n    User %@\n"
        "    IdentityFile ~/.ssh/id_ed25519\n\nHost lockedbox\n    HostName 127.0.0.1\n    Port 2242\n    IdentityFile ~/.ssh/id_locked\n\n"
        "Host oldbox\n    HostName 127.0.0.1\n    Port 2243\n    IdentityFile ~/.ssh/id_rsa_old\n\nHost *.lan\n    User lanuser\n    Port 2200\n", me]);
    put (@"home/.ssh/known_hosts", @"");
    put (@"srv/legacy.cfg", [NSString stringWithFormat:@"Port 2243\nListenAddress 127.0.0.1\nHostKey %@\nAuthorizedKeysFile %@\n"
        "PasswordAuthentication no\nChallengeResponseAuthentication no\nUsePAM no\nUsePrivilegeSeparation no\nStrictModes no\nPidFile %@\n"
        "Subsystem sftp /usr/libexec/sftp-server\n", P (@"srv/host_rsa"), P (@"srv/authorized_keys"), P (@"srv/legacy.pid")]);
    setenv ("HOME", [P (@"home") fileSystemRepresentation], 1);
    unsetenv ("SSH_AUTH_SOCK");
    startServers (NO);
    sh ([NSString stringWithFormat:@"/usr/sbin/sshd -f '%@' 2> '%@'", P (@"srv/legacy.cfg"), P (@"srv/legacy.log")]);
    usleep (500000);
}

static Prompter *prompter;

static void testTargets (void) {
    PCSSHTarget *t = [PCSSHTarget targetWithSpec:@"testbox"];
    CHECK ([[t host] isEqual:@"127.0.0.1"] && [t port] == 2242 && [[t user] isEqual:me] && [[t identityFiles] count] == 1 &&
           [[[t identityFiles] objectAtIndex:0] hasSuffix:@"/home/.ssh/id_ed25519"], "config: an alias -> HostName, Port, User, IdentityFile (~ expanded)");
    t = [PCSSHTarget targetWithSpec:@"pc.lan"];
    CHECK ([[t host] isEqual:@"pc.lan"] && [[t user] isEqual:@"lanuser"] && [t port] == 2200, "config: a Host *.lan pattern");
    t = [PCSSHTarget targetWithSpec:@"bob@pc.lan:2222"];
    CHECK ([[t user] isEqual:@"bob"] && [t port] == 2222, "user@host:port beats the config");
    t = [PCSSHTarget targetWithSpec:@"elsewhere"];
    CHECK ([[t host] isEqual:@"elsewhere"] && [t port] == 22 && [[t user] isEqual:me] && [[t identityFiles] count] == 1,
           "no config entry: port 22, this user, the default keys that exist (%d)", (int) [[t identityFiles] count]);
    NSString *spec = nil, *path = nil;
    CHECK (PCSplitRemote (@"ssh://mini/Users/x/a b", &spec, &path) && [spec isEqual:@"mini"] && [path isEqual:@"/Users/x/a b"] &&
           [PCRemoteDisplay (@"ssh://mini/Users/x") isEqual:@"mini:/Users/x"] && [PCShellQuote (@"it's") isEqual:@"'it'\\''s'"] &&
           [PCResolvePath (@"ssh://mini/a/./b/../c", nil) isEqual:@"ssh://mini/a/c"], "names: split, display, quoting, standardizing");
}

static void testConnections (void) {
    PCSSHPool *pool = [[[PCSSHPool alloc] init] autorelease];
    [pool setKnownHostsFile:P (@"support/known_hosts")];
    [pool setPrompter:prompter];
    NSString *err = nil;
    PCSSHConnection *c = [pool connectionTo:@"testbox" error:&err];
    NSString *fp = [c fingerprint];
    CHECK (c != nil && [prompter->asked count] == 1 && has ([prompter->asked objectAtIndex:0], @"trust 127.0.0.1 ED25519 SHA256:"),
           "first connection: asked to trust the host key (%s)", [[prompter->asked description] UTF8String]);
    CHECK (has ([c system], @"Darwin") && has ([c system], @"bash"), "the machine says what it is (%s)", [[c system] UTF8String]);
    CHECK ([pool connectionTo:@"testbox" error:&err] == c, "one connection per machine, reused");
    PCSSHPool *again = [[[PCSSHPool alloc] init] autorelease];
    [again setKnownHostsFile:P (@"support/known_hosts")];
    [again setPrompter:prompter];
    [prompter->asked removeAllObjects];
    CHECK ([again connectionTo:@"testbox" error:&err] != nil && [prompter->asked count] == 0, "a host accepted before: no question (our known_hosts)");
    [again closeAll];
    [pool closeAll];

    /* the server's key changes: refused, no question */
    stopModern ();
    startServers (YES);
    PCSSHPool *p3 = [[[PCSSHPool alloc] init] autorelease];
    [p3 setKnownHostsFile:P (@"support/known_hosts")];
    [p3 setPrompter:prompter];
    err = nil;
    CHECK ([p3 connectionTo:@"testbox" error:&err] == nil && has (err, @"CHANGED") && [prompter->asked count] == 0,
           "a changed host key: refused without asking (%s)", [err UTF8String]);
    [p3 forgetHostKey:@"testbox"];
    prompter->trust = NO;
    err = nil;
    CHECK ([p3 connectionTo:@"testbox" error:&err] == nil && has (err, @"wasn't accepted") && [prompter->asked count] == 1, "forgotten, asked again; declined -> no connection");
    prompter->trust = YES;
    [prompter->asked removeAllObjects];
    PCSSHConnection *c3 = [p3 connectionTo:@"testbox" error:&err];
    CHECK (c3 != nil && ![[c3 fingerprint] isEqual:fp] && [prompter->asked count] == 1, "accepted: connected with the new key");
    [p3 closeAll];
    stopModern ();
    startServers (NO);
    [p3 forgetHostKey:@"testbox"];

    /* an encrypted key: wrong passphrase, then the right one (remembered for the run) */
    PCSSHPool *p4 = [[[PCSSHPool alloc] init] autorelease];
    [p4 setKnownHostsFile:P (@"support/known_hosts")];
    [p4 setPrompter:prompter];
    [prompter->asked removeAllObjects];
    [prompter->secrets setArray:[NSArray arrayWithObjects:@"wrong", @"open sesame", nil]];
    PCSSHConnection *c4 = [p4 connectionTo:@"lockedbox" error:&err];
    NSArray *qs = prompter->asked;
    CHECK (c4 != nil && [qs count] == 3 && has ([qs objectAtIndex:1], @"Passphrase for ~/.ssh/id_locked") && has ([qs objectAtIndex:2], @"try again"),
           "an encrypted key: passphrase asked, a wrong one asked again (%s)", [[qs description] UTF8String]);
    [c4 close];
    [prompter->asked removeAllObjects];
    CHECK ([p4 connectionTo:@"lockedbox" error:&err] != nil && [prompter->asked count] == 0, "...and remembered while running");
    [p4 closeAll];

    /* Mac OS X 10.5's own sshd, RSA */
    PCSSHConnection *c5 = [p4 connectionTo:@"oldbox" error:&err];
    CHECK (c5 != nil && has ([c5 system], @"Darwin 9"), "an old server (10.5's sshd, RSA): connected (%s)", err ? [err UTF8String] : [[c5 system] UTF8String]);

    /* files */
    NSString *d = PCResolvePath (P (@"remote"), nil);
    [[NSFileManager defaultManager] createDirectoryAtPath:d attributes:nil];
    NSData *data = [@"line one\nline two\n" dataUsingEncoding:NSUTF8StringEncoding];
    CHECK ([c5 writeFile:[d stringByAppendingPathComponent:@"deep/er/f.txt"] data:data error:&err] &&
           [[NSData dataWithContentsOfFile:[d stringByAppendingPathComponent:@"deep/er/f.txt"]] isEqual:data], "sftp: write (folders made)");
    chmod ([[d stringByAppendingPathComponent:@"deep/er/f.txt"] fileSystemRepresentation], 0750);
    [c5 writeFile:[d stringByAppendingPathComponent:@"deep/er/f.txt"] data:[@"new\n" dataUsingEncoding:NSUTF8StringEncoding] error:&err];
    struct stat st;
    stat ([[d stringByAppendingPathComponent:@"deep/er/f.txt"] fileSystemRepresentation], &st);
    CHECK ((st.st_mode & 0777) == 0750 && [[c5 readFile:[d stringByAppendingPathComponent:@"deep/er/f.txt"] max:1000 error:&err] isEqual:[@"new\n" dataUsingEncoding:NSUTF8StringEncoding]],
           "sftp: rewrite keeps the mode; read back");
    CHECK ([[[c5 list:[d stringByAppendingPathComponent:@"deep"]] valueForKey:@"name"] isEqual:[NSArray arrayWithObject:@"er"]] &&
           [[[c5 stat:[d stringByAppendingPathComponent:@"deep"]] objectForKey:@"isDir"] boolValue] && [c5 stat:[d stringByAppendingPathComponent:@"nope"]] == nil,
           "sftp: list, stat");
    CHECK ([[c5 resolve:[d stringByAppendingPathComponent:@"deep/../deep/er/new/x"]] isEqual:[d stringByAppendingPathComponent:@"deep/er/new/x"]],
           "sftp: resolve (.. and parts that don't exist yet)");
    BOOL to = NO;
    NSMutableData *o = [NSMutableData data];
    CHECK ([c5 run:@"echo out; echo err >&2; exit 4" output:o maxBytes:1000 timeout:10 timedOut:&to error:&err] == 4 &&
           has ([[[NSString alloc] initWithData:o encoding:NSUTF8StringEncoding] autorelease], @"out\nerr"), "exec: output + errors, exit status");
    [p4 closeAll];
}

static PCFolderAccess *grants;
static NSString *remoteRoot, *outsideDir;

static PCToolCall *runTool (PCClientTools *t, NSString *name, NSDictionary *input) {
    static int n = 0;
    PCToolCall *c = [t prepare:D (@"type", @"tool_use", @"id", [NSString stringWithFormat:@"toolu_r%d", ++n], @"name", name, @"input", input, nil)];
    if (![c isDone] && ![c needsApproval]) [t run:c];
    return c;
}

static void testTools (void) {
    PCSSHPool *pool = [PCSSHPool sharedPool];
    [pool setKnownHostsFile:P (@"support/known_hosts")];
    [pool setPrompter:prompter];
    NSString *local = PCResolvePath (P (@"proj"), nil);
    outsideDir = [PCResolvePath (P (@"outside"), nil) retain];
    [[NSFileManager defaultManager] createDirectoryAtPath:local attributes:nil];
    [[NSFileManager defaultManager] createDirectoryAtPath:outsideDir attributes:nil];
    put (@"outside/secret.txt", @"nope");
    put (@"proj/README.md", @"# Proj\nA test.\n");
    [[NSFileManager defaultManager] createSymbolicLinkAtPath:P (@"proj/escape") pathContent:outsideDir];
    NSString *err = nil;
    PCSSHConnection *c = [pool connectionTo:@"testbox" error:&err];
    remoteRoot = [PCRemoteURL (@"testbox", [c resolve:local]) retain];
    grants = [[PCFolderAccess alloc] initWithFile:P (@"support/Folders.plist")];
    PCFolderGrant *g = [grants grantRemoteFolder:remoteRoot write:YES commands:PCCommandsAlways system:[c system]];
    [grants save];
    PCFolderAccess *back = [[[PCFolderAccess alloc] initWithFile:P (@"support/Folders.plist")] autorelease];
    PCFolderGrant *g2 = [back grantForFolder:remoteRoot];
    CHECK (g != nil && [g isRemote] && [[g remoteSpec] isEqual:@"testbox"] && [[g displayPath] hasPrefix:@"testbox:/"] && g2 != nil &&
           [[g2 system] isEqual:[c system]] && [[[g2 state] objectForKey:@"system"] isEqual:[c system]], "a remote grant: saved and read back, with its system");
    PCClientTools *t = [[[PCClientTools alloc] initWithAccess:grants folders:[NSArray arrayWithObject:remoteRoot]] autorelease];
    [t setBackupDir:P (@"backups")];
    NSString *disp = [g displayPath];
    PCToolCall *r = runTool (t, PC_TOOL_EDITOR, D (@"command", @"view", @"path", [disp stringByAppendingString:@"/README.md"], nil));
    CHECK (![r isError] && has ([r result], @"     1\t# Proj") && has ([r summary], @"Read proj/README.md"), "view over SFTP, machine:/path (%s)", [[r result] UTF8String]);
    r = runTool (t, PC_TOOL_EDITOR, D (@"command", @"view", @"path", [[g remotePath] stringByAppendingString:@"/README.md"], nil));
    CHECK (![r isError] && has ([r result], @"A test."), "a plain path inside the remote folder works too");
    r = runTool (t, PC_TOOL_EDITOR, D (@"command", @"view", @"path", @"README.md", nil));
    CHECK (![r isError] && has ([r result], @"A test."), "a relative path: inside the (first) folder");
    r = runTool (t, PC_TOOL_EDITOR, D (@"command", @"view", @"path", disp, nil));
    CHECK (![r isError] && has ([r result], @"README.md\n") && has ([r result], disp), "view a remote folder");
    r = runTool (t, PC_TOOL_EDITOR, D (@"command", @"create", @"path", [disp stringByAppendingString:@"/src/new.c"], @"file_text", @"int x;\n", nil));
    CHECK (![r isError] && [[NSString stringWithContentsOfFile:P (@"proj/src/new.c") encoding:NSUTF8StringEncoding error:NULL] isEqual:@"int x;\n"], "create over SFTP");
    [[@"one\rtwo\r" dataUsingEncoding:NSMacOSRomanStringEncoding] writeToFile:P (@"proj/old.txt") atomically:NO];
    r = runTool (t, PC_TOOL_EDITOR, D (@"command", @"str_replace", @"path", [disp stringByAppendingString:@"/old.txt"], @"old_str", @"two", @"new_str", @"2", nil));
    CHECK (![r isError] && [[NSData dataWithContentsOfFile:P (@"proj/old.txt")] isEqual:[@"one\r2\r" dataUsingEncoding:NSMacOSRomanStringEncoding]] &&
           [[[NSFileManager defaultManager] directoryContentsAtPath:P (@"backups")] count] == 1 &&
           has ([[[NSFileManager defaultManager] directoryContentsAtPath:P (@"backups")] lastObject], @"testbox-old.txt"),
           "str_replace over SFTP: CR kept; the backup comes here, named after the machine");
    r = runTool (t, PC_TOOL_EDITOR, D (@"command", @"insert", @"path", [disp stringByAppendingString:@"/README.md"], @"insert_line", INT (2), @"insert_text", @"More.", nil));
    CHECK (![r isError] && [[NSString stringWithContentsOfFile:P (@"proj/README.md") encoding:NSUTF8StringEncoding error:NULL] isEqual:@"# Proj\nA test.\nMore.\n"], "insert over SFTP");
    r = runTool (t, PC_TOOL_EDITOR, D (@"command", @"view", @"path", [disp stringByAppendingString:@"/escape/secret.txt"], nil));
    CHECK ([r isError] && has ([r result], @"outside the shared folder"), "a link out of the remote folder: resolved there, refused (%s)", [[r result] UTF8String]);
    r = runTool (t, PC_TOOL_EDITOR, D (@"command", @"view", @"path", [@"testbox:" stringByAppendingString:outsideDir], nil));
    CHECK ([r isError] && has ([r result], @"outside the folders"), "another folder on that machine: refused");
    r = runTool (t, PC_TOOL_BASH, D (@"command", @"pwd; echo $PATH; uname -s", nil));
    CHECK (![r isError] && has ([r result], [g remotePath]) && has ([r result], @"Darwin") &&
           (![[NSFileManager defaultManager] fileExistsAtPath:@"/opt/local/bin"] || has ([r result], @"/opt/local/bin")),
           "bash on the remote machine, in the folder, with MacPorts/Homebrew on the PATH (%s)", [[r result] UTF8String]);
    r = runTool (t, PC_TOOL_BASH, D (@"command", @"cd src && ls", nil));
    PCToolCall *r2 = runTool (t, PC_TOOL_BASH, D (@"command", @"pwd; exit 3", nil));
    CHECK (has ([r result], @"new.c") && has ([r2 result], @"/src") && has ([r2 result], @"[exit status 3]") && has ([t workingFolder], @"ssh://testbox/"),
           "remote bash: the folder carries over, exit status (%s)", [[r2 result] UTF8String]);
    [t setTimeout:2];
    NSDate *t0 = [NSDate date];
    r = runTool (t, PC_TOOL_BASH, D (@"command", @"echo started; sleep 30", nil));
    CHECK ([r isError] && has ([r result], @"started") && has ([r result], @"stopped") && [[NSDate date] timeIntervalSinceDate:t0] < 10,
           "remote bash: over its time limit -> stopped (%.1f s)", [[NSDate date] timeIntervalSinceDate:t0]);
    [t setTimeout:60];
    [g setCanWrite:NO];
    r = runTool (t, PC_TOOL_EDITOR, D (@"command", @"create", @"path", [disp stringByAppendingString:@"/x.txt"], @"file_text", @"x", nil));
    CHECK ([r isError] && has ([r result], @"read-only") && has ([r result], @"testbox:/"), "a read-only remote folder: no changes");
    [g setCanWrite:YES];
}

static void testLoop (void) {
    reset ();
    PCConversation *c = newConv (@"claude-haiku-5-5");
    PCFolderGrant *g = [grants grantForFolder:remoteRoot];
    [c setFolders:[NSArray arrayWithObject:[g state]]];
    [c appendUserText:@"What's in the README there?"];
    script ([NSArray arrayWithObject:D (@"tool_use", [NSArray arrayWithObject:D (@"name", PC_TOOL_EDITOR, @"input",
             D (@"command", @"view", @"path", [[g displayPath] stringByAppendingString:@"/README.md"], nil), nil)], nil)]);
    PCClientTools *tools = [[[PCClientTools alloc] initWithAccess:grants folders:[c folderPaths]] autorelease];
    PCToolSession *s = [[[PCToolSession alloc] initWithTools:tools approver:nil] autorelease];
    Rec *r = [[[Rec alloc] init] autorelease];
    PCTurn *t = [[[PCTurn alloc] initWithAPI:api conversation:c delegate:r] autorelease];
    [t setStallSeconds:3 maxRetries:3 retryBase:0.2];
    [t setToolHandler:s];
    [t start];
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:30];
    while (r->doneInfo == nil && [end timeIntervalSinceNow] > 0) spin (0.02);
    NSArray *log = reqlog ();
    NSArray *msgs = [[[log objectAtIndex:[log count] - 2] objectForKey:@"body"] objectForKey:@"messages"];
    NSString *note = nil;
    NSEnumerator *e = [msgs objectEnumerator];
    NSDictionary *m;
    while ((m = [e nextObject])) if ([[m objectForKey:@"role"] isEqual:@"system"]) note = [[[m objectForKey:@"content"] lastObject] objectForKey:@"text"];
    CHECK (has (note, [g displayPath]) && has (note, @"on the machine testbox") && has (note, @"Darwin") && has (note, @"machine:/path") &&
           has (note, @"Shell commands run on testbox"), "the note: the remote folder, its machine, where commands run (%s)", [note UTF8String]);
    CHECK ([r->text hasPrefix:@"Results:"] && has (r->text, @"More.") && [[lastReq () objectForKey:@"input_transformations"] count] == 0,
           "Claude reads a remote file through the loop (%s)", [r->text UTF8String]);
}

int main (int argc, char **argv) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    if (argc < 4) { fprintf (stderr, "usage: remotetest python fake-anthropic.py scratchdir\n"); return 2; }
    if (![[NSFileManager defaultManager] fileExistsAtPath:@"/opt/local/sbin/sshd"]) { printf ("0 checks, 0 failed (no /opt/local/sbin/sshd: skipped)\n"); return 0; }
    ppctls_global_init ();
    NSString *dir = [NSString stringWithUTF8String:argv[3]];
    [[NSFileManager defaultManager] removeFileAtPath:dir handler:nil];
    [[NSFileManager defaultManager] createDirectoryAtPath:[dir stringByDeletingLastPathComponent] attributes:nil];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir attributes:nil];
    W = [PCResolvePath ([dir stringByAppendingPathComponent:@"work"], nil) retain];
    [[NSFileManager defaultManager] createDirectoryAtPath:W attributes:nil];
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
    prompter = [[Prompter alloc] init];
    setup ();

    testTargets ();
    testConnections ();
    testTools ();
    testLoop ();

    [[PCSSHPool sharedPool] closeAll];
    stopModern ();
    sh ([NSString stringWithFormat:@"kill $(cat '%@') 2>/dev/null", P (@"srv/legacy.pid")]);
    ctl (@"POST", @"/_ctl/quit", nil);
    [fake waitUntilExit];
    [fake release];
    printf ("%d checks, %d failed\n", checks, failures);
    [pool release];
    return failures > 0;
}
