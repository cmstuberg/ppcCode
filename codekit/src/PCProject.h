/* PCProject: a group of conversations sharing instructions and reference files.
 *
 * A new conversation in a project starts with the project's instructions
 * (after the global ones) as its system prompt and the project's files placed
 * before the text of its first message. Both are fixed once that message is
 * sent (preserved thinking), so files added to the project later reach new
 * conversations; an existing one can still get them as ordinary attachments.
 * Folders (shared folders' paths, local or ssh://) reach every chat in the project:
 * see the app's -[PCLibrary applyProjectFolders:]. */
#import <Foundation/Foundation.h>
#import "PCConversation.h"

@interface PCProject : NSObject {
    NSString *ident, *name, *instructions;
    NSMutableArray *files;   /* file records (PCFiles) */
    NSMutableArray *folders; /* folder paths (PCFolderAccess grants) */
    NSDate *created;
}
- (id)initWithName:(NSString *)n;
- (NSString *)ident;
- (NSString *)name;          - (void)setName:(NSString *)n;
- (NSString *)instructions;  - (void)setInstructions:(NSString *)s;
- (NSArray *)files;
- (void)addFile:(NSDictionary *)record;            /* same file_id twice: once */
- (void)removeFileID:(NSString *)fid;
- (double)estimatedTokens;
- (NSArray *)folders;
- (void)addFolder:(NSString *)path;
- (void)removeFolder:(NSString *)path;
/* A conversation set up for this project (global = the app-wide custom instructions). */
- (PCConversation *)newConversationWithGlobalInstructions:(NSString *)global;
- (NSDictionary *)plist;
+ (PCProject *)projectWithPlist:(NSDictionary *)p;
@end

/* The system prompt from the global and project instructions. */
NSString *PCCombinedInstructions (NSString *global, NSString *project);
