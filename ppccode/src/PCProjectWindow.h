/* PCProjectWindow: edit a project: name, instructions, files, folders (shared folders,
 * here or on other machines, that every chat in the project gets). */
#import <Cocoa/Cocoa.h>
#import "PCLibrary.h"
#import "PCProject.h"

@interface PCProjectWindow : NSWindowController {
    PCLibrary *library;
    PCProject *project;
    id owner;            /* the main window: -projectsChanged */
    NSTextField *name, *info;
    NSTextView *instructions;
    NSTableView *table;
    NSTableView *folderTable;
    id remotePicker;             /* PCRemotePicker */
    NSMutableArray *uploading;   /* PCPending */
    NSButton *createButton, *cancelButton, *deleteButton, *doneButton;
    BOOL isDraft;                /* a new project, not in the library until Create Project */
    BOOL closing;
}
- (id)initWithLibrary:(PCLibrary *)l owner:(id)o;
- (void)editProject:(PCProject *)p;
- (void)newProjectNamed:(NSString *)n;   /* a draft: Cancel / Create Project */
- (BOOL)isDraft;
- (NSSet *)draftFileIDs;
- (void)create:(id)sender;
- (void)cancel:(id)sender;
- (void)done:(id)sender;
- (PCProject *)project;
- (void)addPaths:(NSArray *)paths;
- (void)save;
- (void)addProjectFolder:(NSString *)path;   /* (after it's been shared) */
- (void)addFolderPaths:(NSArray *)paths;     /* local folders: asked to share, then added */
- (NSTableView *)folderTableT;
- (void)removeFolderAtRow:(int)r;
@end
