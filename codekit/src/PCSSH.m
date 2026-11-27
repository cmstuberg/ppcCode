#import "PCSSH.h"
#include <libssh2.h>
#include <libssh2_sftp.h>
#include <sys/types.h>
#include <sys/socket.h>
#include <sys/select.h>
#include <netinet/in.h>
#include <netdb.h>
#include <fcntl.h>
#include <unistd.h>
#include <errno.h>
#include <fnmatch.h>

#define S ((LIBSSH2_SESSION *) session)
#define SFTP ((LIBSSH2_SFTP *) sftp)

/* --- names --- */

BOOL PCSplitRemote (NSString *url, NSString **spec, NSString **path) {
    if (![url hasPrefix:@"ssh://"]) return NO;
    NSString *rest = [url substringFromIndex:6];
    NSRange r = [rest rangeOfString:@"/"];
    if (r.location == NSNotFound || r.location == 0) return NO;
    if (spec) *spec = [rest substringToIndex:r.location];
    if (path) *path = [rest substringFromIndex:r.location];
    return YES;
}
NSString *PCRemoteURL (NSString *spec, NSString *path) { return [NSString stringWithFormat:@"ssh://%@%@", spec, [path hasPrefix:@"/"] ? path : [@"/" stringByAppendingString:path]]; }
NSString *PCRemoteDisplay (NSString *url) {
    NSString *spec, *path;
    return PCSplitRemote (url, &spec, &path) ? [NSString stringWithFormat:@"%@:%@", spec, path] : url;
}
NSString *PCShellQuote (NSString *s) {
    NSMutableString *m = [NSMutableString stringWithString:s ?: @""];
    [m replaceOccurrencesOfString:@"'" withString:@"'\\''" options:0 range:NSMakeRange (0, [m length])];
    return [NSString stringWithFormat:@"'%@'", m];
}

static NSString *home (void) {   /* where ~/.ssh is: CODEKIT_SSH_HOME (tests), else HOME */
    const char *o = getenv ("CODEKIT_SSH_HOME");
    if (o != NULL && *o) return [NSString stringWithUTF8String:o];
    const char *h = getenv ("HOME");
    return h != NULL && *h ? [NSString stringWithUTF8String:h] : NSHomeDirectory ();
}
static NSString *shortened (NSString *p) {   /* ~/... with the same home the config comes from */
    NSString *h = home ();
    return [p hasPrefix:[h stringByAppendingString:@"/"]] ? [@"~" stringByAppendingString:[p substringFromIndex:[h length]]] : p;
}
static NSString *expandTilde (NSString *p) { return [p hasPrefix:@"~/"] ? [home () stringByAppendingPathComponent:[p substringFromIndex:2]] : p; }

/* --- ~/.ssh/config --- */

@implementation PCSSHTarget

+ (PCSSHTarget *)targetWithSpec:(NSString *)spec {
    PCSSHTarget *t = [[[PCSSHTarget alloc] init] autorelease];
    t->spec = [spec copy];
    NSString *h = spec, *u = nil;
    int port = 0;
    NSRange at = [h rangeOfString:@"@" options:NSBackwardsSearch];
    if (at.location != NSNotFound) { u = [h substringToIndex:at.location]; h = [h substringFromIndex:NSMaxRange (at)]; }
    NSRange colon = [h rangeOfString:@":" options:NSBackwardsSearch];
    if (colon.location != NSNotFound) { port = [[h substringFromIndex:NSMaxRange (colon)] intValue]; h = [h substringToIndex:colon.location]; }
    /* the first value of each setting, from every Host block whose pattern matches */
    NSString *hostName = nil, *cu = nil;
    int cport = 0;
    NSMutableArray *ids = [NSMutableArray array];
    NSString *cfg = [NSString stringWithContentsOfFile:[home () stringByAppendingPathComponent:@".ssh/config"] encoding:NSUTF8StringEncoding error:NULL];
    BOOL on = YES;
    NSEnumerator *e = [[cfg componentsSeparatedByString:@"\n"] objectEnumerator];
    NSString *line;
    while ((line = [e nextObject])) {
        line = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if ([line length] == 0 || [line hasPrefix:@"#"]) continue;
        NSRange sp = [line rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@" \t="]];
        if (sp.location == NSNotFound) continue;
        NSString *k = [[line substringToIndex:sp.location] lowercaseString];
        NSString *v = [[line substringFromIndex:sp.location + 1] stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@" \t=\""]];
        if ([k isEqual:@"host"]) {
            on = NO;
            NSEnumerator *pe = [[v componentsSeparatedByString:@" "] objectEnumerator];
            NSString *pat;
            while ((pat = [pe nextObject])) {
                BOOL neg = [pat hasPrefix:@"!"];
                if (neg) pat = [pat substringFromIndex:1];
                if ([pat length] && fnmatch ([pat UTF8String], [h UTF8String], 0) == 0) { if (neg) { on = NO; break; } on = YES; }
            }
            continue;
        }
        if ([k isEqual:@"match"]) { on = NO; continue; }
        if (!on) continue;
        if ([k isEqual:@"hostname"] && hostName == nil) hostName = v;
        else if ([k isEqual:@"user"] && cu == nil) cu = v;
        else if ([k isEqual:@"port"] && cport == 0) cport = [v intValue];
        else if ([k isEqual:@"identityfile"]) [ids addObject:expandTilde (v)];
    }
    t->host = [(hostName ?: h) copy];
    t->user = [(u ?: cu ?: NSUserName ()) copy];
    t->port = port ?: (cport ?: 22);
    if ([ids count] == 0) {
        NSString *k;
        NSEnumerator *de = [[NSArray arrayWithObjects:@"id_ed25519", @"id_ecdsa", @"id_rsa", nil] objectEnumerator];
        while ((k = [de nextObject])) {
            NSString *p = [[home () stringByAppendingPathComponent:@".ssh"] stringByAppendingPathComponent:k];
            if ([[NSFileManager defaultManager] fileExistsAtPath:p]) [ids addObject:p];
        }
    }
    t->identityFiles = [ids copy];
    return t;
}

+ (NSArray *)configuredHosts {
    NSMutableArray *a = [NSMutableArray array];
    NSString *cfg = [NSString stringWithContentsOfFile:[home () stringByAppendingPathComponent:@".ssh/config"] encoding:NSUTF8StringEncoding error:NULL];
    NSEnumerator *e = [[cfg componentsSeparatedByString:@"\n"] objectEnumerator];
    NSString *line;
    while ((line = [e nextObject])) {
        line = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if ([line length] < 5 || ![[[line substringToIndex:5] lowercaseString] isEqual:@"host "]) continue;
        NSEnumerator *pe = [[[line substringFromIndex:5] componentsSeparatedByString:@" "] objectEnumerator];
        NSString *h;
        while ((h = [pe nextObject]))
            if ([h length] && [h rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"*?!"]].location == NSNotFound && ![a containsObject:h])
                [a addObject:h];
    }
    return a;
}

- (void)dealloc { [spec release]; [host release]; [user release]; [identityFiles release]; [super dealloc]; }
- (NSString *)spec { return spec; }
- (NSString *)host { return host; }
- (NSString *)user { return user; }
- (int)port { return port; }
- (NSArray *)identityFiles { return identityFiles; }
@end

/* --- a connection --- */

static NSString *keyTypeName (int t) {
    switch (t) {
    case LIBSSH2_HOSTKEY_TYPE_RSA: return @"RSA";
    case LIBSSH2_HOSTKEY_TYPE_DSS: return @"DSA";
    case LIBSSH2_HOSTKEY_TYPE_ECDSA_256: case LIBSSH2_HOSTKEY_TYPE_ECDSA_384: case LIBSSH2_HOSTKEY_TYPE_ECDSA_521: return @"ECDSA";
    case LIBSSH2_HOSTKEY_TYPE_ED25519: return @"ED25519";
    default: return @"unknown";
    }
}
static int knownHostKeyBits (int t) {
    switch (t) {
    case LIBSSH2_HOSTKEY_TYPE_RSA: return LIBSSH2_KNOWNHOST_KEY_SSHRSA;
    case LIBSSH2_HOSTKEY_TYPE_DSS: return LIBSSH2_KNOWNHOST_KEY_SSHDSS;
    case LIBSSH2_HOSTKEY_TYPE_ECDSA_256: return LIBSSH2_KNOWNHOST_KEY_ECDSA_256;
    case LIBSSH2_HOSTKEY_TYPE_ECDSA_384: return LIBSSH2_KNOWNHOST_KEY_ECDSA_384;
    case LIBSSH2_HOSTKEY_TYPE_ECDSA_521: return LIBSSH2_KNOWNHOST_KEY_ECDSA_521;
    case LIBSSH2_HOSTKEY_TYPE_ED25519: return LIBSSH2_KNOWNHOST_KEY_ED25519;
    default: return LIBSSH2_KNOWNHOST_KEY_UNKNOWN;
    }
}
static NSString *base64NoPad (const unsigned char *h, int n) {
    static const char *b = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    NSMutableString *s = [NSMutableString string];
    int i;
    for (i = 0; i < n; i += 3) {
        unsigned v = h[i] << 16 | (i + 1 < n ? h[i + 1] << 8 : 0) | (i + 2 < n ? h[i + 2] : 0);
        [s appendFormat:@"%c%c", b[v >> 18 & 63], b[v >> 12 & 63]];
        if (i + 1 < n) [s appendFormat:@"%c", b[v >> 6 & 63]];
        if (i + 2 < n) [s appendFormat:@"%c", b[v & 63]];
    }
    return s;
}

static NSString *lastError (void *session, NSString *what) {
    char *m = NULL;
    libssh2_session_last_error ((LIBSSH2_SESSION *) session, &m, NULL, 0);
    return [NSString stringWithFormat:@"%@: %s", what, m ? m : "unknown error"];
}

/* keyboard-interactive: every prompt gets the password (kept in the session's abstract) */
static LIBSSH2_USERAUTH_KBDINT_RESPONSE_FUNC (kbdint) {
    const char *pw = *(const char **) *abstract;   /* the slot holds &password */
    int i;
    for (i = 0; i < num_prompts; i++) {
        responses[i].text = strdup (pw ? pw : "");
        responses[i].length = (unsigned int) strlen (responses[i].text);
    }
}

/* Does this private key need a passphrase? PEM keys say ENCRYPTED; OpenSSH-format keys
 * ("openssh-key-v1") name their cipher right after the magic: "none" = not encrypted. */
static BOOL keyIsEncrypted (NSString *file) {
    NSString *t = [NSString stringWithContentsOfFile:file encoding:NSASCIIStringEncoding error:NULL];
    if (t == nil) return NO;
    if ([t rangeOfString:@"ENCRYPTED"].location != NSNotFound) return YES;
    if ([t rangeOfString:@"BEGIN OPENSSH PRIVATE KEY"].location == NSNotFound) return NO;
    static const char *b64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    unsigned char out[64];
    int n = 0, bits = 0, acc = 0;
    NSArray *lines = [t componentsSeparatedByString:@"\n"];
    unsigned i;
    for (i = 1; i < [lines count] && n < 60; i++) {
        const char *l = [[lines objectAtIndex:i] UTF8String];
        if (strncmp (l, "-----", 5) == 0) break;
        for (; *l && n < 60; l++) {
            const char *f = strchr (b64, *l);
            if (f == NULL || *l == 0) continue;
            acc = acc << 6 | (int) (f - b64); bits += 6;
            if (bits >= 8) { bits -= 8; out[n++] = (unsigned char) (acc >> bits & 0xff); }
        }
    }
    if (n < 19 || memcmp (out, "openssh-key-v1", 15) != 0) return NO;
    unsigned len = out[15] << 24 | out[16] << 16 | out[17] << 8 | out[18];
    return !(len == 4 && n >= 23 && memcmp (out + 19, "none", 4) == 0);
}

@interface PCSSHPool (Private)
- (NSString *)knownHostsFile;
- (NSString *)passphraseFor:(NSString *)keyFile;
- (void)rememberPassphrase:(NSString *)p for:(NSString *)keyFile;
@end

@implementation PCSSHConnection

- (id)initWithTarget:(PCSSHTarget *)t {
    if ((self = [super init])) { target = [t retain]; sock = -1; lock = [[NSRecursiveLock alloc] init]; }
    return self;
}

- (void)dealloc { [self close]; [target release]; [system release]; [fingerprint release]; [lock release]; [super dealloc]; }
- (PCSSHTarget *)target { return target; }
- (NSString *)system { return system; }
- (NSString *)fingerprint { return fingerprint; }

- (void)close {
    [lock lock];
    if (sftp) { libssh2_sftp_shutdown (SFTP); sftp = NULL; }
    if (session) { libssh2_session_disconnect (S, "bye"); libssh2_session_free (S); session = NULL; }
    if (sock >= 0) { close (sock); sock = -1; }
    [lock unlock];
}

static int connectTimeout (NSString *host, int port, double secs, NSString **err) {
    struct addrinfo hints, *ai = NULL, *a;
    memset (&hints, 0, sizeof hints);
    hints.ai_family = AF_UNSPEC; hints.ai_socktype = SOCK_STREAM;
    char ps[16]; snprintf (ps, sizeof ps, "%d", port);
    if (getaddrinfo ([host UTF8String], ps, &hints, &ai) != 0) { *err = [NSString stringWithFormat:@"Can't find the machine \"%@\".", host]; return -1; }
    int s = -1;
    for (a = ai; a != NULL && s < 0; a = a->ai_next) {
        s = socket (a->ai_family, a->ai_socktype, a->ai_protocol);
        if (s < 0) continue;
        int fl = fcntl (s, F_GETFL, 0);
        fcntl (s, F_SETFL, fl | O_NONBLOCK);
        int r = connect (s, a->ai_addr, a->ai_addrlen);
        if (r != 0 && errno == EINPROGRESS) {
            fd_set w; FD_ZERO (&w); FD_SET (s, &w);
            struct timeval tv = { (long) secs, 0 };
            int soerr = 0; socklen_t sl = sizeof soerr;
            if (select (s + 1, NULL, &w, NULL, &tv) == 1 && getsockopt (s, SOL_SOCKET, SO_ERROR, &soerr, &sl) == 0 && soerr == 0) r = 0;
        }
        if (r != 0) { close (s); s = -1; continue; }
        fcntl (s, F_SETFL, fl);
    }
    freeaddrinfo (ai);
    if (s < 0) *err = [NSString stringWithFormat:@"Can't connect to %@ (port %d).", host, port];
    return s;
}

- (BOOL)checkHostKey:(PCSSHPool *)pool error:(NSString **)err {
    size_t len = 0; int type = 0;
    const char *key = libssh2_session_hostkey (S, &len, &type);
    const char *h = libssh2_hostkey_hash (S, LIBSSH2_HOSTKEY_HASH_SHA256);
    if (key == NULL || h == NULL) { *err = @"The server sent no host key."; return NO; }
    fingerprint = [[@"SHA256:" stringByAppendingString:base64NoPad ((const unsigned char *) h, 32)] retain];
    const char *hostC = [[target host] UTF8String];
    int port = [target port];
    LIBSSH2_KNOWNHOSTS *all = libssh2_knownhost_init (S);
    NSString *mine = [pool knownHostsFile];
    libssh2_knownhost_readfile (all, [[home () stringByAppendingPathComponent:@".ssh/known_hosts"] fileSystemRepresentation], LIBSSH2_KNOWNHOST_FILE_OPENSSH);
    if (mine != nil) libssh2_knownhost_readfile (all, [mine fileSystemRepresentation], LIBSSH2_KNOWNHOST_FILE_OPENSSH);
    int r = libssh2_knownhost_checkp (all, hostC, port, key, len, LIBSSH2_KNOWNHOST_TYPE_PLAIN | LIBSSH2_KNOWNHOST_KEYENC_RAW, NULL);
    libssh2_knownhost_free (all);
    if (r == LIBSSH2_KNOWNHOST_CHECK_MATCH) return YES;
    if (r == LIBSSH2_KNOWNHOST_CHECK_MISMATCH) {
        *err = [NSString stringWithFormat:@"The host key of %@ has CHANGED (now %@ %@). That can mean someone is intercepting the "
                "connection, or the machine was reinstalled. Not connecting. If you know why it changed, remove %@ from "
                "~/.ssh/known_hosts (and Forget Host Key in ppcCode) and connect again.",
                [target host], keyTypeName (type), fingerprint, [target host]];
        return NO;
    }
    id p = [pool prompter];
    if (p == nil || ![p sshTrustHost:[target host] keyType:keyTypeName (type) fingerprint:fingerprint]) {
        *err = [NSString stringWithFormat:@"%@'s host key (%@ %@) wasn't accepted.", [target host], keyTypeName (type), fingerprint];
        return NO;
    }
    if (mine != nil) {   /* save it in our file only */
        LIBSSH2_KNOWNHOSTS *ours = libssh2_knownhost_init (S);
        libssh2_knownhost_readfile (ours, [mine fileSystemRepresentation], LIBSSH2_KNOWNHOST_FILE_OPENSSH);
        NSString *entry = port == 22 ? [target host] : [NSString stringWithFormat:@"[%@]:%d", [target host], port];
        libssh2_knownhost_addc (ours, [entry UTF8String], NULL, key, len, NULL, 0,
                                LIBSSH2_KNOWNHOST_TYPE_PLAIN | LIBSSH2_KNOWNHOST_KEYENC_RAW | knownHostKeyBits (type), NULL);
        [[NSFileManager defaultManager] createDirectoryAtPath:[mine stringByDeletingLastPathComponent] attributes:nil];
        libssh2_knownhost_writefile (ours, [mine fileSystemRepresentation], LIBSSH2_KNOWNHOST_FILE_OPENSSH);
        libssh2_knownhost_free (ours);
    }
    return YES;
}

- (BOOL)login:(PCSSHPool *)pool error:(NSString **)err {
    const char *u = [[target user] UTF8String];
    char *methods = libssh2_userauth_list (S, u, (unsigned int) strlen (u));
    if (methods == NULL && libssh2_userauth_authenticated (S)) return YES;
    NSString *ms = methods ? [NSString stringWithUTF8String:methods] : @"";
    if ([ms rangeOfString:@"publickey"].location != NSNotFound) {
        if (getenv ("SSH_AUTH_SOCK") != NULL) {   /* ssh-agent */
            LIBSSH2_AGENT *ag = libssh2_agent_init (S);
            if (ag != NULL && libssh2_agent_connect (ag) == 0 && libssh2_agent_list_identities (ag) == 0) {
                struct libssh2_agent_publickey *id = NULL, *prev = NULL;
                while (libssh2_agent_get_identity (ag, &id, prev) == 0) {
                    if (libssh2_agent_userauth (ag, u, id) == 0) { libssh2_agent_disconnect (ag); libssh2_agent_free (ag); return YES; }
                    prev = id;
                }
                libssh2_agent_disconnect (ag);
            }
            if (ag != NULL) libssh2_agent_free (ag);
        }
        NSEnumerator *e = [[target identityFiles] objectEnumerator];
        NSString *kf;
        while ((kf = [e nextObject])) {
            if (![[NSFileManager defaultManager] isReadableFileAtPath:kf]) continue;
            NSString *pub = [kf stringByAppendingString:@".pub"];
            const char *pubC = [[NSFileManager defaultManager] fileExistsAtPath:pub] ? [pub fileSystemRepresentation] : NULL;
            NSString *pass = [pool passphraseFor:kf];
            BOOL locked = keyIsEncrypted (kf);
            int r = locked && pass == nil ? LIBSSH2_ERROR_FILE
                  : libssh2_userauth_publickey_fromfile_ex (S, u, (unsigned int) strlen (u), pubC, [kf fileSystemRepresentation], pass ? [pass UTF8String] : NULL);
            int tries = 0;
            while (r != 0 && (r == LIBSSH2_ERROR_FILE || locked) && [pool prompter] != nil && tries++ < 3) {   /* encrypted: ask */
                pass = [[pool prompter] sshSecret:[NSString stringWithFormat:@"Passphrase for %@%@:", shortened (kf),
                                                   tries > 1 ? @" (try again)" : @""] forHost:[target host]];
                if (pass == nil) break;
                r = libssh2_userauth_publickey_fromfile_ex (S, u, (unsigned int) strlen (u), pubC, [kf fileSystemRepresentation], [pass UTF8String]);
                if (r == 0) [pool rememberPassphrase:pass for:kf];
            }
            if (r == 0) return YES;
        }
    }
    BOOL pw = [ms rangeOfString:@"password"].location != NSNotFound, kb = [ms rangeOfString:@"keyboard-interactive"].location != NSNotFound;
    int tries = 0;
    while ((pw || kb) && [pool prompter] != nil && tries++ < 3) {
        NSString *p = [[pool prompter] sshSecret:[NSString stringWithFormat:@"Password for %@@%@%@:", [target user], [target host],
                                                  tries > 1 ? @" (try again)" : @""] forHost:[target host]];
        if (p == nil) break;
        int r;
        if (pw) r = libssh2_userauth_password (S, u, [p UTF8String]);
        else {
            const char *pc = [p UTF8String];
            *libssh2_session_abstract (S) = (void *) &pc;
            r = libssh2_userauth_keyboard_interactive (S, u, kbdint);
            *libssh2_session_abstract (S) = NULL;
        }
        if (r == 0) return YES;
    }
    *err = [NSString stringWithFormat:@"Couldn't log in to %@ as %@ (%@).", [target host], [target user], [ms length] ? ms : @"no methods"];
    return NO;
}

- (BOOL)connect:(PCSSHPool *)pool error:(NSString **)err {
    [lock lock];
    [self close];
    sock = connectTimeout ([target host], [target port], 15, err);
    BOOL ok = NO;
    if (sock >= 0) {
        session = libssh2_session_init ();
        libssh2_session_set_timeout (S, 30000);
        if (libssh2_session_handshake (S, sock) != 0) *err = lastError (session, [NSString stringWithFormat:@"SSH with %@ failed", [target host]]);
        else if ([self checkHostKey:pool error:err] && [self login:pool error:err]) {
            libssh2_keepalive_config (S, 1, 60);
            sftp = libssh2_sftp_init (S);
            if (sftp == NULL) *err = lastError (session, [NSString stringWithFormat:@"%@ has no SFTP", [target host]]);
            else ok = YES;
        }
    }
    if (!ok) { [self close]; [lock unlock]; return NO; }
    /* what the machine is (for telling Claude) */
    NSMutableData *o = [NSMutableData data];
    BOOL to = NO; NSString *e2 = nil;
    [self run:@"uname -srm; sw_vers -productVersion 2>/dev/null; bash --version 2>/dev/null | head -1" output:o maxBytes:4096 timeout:15 timedOut:&to error:&e2];
    NSArray *l = [[[[NSString alloc] initWithData:o encoding:NSUTF8StringEncoding] autorelease] componentsSeparatedByString:@"\n"];
    NSString *un = [l count] > 0 ? [l objectAtIndex:0] : @"", *mac = nil, *bash = nil;
    unsigned i;
    for (i = 1; i < [l count]; i++) {
        NSString *x = [l objectAtIndex:i];
        if ([x hasPrefix:@"GNU bash"]) { NSRange r = [x rangeOfString:@"("]; bash = r.location != NSNotFound ? [x substringToIndex:r.location] : x; }
        else if ([x length] > 0 && [x rangeOfCharacterFromSet:[NSCharacterSet letterCharacterSet]].location == NSNotFound) mac = x;
    }
    /* 10.0-10.11 were "Mac OS X", 10.12 on "macOS" */
    NSArray *vp = [mac componentsSeparatedByString:@"."];
    BOOL old = [vp count] > 1 && [[vp objectAtIndex:0] intValue] == 10 && [[vp objectAtIndex:1] intValue] < 12;
    NSString *sys = mac != nil ? [NSString stringWithFormat:@"%@ %@ (%@)", old ? @"Mac OS X" : @"macOS", mac, un] : un;
    if (bash != nil) sys = [NSString stringWithFormat:@"%@, %@", sys, [bash stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]]];
    [system release];
    system = [sys copy];
    [lock unlock];
    return YES;
}

- (BOOL)isAlive {
    [lock lock];
    int next = 0;
    BOOL ok = session != NULL && sftp != NULL && libssh2_keepalive_send (S, &next) == 0;
    [lock unlock];
    return ok;
}

/* --- files --- */

- (NSDictionary *)stat:(NSString *)path {
    [lock lock];
    LIBSSH2_SFTP_ATTRIBUTES a;
    NSDictionary *d = nil;
    if (sftp && libssh2_sftp_stat (SFTP, [path UTF8String], &a) == 0)
        d = [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:LIBSSH2_SFTP_S_ISDIR (a.permissions)], @"isDir",
             [NSNumber numberWithUnsignedLongLong:a.filesize], @"size", [NSNumber numberWithUnsignedLong:a.permissions & 07777], @"mode", nil];
    [lock unlock];
    return d;
}

- (NSString *)realpath:(NSString *)path {
    [lock lock];
    char buf[4096];
    int n = sftp ? libssh2_sftp_realpath (SFTP, [path UTF8String], buf, sizeof buf - 1) : -1;
    NSString *r = nil;
    /* OpenSSH's sftp-server answers for missing paths too: check it exists */
    if (n > 0) { buf[n] = 0; r = [NSString stringWithUTF8String:buf]; }
    [lock unlock];
    if (r != nil && [self stat:r] == nil) r = nil;
    return r;
}

- (NSString *)resolve:(NSString *)path {
    NSMutableArray *parts = [NSMutableArray array];
    NSEnumerator *e = [[path componentsSeparatedByString:@"/"] objectEnumerator];
    NSString *c;
    while ((c = [e nextObject])) {
        if ([c length] == 0 || [c isEqual:@"."]) continue;
        if ([c isEqual:@".."]) { if ([parts count]) [parts removeLastObject]; continue; }
        [parts addObject:c];
    }
    int k;
    for (k = (int) [parts count]; k > 0; k--) {
        NSString *head = [@"/" stringByAppendingString:[[parts subarrayWithRange:NSMakeRange (0, k)] componentsJoinedByString:@"/"]];
        NSString *real = [self realpath:head];
        if (real == nil) continue;
        NSArray *rest = [parts subarrayWithRange:NSMakeRange (k, [parts count] - k)];
        return [rest count] ? [[real stringByAppendingString:@"/"] stringByAppendingString:[rest componentsJoinedByString:@"/"]] : real;
    }
    return [@"/" stringByAppendingString:[parts componentsJoinedByString:@"/"]];
}

- (NSArray *)list:(NSString *)dir {
    [lock lock];
    NSMutableArray *a = nil;
    LIBSSH2_SFTP_HANDLE *h = sftp ? libssh2_sftp_opendir (SFTP, [dir UTF8String]) : NULL;
    if (h != NULL) {
        a = [NSMutableArray array];
        char name[1024];
        LIBSSH2_SFTP_ATTRIBUTES at;
        int n;
        while ((n = libssh2_sftp_readdir (h, name, sizeof name - 1, &at)) > 0) {
            name[n] = 0;
            if (!strcmp (name, ".") || !strcmp (name, "..")) continue;
            [a addObject:[NSDictionary dictionaryWithObjectsAndKeys:[NSString stringWithUTF8String:name] ?: @"?", @"name",
                          [NSNumber numberWithBool:LIBSSH2_SFTP_S_ISDIR (at.permissions)], @"isDir", nil]];
        }
        libssh2_sftp_closedir (h);
        [a sortUsingDescriptors:[NSArray arrayWithObject:[[[NSSortDescriptor alloc] initWithKey:@"name" ascending:YES] autorelease]]];
    }
    [lock unlock];
    return a;
}

- (NSData *)readFile:(NSString *)path max:(unsigned long long)max error:(NSString **)err {
    NSDictionary *st = [self stat:path];
    if (st == nil) { *err = [NSString stringWithFormat:@"%@ doesn't exist.", path]; return nil; }
    if ([[st objectForKey:@"isDir"] boolValue]) { *err = [NSString stringWithFormat:@"%@ is a folder.", path]; return nil; }
    if ([[st objectForKey:@"size"] unsignedLongLongValue] > max) {
        *err = [NSString stringWithFormat:@"%@ is too big to open as text (%@ bytes).", path, [st objectForKey:@"size"]];
        return nil;
    }
    [lock lock];
    NSMutableData *d = nil;
    LIBSSH2_SFTP_HANDLE *h = libssh2_sftp_open (SFTP, [path UTF8String], LIBSSH2_FXF_READ, 0);
    if (h == NULL) *err = [NSString stringWithFormat:@"Couldn't read %@.", path];
    else {
        d = [NSMutableData data];
        char buf[32768];
        ssize_t n;
        while ((n = libssh2_sftp_read (h, buf, sizeof buf)) > 0) [d appendBytes:buf length:n];
        if (n < 0) { *err = [NSString stringWithFormat:@"Reading %@ failed.", path]; d = nil; }
        libssh2_sftp_close (h);
    }
    [lock unlock];
    return d;
}

- (BOOL)mkdirs:(NSString *)dir {
    NSArray *parts = [dir componentsSeparatedByString:@"/"];
    NSString *at = @"";
    unsigned i;
    for (i = 0; i < [parts count]; i++) {
        if ([[parts objectAtIndex:i] length] == 0) continue;
        at = [at stringByAppendingFormat:@"/%@", [parts objectAtIndex:i]];
        NSDictionary *st = [self stat:at];
        if (st != nil) { if (![[st objectForKey:@"isDir"] boolValue]) return NO; continue; }
        [lock lock];
        int r = libssh2_sftp_mkdir (SFTP, [at UTF8String], 0755);
        [lock unlock];
        if (r != 0) return NO;
    }
    return YES;
}

- (BOOL)writeFile:(NSString *)path data:(NSData *)data error:(NSString **)err {
    NSString *dir = [path stringByDeletingLastPathComponent];
    if (![self mkdirs:dir]) { *err = [NSString stringWithFormat:@"Couldn't create the folder %@.", dir]; return NO; }
    NSDictionary *old = [self stat:path];
    long mode = old != nil ? [[old objectForKey:@"mode"] longValue] : 0644;
    NSString *tmp = [dir stringByAppendingPathComponent:[NSString stringWithFormat:@".%@.ppccode-%d", [path lastPathComponent], (int) getpid ()]];
    [lock lock];
    BOOL ok = NO;
    LIBSSH2_SFTP_HANDLE *h = libssh2_sftp_open (SFTP, [tmp UTF8String], LIBSSH2_FXF_WRITE | LIBSSH2_FXF_CREAT | LIBSSH2_FXF_TRUNC, mode);
    if (h != NULL) {
        const char *p = [data bytes];
        size_t left = [data length];
        ok = YES;
        while (left > 0) {
            ssize_t n = libssh2_sftp_write (h, p, left);
            if (n <= 0) { ok = NO; break; }
            p += n; left -= n;
        }
        libssh2_sftp_close (h);
        if (ok) {   /* SFTP v3 renames don't overwrite: remove the old file just before */
            if (old != nil) libssh2_sftp_unlink (SFTP, [path UTF8String]);
            ok = libssh2_sftp_rename_ex (SFTP, [tmp UTF8String], (unsigned int) strlen ([tmp UTF8String]), [path UTF8String],
                                         (unsigned int) strlen ([path UTF8String]), LIBSSH2_SFTP_RENAME_OVERWRITE | LIBSSH2_SFTP_RENAME_ATOMIC) == 0;
            if (ok && old != nil) {
                LIBSSH2_SFTP_ATTRIBUTES a;
                memset (&a, 0, sizeof a);
                a.flags = LIBSSH2_SFTP_ATTR_PERMISSIONS;
                a.permissions = mode;
                libssh2_sftp_setstat (SFTP, [path UTF8String], &a);
            }
        }
        if (!ok) libssh2_sftp_unlink (SFTP, [tmp UTF8String]);
    }
    [lock unlock];
    if (!ok) *err = [NSString stringWithFormat:@"Couldn't write %@.", path];
    return ok;
}

/* --- commands --- */

- (void)cancel { cancelled = YES; }

static void waitSocket (int sock, void *session, double secs) {
    fd_set r, w;
    FD_ZERO (&r); FD_ZERO (&w);
    int dir = libssh2_session_block_directions ((LIBSSH2_SESSION *) session);
    if (dir & LIBSSH2_SESSION_BLOCK_INBOUND) FD_SET (sock, &r);
    if (dir & LIBSSH2_SESSION_BLOCK_OUTBOUND) FD_SET (sock, &w);
    struct timeval tv = { 0, (int) (secs * 1e6) };
    select (sock + 1, &r, &w, NULL, &tv);
}

- (int)run:(NSString *)command output:(NSMutableData *)output maxBytes:(unsigned)maxBytes
   timeout:(double)secs timedOut:(BOOL *)timedOut error:(NSString **)err {
    [lock lock];
    cancelled = NO;
    *timedOut = NO;
    if (session == NULL) { *err = @"Not connected."; [lock unlock]; return -1; }
    LIBSSH2_CHANNEL *ch = libssh2_channel_open_session (S);
    if (ch == NULL || libssh2_channel_exec (ch, [command UTF8String]) != 0) {
        *err = lastError (session, @"Couldn't run the command");
        if (ch) libssh2_channel_free (ch);
        [lock unlock];
        return -1;
    }
    libssh2_session_set_blocking (S, 0);
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:secs];
    char buf[16384];
    BOOL stopped = NO;
    for (;;) {
        BOOL any = NO;
        int stream;
        for (stream = 0; stream < 2; stream++) {
            ssize_t n;
            while ((n = libssh2_channel_read_ex (ch, stream, buf, sizeof buf)) > 0) {
                any = YES;
                if ([output length] < maxBytes) [output appendBytes:buf length:MIN ((size_t) n, maxBytes - [output length])];
            }
        }
        if (libssh2_channel_eof (ch)) break;
        if (cancelled || [deadline timeIntervalSinceNow] < 0) {
            *timedOut = !cancelled;
            stopped = YES;
            libssh2_channel_signal_ex (ch, "TERM", 4);
            break;
        }
        if (!any) waitSocket (sock, session, 0.1);
    }
    libssh2_session_set_blocking (S, 1);
    libssh2_channel_close (ch);
    int status = stopped ? -1 : libssh2_channel_get_exit_status (ch);
    libssh2_channel_free (ch);
    [lock unlock];
    return status;
}
@end

/* --- the pool --- */

@implementation PCSSHPool

+ (void)initialize { if (self == [PCSSHPool class]) libssh2_init (0); }

+ (PCSSHPool *)sharedPool {
    static PCSSHPool *p = nil;
    if (p == nil) p = [[PCSSHPool alloc] init];
    return p;
}

- (id)init {
    if ((self = [super init])) {
        connections = [[NSMutableDictionary alloc] init];
        passphrases = [[NSMutableDictionary alloc] init];
        lock = [[NSLock alloc] init];
    }
    return self;
}

- (void)setKnownHostsFile:(NSString *)p { if (p != knownHostsFile) { [knownHostsFile release]; knownHostsFile = [p copy]; } }
- (NSString *)knownHostsFile { return knownHostsFile; }
- (void)setPrompter:(id <PCSSHPrompter>)p { prompter = p; }
- (id)prompter { return prompter; }
- (NSString *)passphraseFor:(NSString *)k { return [passphrases objectForKey:k]; }
- (void)rememberPassphrase:(NSString *)p for:(NSString *)k { [passphrases setObject:p forKey:k]; }

- (PCSSHConnection *)connectionTo:(NSString *)spec error:(NSString **)err {
    [lock lock];
    PCSSHConnection *c = [[[connections objectForKey:spec] retain] autorelease];
    [lock unlock];
    if (c != nil && [c isAlive]) return c;
    c = [[[PCSSHConnection alloc] initWithTarget:[PCSSHTarget targetWithSpec:spec]] autorelease];
    NSString *e = nil;
    if (![c connect:self error:&e]) { if (err) *err = e; return nil; }
    [lock lock];
    [connections setObject:c forKey:spec];
    [lock unlock];
    return c;
}

- (void)closeAll {
    [lock lock];
    [[connections allValues] makeObjectsPerformSelector:@selector(close)];
    [connections removeAllObjects];
    [lock unlock];
}

- (void)forgetHostKey:(NSString *)spec {
    if (knownHostsFile == nil) return;
    PCSSHTarget *t = [PCSSHTarget targetWithSpec:spec];
    NSString *entry = [t port] == 22 ? [t host] : [NSString stringWithFormat:@"[%@]:%d", [t host], [t port]];
    NSString *all = [NSString stringWithContentsOfFile:knownHostsFile encoding:NSUTF8StringEncoding error:NULL];
    NSMutableArray *keep = [NSMutableArray array];
    NSEnumerator *e = [[all componentsSeparatedByString:@"\n"] objectEnumerator];
    NSString *l;
    while ((l = [e nextObject])) if ([l length] && ![[[l componentsSeparatedByString:@" "] objectAtIndex:0] isEqual:entry]) [keep addObject:l];
    [[[keep componentsJoinedByString:@"\n"] stringByAppendingString:[keep count] ? @"\n" : @""] writeToFile:knownHostsFile atomically:YES encoding:NSUTF8StringEncoding error:NULL];
}
@end
