/* PCClientTools: Claude's built-in client tools, run on this Mac inside the folders
 * the user granted (PCFolderAccess).
 *
 *   str_replace_based_edit_tool (text_editor_20250728): view (a file with line
 *       numbers, or a folder's contents two levels deep), create, str_replace, insert
 *   bash (bash_20250124): a command in /bin/bash, in the folder (the working folder
 *       carries over between commands, as in a shell session); restart resets it
 *
 * Every path Claude sends is resolved (PCResolvePath: symlinks, "..") and must lie in
 * a granted folder: reading needs a grant, changing a file needs one with write,
 * a command needs one whose commands aren't Never (Ask: the caller asks the user
 * first; see PCToolSession). Files are read as UTF-8 (else Mac Roman), and written
 * back in the same encoding and line endings (CR, CRLF or LF). Before a file is
 * changed or replaced, a copy goes to backupDir (when set). Commands get a time
 * limit (the whole process group is killed) and their output is capped.
 *
 * Folders on other machines (PCSSH, PCSSHPool's shared pool): files over SFTP, commands
 * through the user's shell there; Claude writes those paths "<machine>:/path". A remote
 * path is resolved on its machine before it's used, so a link can't lead out of the
 * folder either. The shell lives on the machine of the first folder that allows
 * commands. Backups of remote files go to backupDir too.
 *
 * Tool definitions go to Claude in a message when folders are granted (see
 * PCConversation -setFolders:); nothing here talks to the API. */
#import <Foundation/Foundation.h>
#import "PCFolderAccess.h"
#import "PCSSH.h"

#define PC_TOOL_EDITOR @"str_replace_based_edit_tool"
#define PC_TOOL_BASH   @"bash"

/* The tool definitions, as they go into a tool_addition (by value). */
NSDictionary *PCEditorToolDefinition (void);
NSDictionary *PCBashToolDefinition (void);

/* The shell commands run in: MacPorts' bash (/opt/local/bin/bash) when it's installed,
 * else /bin/bash (3.2 on Leopard, 2.05b on Tiger). When /opt/local/bin exists it goes
 * first on the PATH, so MacPorts' newer tools win over the system's. */
NSString *PCShellPath (void);
/* For telling Claude: "GNU bash 3.2.17 (/bin/bash); the system's command-line tools
 * (old BSD versions without GNU options)" or "... MacPorts tools in /opt/local/bin
 * come first on the PATH". Worked out once. */
NSString *PCShellDescription (void);

/* A stored tool_use block in a line, for showing a chat: "Read proj/README.md",
 * "Edited src/a.m", "Wrote notes.txt", "Ran: make", "Restarted the shell". */
NSString *PCToolUseSummary (NSDictionary *toolUse);

/* One tool call: what Claude asked, what it needs, how it went. */
@interface PCToolCall : NSObject {
@public   /* filled in by PCClientTools */
    NSDictionary *use;          /* the tool_use block */
    NSString *path;             /* resolved path (editor), or the working folder (bash) */
    PCFolderGrant *grant;       /* the grant it falls under */
    NSString *summary;          /* "Read notes.txt", "Edited src/a.m", "Run: make" */
    BOOL needsApproval;         /* a command in an Ask folder (or outside any folder) */
    BOOL writes;
    NSString *result;
    BOOL isError, done;
}
- (NSDictionary *)use;
- (NSString *)toolUseID;
- (NSString *)name;
- (NSDictionary *)input;
- (NSString *)path;
- (PCFolderGrant *)grant;
- (NSString *)summary;
- (NSString *)command;          /* bash: the command line, else nil */
- (BOOL)needsApproval;
- (BOOL)writes;
- (NSString *)result;
- (BOOL)isError;
- (BOOL)isDone;
- (void)setResult:(NSString *)r error:(BOOL)e;
/* The tool_result block for the API. */
- (NSDictionary *)resultBlock;
@end

@interface PCClientTools : NSObject {
    PCFolderAccess *access;
    NSArray *folders;           /* paths this conversation may use (resolved) */
    NSString *backupDir, *cwd;
    double timeout;
    unsigned maxOutput;
    volatile int killPID;       /* the command's process group, while one runs */
    volatile BOOL cancelled;
    PCSSHConnection *runningConn;   /* a remote command running */
}
/* folders: the conversation's folders (each must also be granted in access). */
- (id)initWithAccess:(PCFolderAccess *)a folders:(NSArray *)paths;
- (void)setBackupDir:(NSString *)d;
- (void)setTimeout:(double)secs;           /* commands; default 120 s */
- (void)setMaxOutput:(unsigned)chars;      /* default 30000 */
- (NSString *)workingFolder;               /* bash's current folder */
- (NSArray *)folders;
/* Check a tool_use: an error result is set on the call when it can't run at all
 * (unknown tool, bad input, outside the folders, not allowed). Main thread. */
- (PCToolCall *)prepare:(NSDictionary *)toolUse;
/* Run a prepared call (blocks; any thread). Sets its result. */
- (void)run:(PCToolCall *)call;
/* Stop a running command (kills its process group). Any thread. */
- (void)cancel;
@end
