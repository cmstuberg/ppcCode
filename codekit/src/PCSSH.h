/* PCSSH: folders on other machines, over SSH (libssh2 on our OpenSSL 3).
 *
 * A remote folder is named "ssh://<target>/<absolute path>", where <target> is a host
 * alias from ~/.ssh/config ("mini") or user@host[:port]. Claude sees it as
 * "<target>:<path>" (scp style).
 *
 * PCSSHTarget reads ~/.ssh/config like ssh does (Host patterns with * and ?, HostName,
 * User, Port, IdentityFile; first value wins). PCSSHConnection is one logged-in session:
 *   - the host key is checked against ~/.ssh/known_hosts and our own known-hosts file;
 *     a host we haven't seen is shown to the prompter (key type + SHA-256 fingerprint)
 *     and saved only if accepted; a key that CHANGED is refused, no questions;
 *   - login: ssh-agent (SSH_AUTH_SOCK), then IdentityFile / ~/.ssh/id_ed25519, id_ecdsa,
 *     id_rsa (asking the prompter for a passphrase when a key needs one), then a password
 *     (password or keyboard-interactive);
 *   - SFTP for files; an exec channel for commands (a time limit, cancel: a TERM signal,
 *     then the channel is closed).
 * A connection serializes its own use (a lock), so any thread may call it. PCSSHPool
 * keeps one per target and reconnects one that dropped. */
#import <Foundation/Foundation.h>

/* Questions while connecting; called on whatever thread is connecting, and blocks
 * until answered. */
@protocol PCSSHPrompter
/* A host not seen before: trust it? */
- (BOOL)sshTrustHost:(NSString *)host keyType:(NSString *)type fingerprint:(NSString *)fingerprint;
/* A key's passphrase or the account's password; nil = cancel. */
- (NSString *)sshSecret:(NSString *)prompt forHost:(NSString *)host;
@end

@interface PCSSHTarget : NSObject {
    NSString *spec, *host, *user;
    int port;
    NSArray *identityFiles;
}
+ (PCSSHTarget *)targetWithSpec:(NSString *)spec;   /* "mini", "me@host", "host:2222" */
+ (NSArray *)configuredHosts;   /* the Host names in ~/.ssh/config (no patterns) */
- (NSString *)spec;     /* as given */
- (NSString *)host;     /* HostName */
- (NSString *)user;
- (int)port;
- (NSArray *)identityFiles;
@end

@interface PCSSHConnection : NSObject {
    PCSSHTarget *target;
    int sock;
    void *session, *sftp;   /* LIBSSH2_SESSION *, LIBSSH2_SFTP * */
    NSString *system, *fingerprint;
    NSRecursiveLock *lock;
    volatile BOOL cancelled;
}
- (PCSSHTarget *)target;
- (BOOL)isAlive;
/* "macOS 15.1 (Darwin 24.1.0, arm64), GNU bash 3.2.57" (asked once when connecting) */
- (NSString *)system;
- (NSString *)fingerprint;   /* SHA256:... */
/* --- files (absolute remote paths) --- */
/* {isDir, size, mode (NSNumber), isLink} or nil if it doesn't exist */
- (NSDictionary *)stat:(NSString *)path;
- (NSString *)realpath:(NSString *)path;                 /* nil: doesn't exist */
/* "." and ".." removed, symlinks resolved for the part that exists (like PCResolvePath) */
- (NSString *)resolve:(NSString *)path;
- (NSArray *)list:(NSString *)dir;                       /* [{name, isDir}] sorted; nil on error */
- (NSData *)readFile:(NSString *)path max:(unsigned long long)max error:(NSString **)err;
/* writes via a temporary file + rename; keeps the old mode; makes missing folders */
- (BOOL)writeFile:(NSString *)path data:(NSData *)d error:(NSString **)err;
/* --- commands --- */
/* runs `command` through the remote user's shell; output = stdout + stderr (capped at
 * maxBytes); -> exit status, or -1 if it was stopped (timedOut tells which) */
- (int)run:(NSString *)command output:(NSMutableData *)output maxBytes:(unsigned)maxBytes
   timeout:(double)secs timedOut:(BOOL *)timedOut error:(NSString **)err;
- (void)cancel;   /* stop what run: is doing (any thread) */
- (void)close;
@end

@interface PCSSHPool : NSObject {
    NSMutableDictionary *connections;
    NSString *knownHostsFile;
    id prompter;
    NSLock *lock;
    NSMutableDictionary *passphrases;   /* key file -> passphrase, for this run */
}
+ (PCSSHPool *)sharedPool;
- (void)setKnownHostsFile:(NSString *)path;   /* ours (the user's ~/.ssh/known_hosts is read too) */
- (void)setPrompter:(id <PCSSHPrompter>)p;
- (id)prompter;
/* the logged-in connection for a target (connecting if needed), or nil + *err */
- (PCSSHConnection *)connectionTo:(NSString *)spec error:(NSString **)err;
- (void)closeAll;
/* forget what we saved about a host's key (after it really changed) */
- (void)forgetHostKey:(NSString *)spec;
@end

/* "ssh://mini/Users/x" -> spec "mini" + path "/Users/x"; NO if it isn't one */
BOOL PCSplitRemote (NSString *url, NSString **spec, NSString **path);
NSString *PCRemoteURL (NSString *spec, NSString *path);
/* "mini:/Users/x" (what Claude sees) */
NSString *PCRemoteDisplay (NSString *url);
/* a POSIX shell word for s ('...' with ' escaped) */
NSString *PCShellQuote (NSString *s);
