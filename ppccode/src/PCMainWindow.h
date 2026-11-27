/* PCMainWindow: the chat window: conversations on the left, the chat (a WebView,
 * JavaScript off, remote loads blocked) on the right, attachments + input below. */
#import <Cocoa/Cocoa.h>
#import <WebKit/WebKit.h>
#import "PCLibrary.h"
#import "PCProject.h"
#import "PCChatSession.h"
#import "PCPending.h"
#import "PCSearchWindow.h"
#import "PCNotifier.h"
@class PCProjectWindow;

@interface PCMainWindow : NSWindowController <PCSearchSource> {
    PCLibrary *library;
    NSMutableDictionary *sessions;       /* conversation id -> PCChatSession */
    PCChatSession *current;
    NSSplitView *split;
    float listWidth;                     /* the chat list width the user chose */
    BOOL windowResizing;
    NSOutlineView *table;                /* projects with their chats, then the other chats */
    WebView *web;
    BOOL pageReady, renderQueued, liveQueued;
    NSTextField *header, *statusLine;
    NSTextView *input;
    NSButton *sendButton, *attachButton;
    NSView *strip;                       /* attachment buttons */
    NSMutableArray *pending;             /* PCPending for the next message */
    NSMutableDictionary *codes;          /* copy links -> code texts */
    double lastLive;
    int liveRenders;                     /* uitest: live updates drawn */
    id keyPrompt;                        /* the app controller: -askForKeyThen: */
    NSPopUpButton *modelPop, *effortPop;
    NSButton *thinkBox, *webBox;
    NSView *leftPane;                    /* the sidebar (out of the split while hidden) */
    NSButton *sidebarButton;
    BOOL togglingSidebar;
    NSView *bottomBar;                   /* sidebar button, chat settings, status */
    NSButton *navButtons[3];             /* New Chat, Search, New Project */
    id searchWindow;                     /* PCSearchWindow */
    NSString *query;                     /* the last search opened: highlight, Find Next */
    NSMutableArray *topItems;            /* projects, the Chats header, chats without a project */
    NSMutableDictionary *children;       /* project id -> its chats shown */
    NSMutableSet *collapsed;             /* ids of projects closed in the list */
    NSMutableDictionary *searchCache;    /* chat id -> (message count, last message, (text, files)) */
    BOOL selecting, reloading, collapsing;
    BOOL chatOnly;                       /* a chat in a window of its own (no sidebar) */
    id highlighted;                      /* a project the user selected in the list (not retained) */
    NSWindow *renameSheet;
    NSTextField *renameField;
    PCConversation *renaming;
    PCProjectWindow *projectWindow;
    NSWindow *instrSheet;
    NSTextView *instrText;
    NSTextField *instrNote;
    PCNotifier *notifier;                /* Growl notices (optional) */
    /* shared folders (PCFolderUI) */
    NSPopUpButton *foldersPop;
    NSWindow *shareSheet;
    NSTextField *shareTitle, *sharePath;
    NSButton *shareWrite;
    NSPopUpButton *shareCommands;
    NSMutableArray *shareQueue;          /* folders waiting to be asked about */
    NSWindow *approvalSheet;
    NSTextField *approvalWhere;
    NSTextView *approvalText;
    NSButton *approvalAlways;
    NSMutableArray *approvals;           /* (session, call) waiting for the user */
    id foldersWindow;                    /* PCFoldersWindow */
    id remotePicker;                     /* PCRemotePicker */
}
- (id)initWithLibrary:(PCLibrary *)lib;
/* a window with just this chat (no sidebar); the chat must not be shown elsewhere */
- (id)initWithLibrary:(PCLibrary *)lib chat:(PCConversation *)c;
- (BOOL)isChatWindow;
/* the window showing c (a chat window or the main one), nil: none */
+ (PCMainWindow *)windowShowingChat:(PCConversation *)c;
- (void)openChatInNewWindow:(PCConversation *)c;
- (void)refreshFromDisk;      /* chats the ppccode tool changed (on becoming active) */
- (void)renameChat:(PCConversation *)c;      /* asks for the new title */
- (void)renameCurrentChat:(id)sender;
- (BOOL)isPinned:(id)item;                   /* a chat or a project */
- (void)setPinned:(BOOL)pin item:(id)item;
- (void)setKeyPrompt:(id)p;
- (void)newChat:(id)sender;
- (void)deleteChat:(id)sender;
- (void)send:(id)sender;
- (void)stop:(id)sender;
- (void)attach:(id)sender;
- (void)regenerate:(id)sender;
- (void)editLast:(id)sender;
- (void)retry:(id)sender;
- (void)addAttachmentPaths:(NSArray *)paths;
- (void)showConversation:(PCConversation *)c;
- (PCChatSession *)currentSession;
- (BOOL)anyBusy;
- (void)projectsChanged;
- (void)newProject:(id)sender;
- (void)editProject:(id)sender;
- (void)chatInstructions:(id)sender;
- (void)projectCreated:(PCProject *)p;
- (BOOL)moveChat:(PCConversation *)c toProject:(PCProject *)p;   /* p nil: out of its project */
- (BOOL)sidebarHidden;
- (void)setSidebarHidden:(BOOL)h;
- (void)toggleSidebar:(id)sender;
- (void)focusSearch:(id)sender;
- (void)findNext:(id)sender;
- (void)findPrevious:(id)sender;
@end

/* the sidebar's drawn icons (0 new chat, 1 search, 2 folder) */
NSImage *PCNavImage (int kind);

/* Return sends; Shift- or Option-Return types a new line. */
BOOL PCReturnSends (unsigned int modifierFlags);
