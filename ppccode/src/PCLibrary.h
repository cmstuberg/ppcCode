/* PCLibrary: the conversations on disk, the uploaded-files index, and where things go.
 *
 *   <support>/Conversations/<id>.plist   one per conversation
 *   <support>/Conversations/<id>.lock     "pid\nprogram" while a program is replying in it
 *                                        (the app and the ppccode tool share the library)
 *   <support>/files.plist                PCFileStore (uploads by SHA-256)
 *   <caches>/prepared/                   converted attachments waiting to upload
 *   <support>/SearchText/<sha256>.txt    an attachment's text, saved when it was attached
 *                                        (the Files API can't give uploads back)
 *   <support>/Folders.plist              folders shared with Claude (PCFolderAccess)
 *   <support>/Backups/                   files as they were before Claude changed them
 * support = $PPCCODE_SUPPORT_DIR or ~/Library/Application Support/ppcCode;
 * caches  = $PPCCODE_CACHE_DIR or ~/Library/Caches/ppcCode. */
#import <Foundation/Foundation.h>
#import "PCConversation.h"
#import "PCFiles.h"
#import "PCProject.h"
#import "PCFolderAccess.h"

@interface PCLibrary : NSObject {
    NSString *support, *caches;
    NSMutableArray *conversations;   /* newest first */
    PCFileStore *files;
    NSMutableArray *projects;
    PCFolderAccess *folderAccess;
    NSMutableDictionary *mtimes;     /* conversation id -> its file's date when we last read/wrote it */
}
- (id)init;
- (NSArray *)conversations;
- (PCConversation *)conversationWithID:(NSString *)ident;
- (PCConversation *)newConversation;   /* not saved until it has a message */
- (PCConversation *)newConversationInProject:(PCProject *)p;   /* p nil = no project */
/* projects (<support>/projects.plist) */
- (NSArray *)projects;
- (PCProject *)projectWithID:(NSString *)ident;
- (PCProject *)projectOf:(PCConversation *)c;   /* nil: none, or deleted */
- (void)addProject:(PCProject *)p;
- (void)removeProject:(PCProject *)p;         /* its chats stay, without a project */
- (BOOL)saveProjects;
/* sum of every saved reply's cost (list prices) */
- (double)totalCost;
- (BOOL)save:(PCConversation *)c;      /* also moves it to the top */
- (void)remove:(PCConversation *)c;    /* + deletes uploads nothing uses any more (background) */
- (PCFileStore *)files;
- (NSString *)preparedDir;
- (NSString *)searchTextDir;
/* For search: an uploaded file's name and (if it was saved) its text, by file_id. */
- (NSString *)fileNameForID:(NSString *)fid;
- (NSString *)fileTextForID:(NSString *)fid;
- (NSString *)supportDir;
/* Chats another program (the ppccode tool, or the app) saved since we last looked:
 * changed ones are updated in place (except those in `skip`, e.g. replying), new ones
 * added. Returns the ones that changed or arrived. */
- (NSArray *)refreshFromDiskSkipping:(NSSet *)skipIDs;
/* "In use": while a program replies in a chat it holds its lock; others don't send. */
- (void)claim:(PCConversation *)c by:(NSString *)program;
- (void)unclaim:(PCConversation *)c;
- (NSString *)claimantOf:(PCConversation *)c;   /* another live program holding it, or nil */
/* the newest chat sharing this folder (resolved path), or nil */
- (PCConversation *)latestChatInFolder:(NSString *)path;
- (PCFolderAccess *)folderAccess;
- (NSString *)backupsDir;
/* A chat's folders, its project's included. A chat remembers which folders its project
 * gave it (extra "projectFolders"): those come and go with the project; folders shared
 * in the chat itself stay. -applyProjectFolders: sets the chat's folders that way (from
 * the current settings), before each message (the app and the ppccode tool). */
- (NSArray *)folderPathsFor:(PCConversation *)c;
- (NSArray *)projectFolderPathsFor:(PCConversation *)c;
- (void)applyProjectFolders:(PCConversation *)c;
/* the current settings of a chat's folders (revoked ones left out), to tell Claude */
- (NSArray *)folderStatesFor:(NSArray *)paths;
/* file_ids any saved conversation uses (+ extra) */
- (NSSet *)fileIDsInUseWith:(NSSet *)extra;
/* Delete unused uploads on a worker thread; then posts PCLibraryCleanedNotification. */
- (void)cleanUpFilesKeeping:(NSSet *)extra;
@end

extern NSString *PCLibraryCleanedNotification;   /* userInfo: deleted (array of ids) */
