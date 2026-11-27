/* PCFolderUI: shared folders in the main window (a category of PCMainWindow).
 *
 *   - the Folders pull-down in the bottom bar: this chat's folders and what each
 *     allows; Share a Folder..., Stop Sharing >, Shared Folders...
 *   - sharing a folder for the first time asks first (a sheet): Claude may change
 *     files (on by default), shell commands: ask each time (default) / always / never
 *   - a shell command in an "ask" folder: a sheet with the command, Run / Don't Run,
 *     and "Always allow commands in <folder>"; a Growl notice when ppcCode is behind
 *   - before each message the chat's folders are refreshed from the shared settings,
 *     so changes made later (Shared Folders window) reach Claude with that message. */
#import "PCMainWindow.h"
#import "PCToolSession.h"

@interface PCMainWindow (Folders)
- (void)buildFolderControls;                 /* the bottom-bar pull-down (setup) */
- (void)updateFoldersMenu;
- (void)refreshFoldersBeforeSending:(PCConversation *)c;
- (void)shareFolder:(id)sender;              /* open panel, then share */
- (void)shareFolderPaths:(NSArray *)paths;   /* ask (if new) and add to this chat */
- (void)stopSharingFolder:(id)sender;        /* menu item: representedObject = path */
- (void)shareRemoteFolder:(id)sender;        /* a folder on another machine (PCRemotePicker) */
/* share a folder (local path or ssh:// address): asked the first time, on `w`; then
 * [target action:path] (also when it was shared already) */
- (void)askToShare:(NSString *)path system:(NSString *)system onWindow:(NSWindow *)w then:(id)target action:(SEL)action;
- (void)showSharedFolders:(id)sender;
/* PCChatSession delegate */
- (void)session:(PCChatSession *)s needsApproval:(PCToolCall *)c;
- (void)session:(PCChatSession *)s stoppedAsking:(PCToolCall *)c;
@end
