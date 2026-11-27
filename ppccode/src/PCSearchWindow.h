/* PCSearchWindow: Search Chats. A wide search field over a list of chats
 * (all of them, newest first, until you type); results are the projects and
 * chats that match anywhere (titles, what was said, attachments, a project's
 * instructions and files), each with a line showing where. Return or a
 * double-click opens the chat in the main window with the match highlighted;
 * Esc clears the field, then closes the window. */
#import <Cocoa/Cocoa.h>
#import "PCConversation.h"
#import "PCProject.h"

@protocol PCSearchSource
/* matching projects (PCProject), then chats (PCConversation), newest first; q nil/empty: every chat */
- (NSArray *)chatsMatching:(NSString *)q;
- (NSString *)snippetFor:(id)item query:(NSString *)q;   /* where it matched; nil: the title/name */
- (NSString *)projectNameOf:(PCConversation *)c;        /* nil: none */
- (void)openSearchResult:(id)item query:(NSString *)q;
@end

@interface PCSearchWindow : NSWindowController {
    id <PCSearchSource> source;
    NSSearchField *field;
    NSTableView *table;
    NSTextField *empty;
    NSArray *results;
    NSString *query;
}
- (id)initWithSource:(id <PCSearchSource>)s;
- (void)showSearch;          /* show, focus the field, refresh the results */
- (void)refresh;
@end
