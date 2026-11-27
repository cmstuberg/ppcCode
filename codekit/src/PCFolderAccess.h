/* PCFolderAccess: the folders the user has let Claude work in, and how.
 *
 * Each grant is a folder (stored resolved: absolute, symlinks followed) with:
 *   write     YES: Claude may create and edit files in it (the default), NO: read only
 *   commands  shell commands run in it: PCCommandsAsk (the user approves each one; the
 *             default), PCCommandsAlways, PCCommandsNever
 * Grants live in one plist that every program using the kit can share (the app and
 * a command-line tool), and can be changed at any time; changes apply to the next
 * tool call. Reading is always allowed inside a granted folder.
 *
 * A folder on another machine (PCSSH) is a grant too: its path is "ssh://<target>/<path>"
 * (resolved on that machine when it was shared), plus `system` (what the machine is).
 *
 * PCResolvePath() is the one place paths from Claude are made safe: absolute (a
 * relative path is taken relative to `base`), "." and ".." removed, symlinks
 * followed for every part that exists. -grantContaining: then answers whether
 * the result lies inside a granted folder. */
#import <Foundation/Foundation.h>

typedef enum { PCCommandsNever = 0, PCCommandsAsk = 1, PCCommandsAlways = 2 } PCCommandsMode;

@interface PCFolderGrant : NSObject {
    NSString *path;
    BOOL write;
    int commands;
    NSDate *granted;
    NSString *system;            /* remote folders: "macOS 15.1 (Darwin 24.1.0 arm64), GNU bash 3.2" */
}
+ (PCFolderGrant *)grantWithPath:(NSString *)p write:(BOOL)w commands:(PCCommandsMode)c;
- (NSString *)path;              /* resolved */
- (NSString *)name;              /* last path component */
- (BOOL)canWrite;                - (void)setCanWrite:(BOOL)b;
- (PCCommandsMode)commands;      - (void)setCommands:(PCCommandsMode)c;
- (NSDate *)granted;
- (BOOL)isRemote;
- (NSString *)remoteSpec;        /* "mini", or nil */
- (NSString *)remotePath;        /* the path on that machine, or nil */
- (NSString *)displayPath;       /* "mini:/Users/x/site" or the local path */
- (NSString *)system;            - (void)setSystem:(NSString *)s;
- (BOOL)contains:(NSString *)resolvedPath;   /* the folder itself or anything in it */
/* For telling Claude (and comparing what it was told): {path, write, commands}. */
- (NSDictionary *)state;
- (NSDictionary *)plist;
+ (PCFolderGrant *)grantWithPlist:(NSDictionary *)p;
@end

@interface PCFolderAccess : NSObject {
    NSString *file;
    NSMutableArray *grants;
}
/* Loads `file` if it exists; -save writes it (mode 600). nil file: in memory only. */
- (id)initWithFile:(NSString *)plistPath;
- (NSArray *)grants;
- (PCFolderGrant *)grantForFolder:(NSString *)path;       /* the grant for exactly this folder */
- (PCFolderGrant *)grantContaining:(NSString *)resolvedPath;   /* innermost grant holding it */
/* Grant (or re-grant, replacing the old settings) a folder; nil if it isn't a folder. */
- (PCFolderGrant *)grantFolder:(NSString *)path write:(BOOL)w commands:(PCCommandsMode)c;
/* a folder on another machine, already resolved there: "ssh://<target>/<path>" */
- (PCFolderGrant *)grantRemoteFolder:(NSString *)url write:(BOOL)w commands:(PCCommandsMode)c system:(NSString *)system;
- (void)revokeFolder:(NSString *)path;
- (BOOL)save;
/* Re-read the file (another program may have changed it). */
- (void)reload;
@end

/* path made absolute (relative to base), standardized, symlinks resolved where they exist.
 * An "ssh://" address is only standardized ("." and ".." removed): its links are resolved
 * on its machine, when it's used (PCClientTools). */
NSString *PCResolvePath (NSString *path, NSString *base);
/* "Ask", "Always", "Never" */
NSString *PCCommandsName (PCCommandsMode c);
