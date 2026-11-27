/* PCFoldersWindow: Shared Folders. Every folder the user has shared with Claude,
 * with what Claude may do in it: change files (checkbox) and shell commands (Ask me
 * each time / Always allow / Don't allow). Changes save at once and apply to the
 * next tool call; each chat using the folder tells Claude with its next message.
 * Stop Sharing removes a folder everywhere. */
#import <Cocoa/Cocoa.h>
#import "PCLibrary.h"

@interface PCFoldersWindow : NSWindowController {
    PCLibrary *library;
    id owner;                    /* the main window: -shareFolder:, -foldersChanged */
    NSTableView *table;
    NSButton *removeButton;
    NSTextField *empty;
}
- (id)initWithLibrary:(PCLibrary *)l owner:(id)o;
- (void)refresh;
/* uitest */
- (int)rowCount;
- (NSString *)pathAtRow:(int)r;
- (void)setWrite:(BOOL)w row:(int)r;
- (void)setCommands:(PCCommandsMode)c row:(int)r;
- (void)stopSharingRow:(int)r;
@end
