#import "PCMainWindow.h"
#import "PCFolderUI.h"
#import "PCRender.h"
#import "PCSettings.h"
#import "PCModels.h"
#import "PCUI.h"
#import "PCProjectWindow.h"
#import "PCSearchWindow.h"

BOOL PCReturnSends (unsigned int flags) { return (flags & (NSShiftKeyMask | NSAlternateKeyMask)) == 0; }

#define LIVE_INTERVAL 0.15

/* The content view takes file drops for the whole window. */
/* The input box: dropped files become attachments, not their paths as text. */
@interface PCInputView : NSTextView { id dropTarget; }
- (void)setDropTarget:(id)t;
@end
@implementation PCInputView
- (void)setDropTarget:(id)t { dropTarget = t; }
static BOOL hasFiles (id <NSDraggingInfo> info) {
    return [[[info draggingPasteboard] types] containsObject:NSFilenamesPboardType];
}
- (NSDragOperation)draggingEntered:(id <NSDraggingInfo>)info {
    return hasFiles (info) ? NSDragOperationCopy : [super draggingEntered:info];
}
- (NSDragOperation)draggingUpdated:(id <NSDraggingInfo>)info {
    return hasFiles (info) ? NSDragOperationCopy : [super draggingUpdated:info];
}
- (BOOL)prepareForDragOperation:(id <NSDraggingInfo>)info { return hasFiles (info) ? YES : [super prepareForDragOperation:info]; }
- (BOOL)performDragOperation:(id <NSDraggingInfo>)info {
    if (!hasFiles (info)) return [super performDragOperation:info];
    NSArray *paths = [[info draggingPasteboard] propertyListForType:NSFilenamesPboardType];
    if ([paths count] == 0) return NO;
    [dropTarget addAttachmentPaths:paths];
    return YES;
}
- (void)concludeDragOperation:(id <NSDraggingInfo>)info { if (!hasFiles (info)) [super concludeDragOperation:info]; }
@end

@interface PCDropView : NSView { id target; }
- (void)setTarget:(id)t;
@end
@implementation PCDropView
- (void)setTarget:(id)t { target = t; }
- (NSDragOperation)draggingEntered:(id <NSDraggingInfo>)info {
    return [[[info draggingPasteboard] types] containsObject:NSFilenamesPboardType] ? NSDragOperationCopy : NSDragOperationNone;
}
- (BOOL)performDragOperation:(id <NSDraggingInfo>)info {
    NSArray *paths = [[info draggingPasteboard] propertyListForType:NSFilenamesPboardType];
    if ([paths count] == 0) return NO;
    [target addAttachmentPaths:paths];
    return YES;
}
@end

/* The chat list: a right-click asks the delegate for a menu for that row's item. */
@interface PCOutline : NSOutlineView
@end
@interface NSObject (PCOutlineMenu)
- (NSMenu *)menuForItem:(id)item;
@end
@implementation PCOutline
- (NSMenu *)menuForEvent:(NSEvent *)e {
    int row = [self rowAtPoint:[self convertPoint:[e locationInWindow] fromView:nil]];
    if (row < 0 || ![[self delegate] respondsToSelector:@selector(menuForItem:)]) return nil;
    return [[self delegate] menuForItem:[self itemAtRow:row]];
}
@end

/* rows that are not a project or a chat */
static NSString *const PCChatsHeader = @"Chats";
static NSString *const PCChatPboardType = @"io.github.cmstuberg.ppcCode.chat";
static NSString *const PCPinnedHeader = @"Pinned";
/* every window shares the chats' reply sessions: a chat is shown in one window at a
 * time, and a reply carries on when its chat moves to another window */
static NSMutableDictionary *allSessions = nil;
static NSMutableArray *chatWindows = nil;   /* open chat windows (retained) */
static PCMainWindow *mainWin = nil;         /* the window with the sidebar */
static PCNotifier *sharedNotifier = nil;
static NSString *const PCChatListChanged = @"PCChatListChanged";

/* the Hide/Show Sidebar button: a window outline with its left pane filled */
static NSImage *PCSidebarImage (void) {
    NSImage *im = [[[NSImage alloc] initWithSize:NSMakeSize (18, 14)] autorelease];
    [im lockFocus];
    [[NSColor colorWithCalibratedWhite:0.3 alpha:1] set];
    NSBezierPath *b = [NSBezierPath bezierPathWithRect:NSMakeRect (1.5, 1.5, 15, 11)];
    [b setLineWidth:1];
    [b stroke];
    NSRectFill (NSMakeRect (2, 2, 5, 10));
    [im unlockFocus];
    return im;
}

/* the sidebar rows' icons, drawn (no image files, no non-ASCII glyphs) */
NSImage *PCNavImage (int kind) {
    NSImage *im = [[[NSImage alloc] initWithSize:NSMakeSize (16, 16)] autorelease];
    [im lockFocus];
    [[NSColor colorWithCalibratedWhite:0.3 alpha:1] set];
    NSBezierPath *b = [NSBezierPath bezierPath];
    [b setLineWidth:1.5];
    if (kind == 0) {                       /* New Chat: a plus */
        [b moveToPoint:NSMakePoint (8, 2.5)]; [b lineToPoint:NSMakePoint (8, 13.5)];
        [b moveToPoint:NSMakePoint (2.5, 8)]; [b lineToPoint:NSMakePoint (13.5, 8)];
    } else if (kind == 1) {                /* Search: a magnifying glass */
        [b appendBezierPathWithOvalInRect:NSMakeRect (2.5, 5.5, 8, 8)];
        [b moveToPoint:NSMakePoint (9.2, 6.8)]; [b lineToPoint:NSMakePoint (13.5, 2.5)];
    } else {                               /* Projects: a folder */
        [b moveToPoint:NSMakePoint (1.75, 3)]; [b lineToPoint:NSMakePoint (14.25, 3)];
        [b lineToPoint:NSMakePoint (14.25, 11)]; [b lineToPoint:NSMakePoint (7.5, 11)];
        [b lineToPoint:NSMakePoint (6, 13)]; [b lineToPoint:NSMakePoint (1.75, 13)];
        [b closePath];
    }
    [b stroke];
    [im unlockFocus];
    return im;
}

@interface NSObject (PCProjectWindowActions)
- (void)deleteProject:(id)sender;
@end

@interface NSObject (PCKeyPrompt)
- (void)askForKeyThen:(SEL)sel target:(id)t;
@end

@interface PCMainWindow (Private)
- (void)clearPending;
- (void)reloadList;
- (PCProject *)contextProject;
- (void)updateHeader;
- (void)reselect;
- (PCProjectWindow *)projectWindow;
- (void)layoutPanes;
- (void)newChatInProject:(PCProject *)p;
- (void)highlightLater;
- (void)reallyDelete;
- (NSSet *)pendingFileIDs;
- (void)handleCommand:(NSString *)cmd;
- (void)renderAll;
- (void)renderLive;
- (void)updateControls;
- (void)rebuildStrip;
@end

@implementation PCMainWindow

- (NSButton *)button:(NSString *)title action:(SEL)a frame:(NSRect)f {
    NSButton *b = [[[NSButton alloc] initWithFrame:f] autorelease];
    [b setTitle:title];
    [b setBezelStyle:NSRoundedBezelStyle];
    [b setTarget:self];
    [b setAction:a];
    [[b cell] setControlSize:NSSmallControlSize];
    [b setFont:[NSFont systemFontOfSize:[NSFont smallSystemFontSize]]];
    return b;
}

- (NSTextField *)label:(NSRect)f size:(float)size {
    NSTextField *t = [[[NSTextField alloc] initWithFrame:f] autorelease];
    [t setBezeled:NO]; [t setDrawsBackground:NO]; [t setEditable:NO]; [t setSelectable:NO];
    [t setFont:[NSFont systemFontOfSize:size]];
    [[t cell] setLineBreakMode:NSLineBreakByTruncatingTail];
    return t;
}

/* Layout. The window is built at 900x640 and only then given its saved frame,
 * so every view starts from a consistent size and the autoresizing masks carry
 * it from there. The chat list keeps its width when the window resizes; the
 * divider can be dragged between ListMin and ListMax, and the chat side never
 * gets narrower than ChatMin (its settings row needs that much). */
#define PCListWidth 230.0f
#define PCListMin 190.0f
#define PCListMax 400.0f
#define PCChatMin 500.0f
#define PCMinContentW 720.0f
#define PCMinContentH 460.0f
#define PCMinHiddenW 640.0f      /* sidebar hidden: the bottom bar still fits */

- (id)initWithLibrary:(PCLibrary *)lib { return [self initWithLibrary:lib chat:nil]; }

- (id)initWithLibrary:(PCLibrary *)lib chat:(PCConversation *)only {
    const float W = 900, H = 640;
    NSWindow *w = [[[NSWindow alloc] initWithContentRect:NSMakeRect (100, 100, W, H)
        styleMask:NSTitledWindowMask | NSClosableWindowMask | NSMiniaturizableWindowMask | NSResizableWindowMask
        backing:NSBackingStoreBuffered defer:NO] autorelease];
    if (!(self = [super initWithWindow:w])) return nil;
    library = [lib retain];
    chatOnly = only != nil;
    if (allSessions == nil) allSessions = [[NSMutableDictionary alloc] init];
    sessions = [allSessions retain];
    pending = [[NSMutableArray alloc] init];
    codes = [[NSMutableDictionary alloc] init];
    [w setTitle:@"ppcCode"];
    [w setContentMinSize:NSMakeSize (PCMinContentW, PCMinContentH)];

    PCDropView *content = [[[PCDropView alloc] initWithFrame:NSMakeRect (0, 0, W, H)] autorelease];
    [content setTarget:self];
    [content registerForDraggedTypes:[NSArray arrayWithObject:NSFilenamesPboardType]];
    [content setAutoresizesSubviews:YES];
    [w setContentView:content];

    /* the bottom bar, the whole width: sidebar button, the chat's settings,
     * its status; the split (chat list | chat) above it */
    const float B = 32, SH = H - B;
    bottomBar = [[NSView alloc] initWithFrame:NSMakeRect (0, 0, W, B)];
    [bottomBar setAutoresizingMask:NSViewWidthSizable | NSViewMaxYMargin];
    [bottomBar setAutoresizesSubviews:YES];
    [content addSubview:bottomBar];
    NSBox *barRule = [[[NSBox alloc] initWithFrame:NSMakeRect (0, B - 1, W, 1)] autorelease];
    [barRule setBoxType:NSBoxSeparator];
    [barRule setAutoresizingMask:NSViewWidthSizable];
    [bottomBar addSubview:barRule];
    sidebarButton = [[[NSButton alloc] initWithFrame:NSMakeRect (8, 6, 24, 20)] autorelease];
    [sidebarButton setBordered:NO];
    [sidebarButton setImage:PCSidebarImage ()];
    [sidebarButton setImagePosition:NSImageOnly];
    [sidebarButton setTarget:self];
    [sidebarButton setAction:@selector(toggleSidebar:)];
    [sidebarButton setToolTip:@"Hide or show the sidebar (Option-Command-S)"];
    [sidebarButton setAutoresizingMask:NSViewMaxXMargin];
    [bottomBar addSubview:sidebarButton];
    modelPop = PCModelPopUp (bottomBar, NSMakeRect (40, 4, 150, 24), self, @selector(chatSettingChanged:));
    effortPop = PCEffortPopUp (bottomBar, NSMakeRect (194, 4, 130, 24), self, @selector(chatSettingChanged:));
    thinkBox = PCCheckbox (bottomBar, @"Thinking", NSMakeRect (334, 6, 82, 20), self, @selector(chatSettingChanged:));
    webBox = PCCheckbox (bottomBar, @"Web search", NSMakeRect (420, 6, 94, 20), self, @selector(chatSettingChanged:));
    NSView *hv[] = { modelPop, effortPop, thinkBox, webBox };
    int k;
    for (k = 0; k < 4; k++) {
        [hv[k] setAutoresizingMask:NSViewMaxXMargin];
        [[(NSControl *) hv[k] cell] setControlSize:NSSmallControlSize];
        [(NSControl *) hv[k] setFont:[NSFont systemFontOfSize:[NSFont smallSystemFontSize]]];
    }
    [modelPop setToolTip:@"The model for this chat (from your next message)"];
    [effortPop setToolTip:@"How hard Claude works on each reply (from your next message)"];
    [thinkBox setToolTip:@"Show summaries of Claude's thinking in this chat"];
    [webBox setToolTip:@"Let Claude search and read the web (about a cent per search). Fixed once the chat has started."];
    statusLine = [[self label:NSMakeRect (622, 9, W - 622 - 12, 16) size:11] retain];
    [statusLine setTextColor:[NSColor grayColor]];
    [statusLine setAlignment:NSRightTextAlignment];
    [statusLine setAutoresizingMask:NSViewWidthSizable];
    [bottomBar addSubview:statusLine];
    [self buildFolderControls];

    split = [[NSSplitView alloc] initWithFrame:NSMakeRect (0, B, W, SH)];
    [split setVertical:YES];
    [split setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    [split setDelegate:self];
    [content addSubview:split];
    float dt = [split dividerThickness];
    float L = [[NSUserDefaults standardUserDefaults] floatForKey:@"ListWidth"];
    if (L < PCListMin || L > PCListMax) L = PCListWidth;
    listWidth = L;
    float R = W - L - dt;

    /* left: New Chat, Search, New Project; then each project (opens to its chats),
     * then the chats without a project */
    NSView *left = [[[NSView alloc] initWithFrame:NSMakeRect (0, 0, L, SH)] autorelease];
    [left setAutoresizesSubviews:YES];
    NSString *navTitles[] = { @"New Chat", @"Search", @"New Project" };
    SEL navActions[] = { @selector(newChat:), @selector(focusSearch:), @selector(newProject:) };
    NSString *navTips[] = { @"Start a chat without a project (Command-N)", @"Search all chats (Command-F)", @"Start a new project (Shift-Command-N)" };
    for (k = 0; k < 3; k++) {
        NSButton *b = [[[NSButton alloc] initWithFrame:NSMakeRect (8, SH - 8 - 26 * (k + 1), L - 16, 24)] autorelease];
        [b setBordered:NO];
        [b setButtonType:NSMomentaryChangeButton];
        [b setImage:PCNavImage (k)];
        [b setImagePosition:NSImageLeft];
        [b setAlignment:NSLeftTextAlignment];
        [b setTitle:[@"  " stringByAppendingString:navTitles[k]]];
        [b setFont:[NSFont systemFontOfSize:13]];
        [b setTarget:self];
        [b setAction:navActions[k]];
        [b setToolTip:navTips[k]];
        [b setAutoresizingMask:NSViewMinYMargin | NSViewWidthSizable];
        [left addSubview:b];
        navButtons[k] = b;
    }
    float navBottom = SH - 8 - 26 * 3 - 6;
    NSBox *navRule = [[[NSBox alloc] initWithFrame:NSMakeRect (8, navBottom, L - 16, 1)] autorelease];
    [navRule setBoxType:NSBoxSeparator];
    [navRule setAutoresizingMask:NSViewMinYMargin | NSViewWidthSizable];
    [left addSubview:navRule];
    NSScrollView *ls = [[[NSScrollView alloc] initWithFrame:NSMakeRect (0, 0, L, navBottom - 4)] autorelease];
    [ls setHasVerticalScroller:YES];
    [ls setBorderType:NSNoBorder];
    [ls setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    table = [[PCOutline alloc] initWithFrame:[[ls contentView] bounds]];
    NSTableColumn *col = [[[NSTableColumn alloc] initWithIdentifier:@"title"] autorelease];
    [col setWidth:L - 4];
    [col setResizingMask:NSTableColumnAutoresizingMask];
    [[col dataCell] setWraps:YES];
    [[col dataCell] setLineBreakMode:NSLineBreakByTruncatingTail];
    [table addTableColumn:col];
    [table setOutlineTableColumn:col];
    [table setIndentationPerLevel:12];
    [table setAutoresizesOutlineColumn:NO];
    [table setHeaderView:nil];
    [table setRowHeight:34];
    [table setColumnAutoresizingStyle:NSTableViewUniformColumnAutoresizingStyle];
    [table setDataSource:self];
    [table setDelegate:self];
    [table setTarget:self];
    [table setDoubleAction:@selector(listDoubleClicked:)];
    [table setAction:@selector(listClicked:)];
    [table setUsesAlternatingRowBackgroundColors:NO];
    [table registerForDraggedTypes:[NSArray arrayWithObject:PCChatPboardType]];
    [table setDraggingSourceOperationMask:NSDragOperationMove forLocal:YES];
    [ls setDocumentView:table];
    [left addSubview:ls];
    leftPane = [left retain];

    /* right, top down: the chat title, a rule, the chat, attachments, input */
    NSView *right = [[[NSView alloc] initWithFrame:NSMakeRect (L + dt, 0, R, SH)] autorelease];
    [right setAutoresizesSubviews:YES];
    header = [[self label:NSMakeRect (14, SH - 27, R - 28, 18) size:13] retain];
    [header setFont:[NSFont boldSystemFontOfSize:13]];
    [header setAutoresizingMask:NSViewWidthSizable | NSViewMinYMargin];
    [right addSubview:header];
    float top = SH - 35;
    NSBox *rule = [[[NSBox alloc] initWithFrame:NSMakeRect (0, top, R, 1)] autorelease];
    [rule setBoxType:NSBoxSeparator];
    [rule setAutoresizingMask:NSViewWidthSizable | NSViewMinYMargin];
    [right addSubview:rule];

    web = [[WebView alloc] initWithFrame:NSMakeRect (0, 124, R, top - 124) frameName:nil groupName:nil];
    [web setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    WebPreferences *prefs = [[[WebPreferences alloc] initWithIdentifier:@"ppcCodeChat"] autorelease];
    [prefs setJavaScriptEnabled:NO];
    [prefs setJavaEnabled:NO];
    [prefs setPlugInsEnabled:NO];
    [prefs setAutosaves:NO];
    [web setPreferences:prefs];
    [web setFrameLoadDelegate:self];
    [web setPolicyDelegate:self];
    [web setResourceLoadDelegate:self];
    [web setUIDelegate:self];
    [web setMaintainsBackForwardList:NO];
    [right addSubview:web];
    [[web mainFrame] loadHTMLString:PCChatPageHTML () baseURL:nil];
    [web unregisterDraggedTypes];   /* drops go to the window (attachments) */

    strip = [[NSView alloc] initWithFrame:NSMakeRect (8, 94, R - 16, 26)];
    [strip setAutoresizingMask:NSViewWidthSizable | NSViewMaxYMargin];
    [right addSubview:strip];

    NSScrollView *is = [[[NSScrollView alloc] initWithFrame:NSMakeRect (10, 8, R - 10 - 112, 84)] autorelease];
    [is setHasVerticalScroller:YES];
    [is setBorderType:NSBezelBorder];
    [is setAutoresizingMask:NSViewWidthSizable | NSViewMaxYMargin];
    input = [[PCInputView alloc] initWithFrame:[[is contentView] bounds]];
    [(PCInputView *) input setDropTarget:self];
    [input setRichText:NO];
    [input setImportsGraphics:NO];
    [input setFont:[NSFont systemFontOfSize:13]];
    [input setDelegate:self];
    [input setAutoresizingMask:NSViewWidthSizable];
    [[input textContainer] setWidthTracksTextView:YES];
    [is setDocumentView:input];
    [right addSubview:is];

    sendButton = [[self button:@"Send" action:@selector(send:) frame:NSMakeRect (R - 102, 60, 92, 28)] retain];
    [sendButton setAutoresizingMask:NSViewMinXMargin | NSViewMaxYMargin];
    [sendButton setKeyEquivalent:@""];
    [right addSubview:sendButton];
    attachButton = [[self button:@"Attach..." action:@selector(attach:) frame:NSMakeRect (R - 102, 28, 92, 28)] retain];
    [attachButton setAutoresizingMask:NSViewMinXMargin | NSViewMaxYMargin];
    [right addSubview:attachButton];

    [split addSubview:left];
    [split addSubview:right];

    /* now the saved frame (never below the minimum) */
    if (!chatOnly) [w setFrameAutosaveName:@"ppcCodeMain"];
    else {
        [w setDelegate:self];   /* -windowWillClose: */
        NSRect mf = [[mainWin window] frame];
        [w setFrameTopLeftPoint:[w cascadeTopLeftFromPoint:NSMakePoint (NSMinX (mf) + 24, NSMaxY (mf) - 24)]];
    }
    NSSize cs = [content frame].size;
    if (cs.width < PCMinContentW || cs.height < PCMinContentH)
        [w setContentSize:NSMakeSize (MAX (cs.width, PCMinContentW), MAX (cs.height, PCMinContentH))];
    [split setFrame:NSMakeRect (0, B, NSWidth ([content bounds]), NSHeight ([content bounds]) - B)];
    [bottomBar setFrame:NSMakeRect (0, 0, NSWidth ([content bounds]), B)];

    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(filesCleaned:)
                                                 name:PCLibraryCleanedNotification object:library];
    topItems = [[NSMutableArray alloc] init];
    children = [[NSMutableDictionary alloc] init];
    searchCache = [[NSMutableDictionary alloc] init];
    collapsed = [[NSMutableSet alloc] initWithArray:[[NSUserDefaults standardUserDefaults] arrayForKey:@"CollapsedProjects"] ?: [NSArray array]];
    if (sharedNotifier == nil) sharedNotifier = [[PCNotifier alloc] initWithDelegate:self];   /* clicks: the main window */
    notifier = [sharedNotifier retain];
    if (!chatOnly) mainWin = self;
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(listChanged:) name:PCChatListChanged object:nil];
    [self reloadList];
    if (chatOnly) {
        [self setSidebarHidden:YES];
        [sidebarButton setHidden:YES];
        [self showConversation:only];
    } else {
        if ([[NSUserDefaults standardUserDefaults] boolForKey:@"SidebarHidden"]) [self setSidebarHidden:YES];
        PCConversation *first = [[library conversations] count] > 0 ? [[library conversations] objectAtIndex:0] : nil;
        [self showConversation:first != nil ? first : [library newConversation]];
    }
    [w makeFirstResponder:input];
    return self;
}

/* --- the divider --- */

- (float)splitView:(NSSplitView *)s constrainMinCoordinate:(float)p ofSubviewAt:(int)i {
    return PCListMin;
}

- (float)splitView:(NSSplitView *)s constrainMaxCoordinate:(float)p ofSubviewAt:(int)i {
    return MAX (PCListMin, MIN (PCListMax, NSWidth ([s bounds]) - [s dividerThickness] - PCChatMin));
}

/* the chat list keeps the width the user gave it (only squeezed while the
 * window is too narrow for both), the chat takes the rest; with the sidebar
 * hidden the chat is the only pane */
- (void)layoutPanes {
    NSArray *v = [split subviews];
    NSRect b = [split bounds];
    if ([v count] == 1) { [[v objectAtIndex:0] setFrame:b]; return; }
    if ([v count] != 2) { [split adjustSubviews]; return; }
    float dt = [split dividerThickness];
    float L = listWidth;
    L = MIN (L, MIN (PCListMax, NSWidth (b) - dt - PCChatMin));
    L = MAX (L, PCListMin);
    [[v objectAtIndex:0] setFrame:NSMakeRect (0, 0, L, NSHeight (b))];
    [[v objectAtIndex:1] setFrame:NSMakeRect (L + dt, 0, MAX (0, NSWidth (b) - L - dt), NSHeight (b))];
}

/* the window resized */
- (void)splitView:(NSSplitView *)s resizeSubviewsWithOldSize:(NSSize)old {
    [self layoutPanes];
    windowResizing = YES;
}

/* the user dragged the divider (a window resize sets windowResizing first) */
- (void)splitViewDidResizeSubviews:(NSNotification *)n {
    if (windowResizing) { windowResizing = NO; return; }
    if (togglingSidebar) return;
    NSArray *v = [split subviews];
    if ([v count] != 2) return;
    listWidth = NSWidth ([[v objectAtIndex:0] frame]);
    [[NSUserDefaults standardUserDefaults] setFloat:listWidth forKey:@"ListWidth"];
}

/* --- hiding the sidebar --- */

- (BOOL)sidebarHidden { return [leftPane superview] == nil; }

- (void)setSidebarHidden:(BOOL)h {
    if (h == [self sidebarHidden]) return;
    NSWindow *w = [self window];
    togglingSidebar = YES;
    if (h) {
        id fr = [w firstResponder];
        if ([fr isKindOfClass:[NSView class]] && [fr isDescendantOf:leftPane]) [w makeFirstResponder:input];
        [leftPane removeFromSuperview];
        [w setContentMinSize:NSMakeSize (PCMinHiddenW, PCMinContentH)];
    } else {
        float need = MIN (listWidth, PCListMax) + [split dividerThickness] + PCChatMin;
        NSRect cr = [[w contentView] frame];
        if (NSWidth (cr) < need) {
            NSRect f = [w frame];
            f.size.width += need - NSWidth (cr);
            [w setFrame:f display:YES];
        }
        [split addSubview:leftPane positioned:NSWindowBelow relativeTo:[[split subviews] objectAtIndex:0]];
        [w setContentMinSize:NSMakeSize (PCMinContentW, PCMinContentH)];
    }
    [self layoutPanes];
    [split setNeedsDisplay:YES];
    togglingSidebar = NO;
    if (!chatOnly) [[NSUserDefaults standardUserDefaults] setBool:h forKey:@"SidebarHidden"];
}

- (void)toggleSidebar:(id)sender { [self setSidebarHidden:![self sidebarHidden]]; }

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [library release]; [sessions release]; [pending release]; [codes release];
    [split release]; [leftPane release]; [bottomBar release]; [searchWindow release]; [query release]; [topItems release]; [children release];
    [searchCache release]; [notifier release]; [foldersPop release]; [shareSheet release]; [shareQueue release];
    [approvalSheet release]; [approvals release]; [foldersWindow release]; [remotePicker release]; [collapsed release]; [table release]; [web release]; [header release]; [statusLine release]; [input release];
    [sendButton release]; [attachButton release]; [strip release];
    [projectWindow release]; [instrSheet release]; [renameSheet release]; [renaming release];
    if (mainWin == self) mainWin = nil;
    [super dealloc];
}

- (void)setKeyPrompt:(id)p { keyPrompt = p; }
- (PCChatSession *)currentSession { return current; }

- (BOOL)anyBusy {
    NSEnumerator *e = [sessions objectEnumerator];
    PCChatSession *s;
    while ((s = [e nextObject])) if ([s isBusy]) return YES;
    return NO;
}

- (PCChatSession *)sessionFor:(PCConversation *)c {
    PCChatSession *s = [sessions objectForKey:[c ident]];
    if (s == nil) {
        s = [[[PCChatSession alloc] initWithConversation:c library:library] autorelease];
        [s setDelegate:self];
        [sessions setObject:s forKey:[c ident]];
    }
    return s;
}

/* --- the list: projects (open or closed, remembered) with their chats (a new
 * one from the project's right-click menu); then the chats without a project.
 * Chats drag onto a project (or out to Chats). --- */

/* --- search: titles, what was said, attachments (names, and the text saved
 * when they were attached), projects (name, instructions, files) --- */

/* -> (message text, files: array of (name, text)) for a chat; cached until its messages change */
- (NSArray *)searchPartsOf:(PCConversation *)c {
    NSArray *ms = [c messages];
    NSArray *hit = [searchCache objectForKey:[c ident]];
    if (hit != nil && [[hit objectAtIndex:0] unsignedIntValue] == [ms count] &&
        ([ms count] == 0 || [hit objectAtIndex:1] == [ms lastObject])) return [hit objectAtIndex:2];
    NSMutableString *t = [NSMutableString string];
    NSMutableArray *files = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    NSEnumerator *e = [ms objectEnumerator];
    PCMessage *m;
    while ((m = [e nextObject])) {
        NSString *x = [[m role] isEqual:@"system"] ? nil : [m text];   /* not the app's own notes */
        if ([x length] > 0) { [t appendString:x]; [t appendString:@"\n"]; }
        NSEnumerator *fe = [[m fileIDs] objectEnumerator];
        NSString *fid;
        while ((fid = [fe nextObject])) {
            if ([seen containsObject:fid]) continue;
            [seen addObject:fid];
            [files addObject:[NSArray arrayWithObjects:[library fileNameForID:fid] ?: @"", [library fileTextForID:fid] ?: @"", nil]];
        }
    }
    NSArray *parts = [NSArray arrayWithObjects:t, files, nil];
    [searchCache setObject:[NSArray arrayWithObjects:[NSNumber numberWithUnsignedInt:[ms count]],
                            [ms count] > 0 ? [ms lastObject] : (id) [NSNull null], parts, nil] forKey:[c ident]];
    return parts;
}

static BOOL has (NSString *s, NSString *q) { return s != nil && [s rangeOfString:q options:NSCaseInsensitiveSearch].location != NSNotFound; }

/* a line of t around the first match of q */
static NSString *around (NSString *t, NSString *q) {
    NSRange r = [t rangeOfString:q options:NSCaseInsensitiveSearch];
    if (r.location == NSNotFound) return nil;
    unsigned from = r.location > 30 ? r.location - 30 : 0;
    unsigned to = MIN ([t length], NSMaxRange (r) + 120);
    NSMutableString *x = [NSMutableString stringWithString:[t substringWithRange:NSMakeRange (from, to - from)]];
    [x replaceOccurrencesOfString:@"\n" withString:@" " options:0 range:NSMakeRange (0, [x length])];
    if (from > 0) [x insertString:@"..." atIndex:0];
    return x;
}

/* where a file list matches: "Attached: name" or "In name: ...text..." (nil: no match) */
static NSString *filesSnippet (NSArray *files, NSString *q, NSString *verb) {
    NSEnumerator *e = [files objectEnumerator];
    NSArray *f;
    while ((f = [e nextObject])) if (has ([f objectAtIndex:0], q)) return [NSString stringWithFormat:@"%@: %@", verb, [f objectAtIndex:0]];
    e = [files objectEnumerator];
    while ((f = [e nextObject])) {
        NSString *x = around ([f objectAtIndex:1], q);
        if (x != nil) return [NSString stringWithFormat:@"In %@: %@", [f objectAtIndex:0], x];
    }
    return nil;
}

/* a line showing where an item matched (nil: its title/name matched, or nothing) */
- (NSString *)snippetFor:(id)item query:(NSString *)q {
    if ([q length] == 0) return nil;
    if ([item isKindOfClass:[PCProject class]]) {
        PCProject *p = item;
        if (has ([p name], q)) return nil;
        NSString *x = around ([p instructions], q);
        if (x != nil) return [@"Instructions: " stringByAppendingString:x];
        NSMutableArray *files = [NSMutableArray array];
        NSEnumerator *e = [[p files] objectEnumerator];
        NSDictionary *f;
        while ((f = [e nextObject])) {
            NSString *fid = [f objectForKey:@"file_id"];
            [files addObject:[NSArray arrayWithObjects:[f objectForKey:@"originalName"] ?: [f objectForKey:@"name"] ?: @"",
                              (fid ? [library fileTextForID:fid] : nil) ?: @"", nil]];
        }
        return filesSnippet (files, q, @"File");
    }
    PCConversation *c = item;
    if (has ([c title], q)) return nil;
    NSArray *parts = [self searchPartsOf:c];
    return around ([parts objectAtIndex:0], q) ?: filesSnippet ([parts objectAtIndex:1], q, @"Attached");
}

- (BOOL)item:(id)item matches:(NSString *)q {
    if ([q length] == 0) return YES;
    if ([item isKindOfClass:[PCProject class]]) return has ([item name], q) || [self snippetFor:item query:q] != nil;
    return has ([item title], q) || [self snippetFor:item query:q] != nil;
}

/* PCSearchSource: projects that match, then chats, newest first */
- (NSArray *)chatsMatching:(NSString *)q {
    NSMutableArray *a = [NSMutableArray array];
    NSEnumerator *e;
    id it;
    if ([q length] > 0) {
        e = [[library projects] objectEnumerator];
        while ((it = [e nextObject])) if ([self item:it matches:q]) [a addObject:it];
    }
    e = [[library conversations] objectEnumerator];
    while ((it = [e nextObject])) if ([self item:it matches:q]) [a addObject:it];
    return a;
}

- (NSString *)projectNameOf:(PCConversation *)c { return [[library projectOf:c] name]; }

/* a chat: show it, the match selected; a project: open it in the list and its editor */
- (void)openSearchResult:(id)item query:(NSString *)q {
    [query release];
    query = [q copy];
    [[self window] makeKeyAndOrderFront:nil];
    if ([item isKindOfClass:[PCProject class]]) {
        [table expandItem:item];
        [[self projectWindow] editProject:item];
        return;
    }
    if (item != [current conversation]) [self showConversation:item];
    else [self reselect];
    [self highlightLater];
}

/* select the current chat's row (none for an unsent chat, or one in a closed project) */
- (void)reselect {
    PCConversation *c = [current conversation];
    int row = c != nil ? [table rowForItem:c] : -1;
    /* a project the user highlighted stays highlighted (if it's still there) */
    if (highlighted != nil && [[library projects] indexOfObjectIdenticalTo:highlighted] != NSNotFound && [table rowForItem:highlighted] >= 0)
        row = [table rowForItem:highlighted];
    else highlighted = nil;
    selecting = YES;
    if (row >= 0) [table selectRow:row byExtendingSelection:NO];
    else [table deselectAll:nil];
    selecting = NO;
}

- (void)reloadList {
    [topItems removeAllObjects];
    [children removeAllObjects];
    /* Pinned (projects, then chats, wherever they belong), the other projects with
     * their chats, then Chats: the ones without a project */
    NSMutableArray *loose = [NSMutableArray array], *pinnedProjects = [NSMutableArray array], *pinnedChats = [NSMutableArray array],
                   *projects = [NSMutableArray array];
    NSEnumerator *e = [[library projects] objectEnumerator];
    PCProject *p;
    while ((p = [e nextObject])) {
        [children setObject:[NSMutableArray array] forKey:[p ident]];
        [[self isPinned:p] ? pinnedProjects : projects addObject:p];
    }
    e = [[library conversations] objectEnumerator];
    PCConversation *c;
    while ((c = [e nextObject])) {
        PCProject *pr = [library projectOf:c];
        if ([self isPinned:c]) [pinnedChats addObject:c];
        else if (pr != nil) [[children objectForKey:[pr ident]] addObject:c];
        else [loose addObject:c];
    }
    if ([pinnedProjects count] + [pinnedChats count] > 0) {
        [topItems addObject:PCPinnedHeader];
        [topItems addObjectsFromArray:pinnedProjects];
        [topItems addObjectsFromArray:pinnedChats];
    }
    [topItems addObjectsFromArray:projects];
    if ([topItems count] > 0) [topItems addObject:PCChatsHeader];
    [topItems addObjectsFromArray:loose];
    reloading = YES;
    [table reloadData];
    e = [topItems objectEnumerator];
    id it;
    while ((it = [e nextObject])) {
        if (![it isKindOfClass:[PCProject class]]) continue;
        if (![collapsed containsObject:[it ident]]) [table expandItem:it];
        else [table collapseItem:it];
    }
    reloading = NO;
    [self reselect];
}

- (void)selectCurrentRow { [self reloadList]; }

- (int)outlineView:(NSOutlineView *)o numberOfChildrenOfItem:(id)item {
    if (item == nil) return [topItems count];
    if ([item isKindOfClass:[PCProject class]]) return [[children objectForKey:[item ident]] count];
    return 0;
}

- (id)outlineView:(NSOutlineView *)o child:(int)i ofItem:(id)item {
    if (item == nil) return [topItems objectAtIndex:i];
    return [[children objectForKey:[item ident]] objectAtIndex:i];
}

- (BOOL)outlineView:(NSOutlineView *)o isItemExpandable:(id)item {
    return [item isKindOfClass:[PCProject class]] && [[children objectForKey:[item ident]] count] > 0;
}

/* every line of a row is one line, cut short with "..." when too long */
static NSDictionary *attrs (NSFont *f, NSColor *c) {
    static NSMutableParagraphStyle *ps = nil;
    if (ps == nil) {
        ps = [[NSMutableParagraphStyle alloc] init];
        [ps setParagraphStyle:[NSParagraphStyle defaultParagraphStyle]];
        [ps setLineBreakMode:NSLineBreakByTruncatingTail];
    }
    return [NSDictionary dictionaryWithObjectsAndKeys:f, NSFontAttributeName, c, NSForegroundColorAttributeName,
            ps, NSParagraphStyleAttributeName, nil];
}

- (id)outlineView:(NSOutlineView *)o objectValueForTableColumn:(NSTableColumn *)col byItem:(id)item {
    NSColor *grey = [NSColor grayColor];
    if (item == PCChatsHeader || item == PCPinnedHeader)
        return [[[NSAttributedString alloc] initWithString:item
                                                attributes:attrs ([NSFont boldSystemFontOfSize:11], grey)] autorelease];
    NSMutableAttributedString *a;
    if ([item isKindOfClass:[PCProject class]]) {
        unsigned n = [[children objectForKey:[item ident]] count];
        a = [[[NSMutableAttributedString alloc] initWithString:[item name] attributes:attrs ([NSFont boldSystemFontOfSize:12], [NSColor blackColor])] autorelease];
        NSString *sub = [NSString stringWithFormat:@"\nProject - %u chat%@", n, n == 1 ? @"" : @"s"];
        [a appendAttributedString:[[[NSAttributedString alloc] initWithString:sub attributes:attrs ([NSFont systemFontOfSize:10], grey)] autorelease]];
        return a;
    }
    PCConversation *c = item;
    PCChatSession *s = [sessions objectForKey:[c ident]];
    NSString *when = [[c modified] descriptionWithCalendarFormat:@"%b %e, %H:%M" timeZone:nil locale:nil];
    a = [[[NSMutableAttributedString alloc] initWithString:[c title] attributes:attrs ([NSFont boldSystemFontOfSize:12], [NSColor blackColor])] autorelease];
    PCProject *inp = [self isPinned:c] ? [library projectOf:c] : nil;   /* a pinned chat says where it lives */
    NSString *sub = [NSString stringWithFormat:@"\n%@%@%@", [s isBusy] ? @"Writing... " : @"", inp != nil ? [[inp name] stringByAppendingString:@" - "] : @"", when];
    [a appendAttributedString:[[[NSAttributedString alloc] initWithString:sub attributes:attrs ([NSFont systemFontOfSize:10], grey)] autorelease]];
    return a;
}

- (float)outlineView:(NSOutlineView *)o heightOfRowByItem:(id)item {
    if (item == PCChatsHeader || item == PCPinnedHeader) return 20;
    return 34;
}

- (BOOL)outlineView:(NSOutlineView *)o shouldSelectItem:(id)item { return item != PCChatsHeader && item != PCPinnedHeader; }

- (NSString *)outlineView:(NSOutlineView *)o toolTipForCell:(NSCell *)cell rect:(NSRectPointer)r tableColumn:(NSTableColumn *)col
                     item:(id)item mouseLocation:(NSPoint)p {
    if (item == PCChatsHeader) return @"Chats without a project. Drag a chat here to take it out of its project.";
    if (item == PCPinnedHeader) return @"Pinned projects and chats stay at the top. Right-click one to unpin it.";
    if ([item isKindOfClass:[PCProject class]]) return @"Click to open or close; right-click for a new chat in it. Drag chats here to move them into this project; double-click to edit it.";
    return nil;
}

- (BOOL)outlineView:(NSOutlineView *)o shouldEditTableColumn:(NSTableColumn *)col item:(id)item { return NO; }

/* a chat: show it; a project: it stays highlighted (a click also opens or closes it) */
- (void)outlineViewSelectionDidChange:(NSNotification *)n {
    if (selecting || reloading || collapsing) return;
    int row = [table selectedRow];
    if (row < 0) return;
    id item = [table itemAtRow:row];
    if ([item isKindOfClass:[PCConversation class]]) { highlighted = nil; if (item != [current conversation]) [self showConversation:item]; }
    else if ([item isKindOfClass:[PCProject class]]) highlighted = item;
}

/* a click on a project's row (not its triangle) opens or closes it */
- (void)clickedItem:(id)item {
    if (![item isKindOfClass:[PCProject class]]) return;
    highlighted = item;
    if ([table isItemExpanded:item]) [table collapseItem:item]; else [table expandItem:item];
    [self reselect];
}

- (void)listClicked:(id)sender {
    int row = [table clickedRow];
    if (row < 0) return;
    NSPoint p = [table convertPoint:[[NSApp currentEvent] locationInWindow] fromView:nil];
    if (p.x < 18 + [table levelForRow:row] * [table indentationPerLevel]) return;   /* the triangle did it */
    [self clickedItem:[table itemAtRow:row]];
}

- (void)listChanged:(NSNotification *)n { [self reloadList]; }

- (void)outlineViewItemWillCollapse:(NSNotification *)n { collapsing = YES; }

- (void)rememberExpansion:(NSNotification *)n open:(BOOL)open {
    collapsing = NO;
    if (reloading) return;
    id p = [[n userInfo] objectForKey:@"NSObject"];
    if (![p isKindOfClass:[PCProject class]]) return;
    if (open) [collapsed removeObject:[p ident]]; else [collapsed addObject:[p ident]];
    [[NSUserDefaults standardUserDefaults] setObject:[collapsed allObjects] forKey:@"CollapsedProjects"];
    [self reselect];
}
- (void)outlineViewItemDidCollapse:(NSNotification *)n { [self rememberExpansion:n open:NO]; }
- (void)outlineViewItemDidExpand:(NSNotification *)n { [self rememberExpansion:n open:YES]; }

- (void)listDoubleClicked:(id)sender {
    int row = [table clickedRow];
    if (row < 0) return;
    id item = [table itemAtRow:row];
    if ([item isKindOfClass:[PCProject class]]) [[self projectWindow] editProject:item];
}

/* --- moving a chat into or out of a project --- */

/* An unsent chat simply takes the project's files and instructions at send time.
 * A started one keeps everything already said (the history can't change): the
 * project's files it doesn't have yet go before your next message, and the
 * instructions change from your next message (unless this chat has its own). */
- (BOOL)moveChat:(PCConversation *)c toProject:(PCProject *)p {
    if (c == nil || [library projectOf:c] == p) return NO;
    if ([[sessions objectForKey:[c ident]] isBusy]) { NSBeep (); return NO; }
    NSMutableDictionary *x = [NSMutableDictionary dictionaryWithDictionary:[c extra] ?: [NSDictionary dictionary]];
    if (p != nil) [x setObject:[p ident] forKey:@"project"]; else [x removeObjectForKey:@"project"];
    [c setExtra:x];
    NSString *note;
    if (![c isLocked]) {
        [c setPreambleFiles:p != nil ? [p files] : nil];
        if (![[x objectForKey:@"customInstructions"] boolValue])
            [c setInstructions:PCCombinedInstructions ([PCSettings instructions], [p instructions])];
        note = p != nil ? [NSString stringWithFormat:@"This chat will start in %@.", [p name]] : @"This chat is no longer in a project.";
    } else {
        NSMutableArray *add = [NSMutableArray array];
        NSSet *have = [c fileIDsInUse];
        NSEnumerator *e = [[p files] objectEnumerator];
        NSDictionary *f;
        while ((f = [e nextObject])) if (![have containsObject:[f objectForKey:@"file_id"]]) [add addObject:f];
        [c queueFiles:add];
        if (![[x objectForKey:@"customInstructions"] boolValue]) {
            NSString *ins = PCCombinedInstructions ([PCSettings instructions], [p instructions]);
            if (![ins isEqual:[c currentInstructions]]) [c setInstructions:ins];
        }
        note = p != nil ? [NSString stringWithFormat:@"Moved to %@: its instructions%@ from your next message", [p name],
                           [add count] > 0 ? [NSString stringWithFormat:@" + %u file%@", (unsigned) [add count], [add count] == 1 ? @"" : @"s"] : @""]
                        : @"Out of the project: general instructions from your next message";
        [library save:c];
    }
    [self reloadList];
    if (c == [current conversation]) { [self updateHeader]; [statusLine setStringValue:note]; [statusLine setToolTip:note]; }
    return YES;
}

- (BOOL)outlineView:(NSOutlineView *)o writeItems:(NSArray *)items toPasteboard:(NSPasteboard *)pb {
    if ([items count] != 1 || ![[items objectAtIndex:0] isKindOfClass:[PCConversation class]]) return NO;
    [pb declareTypes:[NSArray arrayWithObject:PCChatPboardType] owner:nil];
    [pb setString:[[items objectAtIndex:0] ident] forType:PCChatPboardType];
    return YES;
}

/* the project a drop at (item, index) means; [NSNull null]: no project; nil: not a target */
- (id)dropProjectFor:(id)item {
    if ([item isKindOfClass:[PCProject class]]) return item;
    if ([item isKindOfClass:[PCConversation class]]) return [library projectOf:item] ?: (id) [NSNull null];
    return [NSNull null];   /* the Chats header, the list itself */
}

- (NSDragOperation)outlineView:(NSOutlineView *)o validateDrop:(id <NSDraggingInfo>)info proposedItem:(id)item proposedChildIndex:(int)index {
    PCConversation *c = [library conversationWithID:[[info draggingPasteboard] stringForType:PCChatPboardType]];
    if (c == nil || item == PCPinnedHeader) return NSDragOperationNone;
    /* a drop between rows inside a project means that project */
    id target = [self dropProjectFor:item];
    PCProject *now = [library projectOf:c];
    if (target == [NSNull null] ? now == nil : target == now) return NSDragOperationNone;
    if (target == [NSNull null]) [o setDropItem:nil dropChildIndex:NSOutlineViewDropOnItemIndex];
    else [o setDropItem:target dropChildIndex:NSOutlineViewDropOnItemIndex];
    return NSDragOperationMove;
}

- (BOOL)outlineView:(NSOutlineView *)o acceptDrop:(id <NSDraggingInfo>)info item:(id)item childIndex:(int)index {
    PCConversation *c = [library conversationWithID:[[info draggingPasteboard] stringForType:PCChatPboardType]];
    id target = [self dropProjectFor:item];
    return [self moveChat:c toProject:target == [NSNull null] ? nil : target];
}

- (NSMenu *)menuForItem:(id)item {
    NSMenu *m = [[[NSMenu alloc] initWithTitle:@""] autorelease];
    NSMenuItem *i;
    if ([item isKindOfClass:[PCProject class]]) {
        i = [m addItemWithTitle:@"New Chat in Project" action:@selector(menuNewChatIn:) keyEquivalent:@""];
        [i setTarget:self]; [i setRepresentedObject:item];
        i = [m addItemWithTitle:[self isPinned:item] ? @"Unpin Project" : @"Pin Project" action:@selector(menuTogglePin:) keyEquivalent:@""];
        [i setTarget:self]; [i setRepresentedObject:item];
        i = [m addItemWithTitle:@"Edit Project..." action:@selector(menuEditProject:) keyEquivalent:@""];
        [i setTarget:self]; [i setRepresentedObject:item];
        [m addItem:[NSMenuItem separatorItem]];
        i = [m addItemWithTitle:@"Delete Project..." action:@selector(menuDeleteProject:) keyEquivalent:@""];
        [i setTarget:self]; [i setRepresentedObject:item];
        return m;
    }
    if ([item isKindOfClass:[PCConversation class]]) {
        i = [m addItemWithTitle:@"Rename Chat..." action:@selector(menuRenameChat:) keyEquivalent:@""];
        [i setTarget:self]; [i setRepresentedObject:item];
        i = [m addItemWithTitle:@"Open in New Window" action:@selector(menuOpenInWindow:) keyEquivalent:@""];
        [i setTarget:self]; [i setRepresentedObject:item];
        i = [m addItemWithTitle:[self isPinned:item] ? @"Unpin Chat" : @"Pin Chat" action:@selector(menuTogglePin:) keyEquivalent:@""];
        [i setTarget:self]; [i setRepresentedObject:item];
        [m addItem:[NSMenuItem separatorItem]];
        NSMenu *to = [[[NSMenu alloc] initWithTitle:@"Move to Project"] autorelease];
        PCProject *now = [library projectOf:item];
        NSEnumerator *e = [[library projects] objectEnumerator];
        PCProject *p;
        while ((p = [e nextObject])) {
            i = [to addItemWithTitle:[p name] action:@selector(menuMoveChat:) keyEquivalent:@""];
            [i setTarget:self];
            [i setRepresentedObject:[NSArray arrayWithObjects:item, p, nil]];
            if (p == now) [i setState:NSOnState];
        }
        if ([[library projects] count] > 0) [to addItem:[NSMenuItem separatorItem]];
        i = [to addItemWithTitle:@"No Project" action:@selector(menuMoveChat:) keyEquivalent:@""];
        [i setTarget:self];
        [i setRepresentedObject:[NSArray arrayWithObject:item]];
        if (now == nil) [i setState:NSOnState];
        i = [m addItemWithTitle:@"Move to Project" action:NULL keyEquivalent:@""];
        [m setSubmenu:to forItem:i];
        [m addItem:[NSMenuItem separatorItem]];
        i = [m addItemWithTitle:@"Delete Chat..." action:@selector(menuDeleteChat:) keyEquivalent:@""];
        [i setTarget:self]; [i setRepresentedObject:item];
        return m;
    }
    return nil;
}

- (void)menuMoveChat:(NSMenuItem *)i {
    NSArray *a = [i representedObject];
    [self moveChat:[a objectAtIndex:0] toProject:[a count] > 1 ? [a objectAtIndex:1] : nil];
}
- (void)menuNewChatIn:(NSMenuItem *)i { [self newChatInProject:[i representedObject]]; }
- (void)menuEditProject:(NSMenuItem *)i { [[self projectWindow] editProject:[i representedObject]]; }
- (void)menuDeleteProject:(NSMenuItem *)i {
    [[self projectWindow] editProject:[i representedObject]];
    [[self projectWindow] deleteProject:nil];
}
- (void)menuDeleteChat:(NSMenuItem *)i {
    PCMainWindow *other = [PCMainWindow windowShowingChat:[i representedObject]];
    if (other != nil && other != self) { [[other window] makeKeyAndOrderFront:nil]; [other deleteChat:nil]; return; }
    if ([i representedObject] != [current conversation]) [self showConversation:[i representedObject]];
    [self deleteChat:nil];
}
- (void)menuRenameChat:(NSMenuItem *)i { [self renameChat:[i representedObject]]; }
- (void)menuOpenInWindow:(NSMenuItem *)i { [self openChatInNewWindow:[i representedObject]]; }
- (void)menuTogglePin:(NSMenuItem *)i { [self setPinned:![self isPinned:[i representedObject]] item:[i representedObject]]; }

/* --- pinned chats (their saved data) and projects (a preference) --- */

- (BOOL)isPinned:(id)item {
    if ([item isKindOfClass:[PCProject class]])
        return [[[NSUserDefaults standardUserDefaults] arrayForKey:@"PinnedProjects"] containsObject:[item ident]];
    if ([item isKindOfClass:[PCConversation class]]) return [[item extra] objectForKey:@"pinned"] != nil;
    return NO;
}

- (void)setPinned:(BOOL)pin item:(id)item {
    if ([item isKindOfClass:[PCProject class]]) {
        NSMutableArray *a = [NSMutableArray arrayWithArray:[[NSUserDefaults standardUserDefaults] arrayForKey:@"PinnedProjects"] ?: [NSArray array]];
        [a removeObject:[item ident]];
        if (pin) [a insertObject:[item ident] atIndex:0];
        [[NSUserDefaults standardUserDefaults] setObject:a forKey:@"PinnedProjects"];
    } else if ([item isKindOfClass:[PCConversation class]]) {
        NSMutableDictionary *x = [NSMutableDictionary dictionaryWithDictionary:[item extra]];
        if (pin) [x setObject:[NSDate date] forKey:@"pinned"]; else [x removeObjectForKey:@"pinned"];
        [item setExtra:x];
        if ([[item messages] count] > 0) [library save:item];
    } else return;
    [[NSNotificationCenter defaultCenter] postNotificationName:PCChatListChanged object:nil];
}

/* --- renaming a chat --- */

- (void)renameChat:(PCConversation *)c {
    if (c == nil) return;
    PCMainWindow *other = [PCMainWindow windowShowingChat:c];
    NSWindow *on = other != nil ? [other window] : [self window];
    if ([on attachedSheet] != nil) { NSBeep (); return; }
    if (renameSheet == nil) {
        renameSheet = [[NSWindow alloc] initWithContentRect:NSMakeRect (0, 0, 400, 112) styleMask:NSTitledWindowMask
                                                    backing:NSBackingStoreBuffered defer:YES];
        NSView *v = [renameSheet contentView];
        PCBold (v, @"Rename Chat", NSMakeRect (20, 80, 360, 18));
        renameField = [[[NSTextField alloc] initWithFrame:NSMakeRect (20, 50, 360, 22)] autorelease];
        [v addSubview:renameField];
        NSButton *ok = PCButton (v, @"Rename", NSMakeRect (294, 10, 92, 30), self, @selector(renameDone:));
        [ok setTag:1];
        [ok setKeyEquivalent:@"\r"];
        NSButton *no = PCButton (v, @"Cancel", NSMakeRect (202, 10, 92, 30), self, @selector(renameDone:));
        [no setKeyEquivalent:@"\033"];
    }
    [renaming release];
    renaming = [c retain];
    [renameField setStringValue:[c title]];
    [NSApp beginSheet:renameSheet modalForWindow:on modalDelegate:nil didEndSelector:NULL contextInfo:NULL];
    [renameSheet makeFirstResponder:renameField];
}

- (void)renameDone:(NSButton *)b {
    [NSApp endSheet:renameSheet];
    [renameSheet orderOut:nil];
    NSString *t = [[renameField stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([b tag] != 1 || [t length] == 0 || renaming == nil) return;
    PCConversation *c = renaming;
    [c setTitle:t];
    NSMutableDictionary *x = [NSMutableDictionary dictionaryWithDictionary:[c extra]];
    [x setObject:[NSNumber numberWithBool:YES] forKey:@"customTitle"];   /* the first message won't rename it */
    [c setExtra:x];
    if ([[c messages] count] > 0) [library save:c];
    PCMainWindow *other = [PCMainWindow windowShowingChat:c];
    [other updateHeader];
    [[NSNotificationCenter defaultCenter] postNotificationName:PCChatListChanged object:nil];
}

- (void)renameCurrentChat:(id)sender { [self renameChat:[current conversation]]; }

/* uitest */
+ (NSArray *)chatWindows { return chatWindows ?: [NSArray array]; }
- (NSWindow *)renameSheetT { return renameSheet; }
- (NSString *)renameFieldText { return [renameField stringValue]; }
- (void)answerRename:(NSString *)t ok:(BOOL)ok {
    [renameField setStringValue:t];
    NSButton *b = [[[NSButton alloc] init] autorelease];
    [b setTag:ok ? 1 : 0];
    [self renameDone:b];
}

/* --- a chat in a window of its own --- */

- (BOOL)isChatWindow { return chatOnly; }

+ (PCMainWindow *)windowShowingChat:(PCConversation *)c {
    if (c == nil) return nil;
    NSEnumerator *e = [chatWindows objectEnumerator];
    PCMainWindow *w;
    while ((w = [e nextObject])) if ([[w currentSession] conversation] == c) return w;
    return [[mainWin currentSession] conversation] == c ? mainWin : nil;
}

- (void)openChatInNewWindow:(PCConversation *)c {
    PCMainWindow *other = [PCMainWindow windowShowingChat:c];
    if (other != nil && other != mainWin) { [[other window] makeKeyAndOrderFront:nil]; return; }
    if (other == mainWin) [mainWin newChatInProject:nil];   /* the main window moves on to a new chat */
    PCMainWindow *w = [[PCMainWindow alloc] initWithLibrary:library chat:c];
    [w setKeyPrompt:keyPrompt];
    if (chatWindows == nil) chatWindows = [[NSMutableArray alloc] init];
    [chatWindows addObject:w];
    [w release];
    [w showWindow:nil];
}

- (void)windowWillClose:(NSNotification *)n {
    if (!chatOnly || [n object] != [self window]) return;
    /* replies still running carry on; the main window looks after them now */
    NSEnumerator *e = [allSessions objectEnumerator];
    PCChatSession *s;
    while ((s = [e nextObject])) if ([s delegate] == self) [s setDelegate:mainWin];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [[self retain] autorelease];
    [chatWindows removeObjectIdenticalTo:self];
    [mainWin reloadList];
}

/* --- search --- */

/* in the chat on show: the first match, selected and scrolled to */
- (void)highlightNow:(id)unused {
    if ([query length] == 0 || [[[current conversation] messages] count] == 0) return;
    [web searchFor:query direction:YES caseSensitive:NO wrap:YES];
}

- (void)highlightLater {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(highlightNow:) object:nil];
    if ([query length] > 0) [self performSelector:@selector(highlightNow:) withObject:nil afterDelay:0.15];
}

- (void)focusSearch:(id)sender {
    if (chatOnly) { [mainWin focusSearch:sender]; return; }
    if (searchWindow == nil) searchWindow = [(PCSearchWindow *) [PCSearchWindow alloc] initWithSource:(id <PCSearchSource>) self];
    [searchWindow showSearch];
}

- (void)findNext:(id)sender { if ([query length] == 0 || ![web searchFor:query direction:YES caseSensitive:NO wrap:YES]) NSBeep (); }
- (void)findPrevious:(id)sender { if ([query length] == 0 || ![web searchFor:query direction:NO caseSensitive:NO wrap:YES]) NSBeep (); }

/* --- showing a conversation --- */

- (void)showConversation:(PCConversation *)c {
    PCMainWindow *other = [PCMainWindow windowShowingChat:c];
    if (other != nil && other != self) {   /* it has a window of its own: bring that */
        [[other window] makeKeyAndOrderFront:nil];
        [self reselect];
        return;
    }
    highlighted = nil;
    current = [self sessionFor:c];
    [current setDelegate:self];
    [self clearPending];
    [codes removeAllObjects];
    [self selectCurrentRow];
    [self updateHeader];   /* now, even before the page has loaded (a new window) */
    [self renderAll];
    [self updateControls];
}

- (void)updateHeader {
    PCConversation *c = [current conversation];
    PCProject *p = [library projectOf:c];
    [header setStringValue:p != nil ? [NSString stringWithFormat:@"%@  (%@)", [c title], [p name]] : [c title]];
    [header setToolTip:[header stringValue]];
    PCSelectValue (modelPop, [c model]);
    PCSelectValue (effortPop, [c effort]);
    [thinkBox setState:[c showThinking] ? NSOnState : NSOffState];
    [webBox setState:[c webTools] ? NSOnState : NSOffState];
    [webBox setEnabled:![c isLocked]];
    [[self window] setTitle:[c isLocked] ? [NSString stringWithFormat:@"%@ - ppcCode", [c title]] : @"ppcCode"];
}

- (DOMHTMLElement *)element:(NSString *)ident {
    return (DOMHTMLElement *) [[[web mainFrame] DOMDocument] getElementById:ident];
}

- (BOOL)nearBottom {
    NSView *dv = [[[web mainFrame] frameView] documentView];
    NSRect vis = [dv visibleRect];
    return NSMaxY (vis) >= NSHeight ([dv bounds]) - 60;
}

- (void)scrollNow:(id)unused {
    NSView *dv = [[[web mainFrame] frameView] documentView];
    [dv scrollPoint:NSMakePoint (0, NSHeight ([dv bounds]))];
}

/* WebKit lays the new HTML out on its own timer: scroll now and again after it. */
- (void)scrollToBottom {
    [self scrollNow:nil];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(scrollNow:) object:nil];
    [self performSelector:@selector(scrollNow:) withObject:nil afterDelay:0.05];
}

- (NSString *)messagesHTML {
    PCConversation *c = [current conversation];
    NSArray *ms = [c messages];
    if ([ms count] == 0) return PCRenderEmpty ([PCSettings apiKey] == nil ? @"Set your API key (ppcCode menu) and start a chat."
                                                                          : @"Ask Claude anything. Drop files here to attach them.");
    int lastUser = -1, lastAsst = -1, i;
    for (i = 0; i < (int) [ms count]; i++) {
        NSString *r = [[ms objectAtIndex:i] role];
        if ([r isEqual:@"user"] && ![[[[ms objectAtIndex:i] meta] objectForKey:@"toolResults"] boolValue]) lastUser = i;
        if ([r isEqual:@"assistant"]) lastAsst = i;
    }
    if (lastAsst < lastUser) lastAsst = -1;   /* the last user message has no reply yet */
    NSMutableString *h = [NSMutableString string];
    BOOL busy = [current isBusy];
    for (i = 0; i < (int) [ms count]; i++) {
        NSDictionary *o = [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithInt:i], @"index",
            [NSNumber numberWithBool:i == lastAsst], @"last", [NSNumber numberWithBool:i == lastUser], @"lastUser",
            [current openThinking], @"open", [NSNumber numberWithBool:busy], @"busy", nil];
        [h appendString:PCRenderMessage ([ms objectAtIndex:i], o, codes)];
    }
    if ([current error] != nil && !busy) [h appendString:PCRenderError ([current error])];
    return h;
}

- (void)renderAll {
    if (!pageReady) { renderQueued = YES; return; }
    [self updateHeader];
    [[self element:@"msgs"] setInnerHTML:[self messagesHTML]];
    [self renderLive];
    [self scrollToBottom];
}

- (void)renderLive {
    if (!pageReady) return;
    BOOL bottom = [self nearBottom];
    NSString *h = [current isBusy] ? PCRenderLive ([current liveBlocks], [current status], [current openThinking], codes) : @"";
    [[self element:@"live"] setInnerHTML:h];
    liveRenders++;
    lastLive = CFAbsoluteTimeGetCurrent ();
    liveQueued = NO;
    if (bottom) [self scrollToBottom];
}

- (void)liveTimer:(id)unused { if (liveQueued) [self renderLive]; }

- (void)sessionChanged:(PCChatSession *)s full:(BOOL)full {
    if (full && (chatOnly || s != current)) [[NSNotificationCenter defaultCenter] postNotificationName:PCChatListChanged object:nil];
    if (s != current) return;
    if (full) {
        [self renderAll];
        [self updateControls];
        [self selectCurrentRow];
        return;
    }
    if (CFAbsoluteTimeGetCurrent () - lastLive >= LIVE_INTERVAL) [self renderLive];
    else if (!liveQueued) {
        liveQueued = YES;
        [self performSelector:@selector(liveTimer:) withObject:nil afterDelay:LIVE_INTERVAL];
    }
    [statusLine setStringValue:[s status] ?: @""];
}

static int inFrontForTest = -1;   /* uitest: 0/1 stands in for [NSApp isActive] */
+ (void)setInFrontForTest:(int)v { inFrontForTest = v; }

/* you're looking at s: its chat shown, ppcCode in front, the window on screen */
- (BOOL)isShowing:(PCChatSession *)s {
    NSWindow *w = [self window];
    BOOL front = inFrontForTest >= 0 ? inFrontForTest : [NSApp isActive];
    return s == current && front && [w isVisible] && ![w isMiniaturized];
}

/* a reply ended: a Growl notice (when they're on) unless you were looking at it */
- (void)sessionEnded:(PCChatSession *)s cancelled:(BOOL)cancelled {
    if (cancelled || [self isShowing:s]) return;
    [notifier replyEndedIn:[s conversation] error:[s error]];
}

/* a notice was clicked: ppcCode in front, that chat shown */
- (void)notifierClickedChat:(NSString *)ident {
    PCConversation *c = [library conversationWithID:ident];
    [NSApp activateIgnoringOtherApps:YES];
    PCMainWindow *other = [PCMainWindow windowShowingChat:c];
    if (other != nil && other != self) { [[other window] makeKeyAndOrderFront:nil]; return; }
    [[self window] makeKeyAndOrderFront:nil];
    if (c != nil && c != [current conversation]) [self showConversation:c];
}

- (void)updateControls {
    BOOL busy = [current isBusy];
    [self updateFoldersMenu];
    [sendButton setTitle:busy ? @"Stop" : @"Send"];
    [sendButton setAction:busy ? @selector(stop:) : @selector(send:)];
    BOOL waiting = NO;
    NSEnumerator *e = [pending objectEnumerator];
    PCPending *p;
    while ((p = [e nextObject])) if ([p state] == PCPendingPreparing || [p state] == PCPendingUploading) waiting = YES;
    [sendButton setEnabled:busy || !waiting];
    double total = 0;
    NSEnumerator *me = [[[current conversation] messages] objectEnumerator];
    PCMessage *m;
    while ((m = [me nextObject])) total += [[[m meta] objectForKey:@"cost"] doubleValue];
    NSString *st = busy ? ([current status] ?: @"Writing...") : (waiting ? @"Waiting for attachments to upload..." : @"");
    if (!busy && total > 0) st = [NSString stringWithFormat:@"This chat so far: %@ (list prices)", PCFormatCost (total)];
    [statusLine setStringValue:st];
}

/* --- WebView delegates --- */

- (void)webView:(WebView *)v didFinishLoadForFrame:(WebFrame *)f {
    if (f != [v mainFrame]) return;
    pageReady = YES;
    if (renderQueued) { renderQueued = NO; [self renderAll]; }
}

- (NSURLRequest *)webView:(WebView *)v resource:(id)ident willSendRequest:(NSURLRequest *)req
         redirectResponse:(NSURLResponse *)redir fromDataSource:(WebDataSource *)ds {
    NSString *scheme = [[[req URL] scheme] lowercaseString];
    if ([scheme isEqual:@"about"] || [scheme isEqual:@"data"] || [scheme length] == 0) return req;
    return nil;   /* no remote images, no tracking pixels */
}

- (void)handleCommand:(NSString *)cmd {
    if ([cmd hasPrefix:@"toggle/"]) {
        NSString *tid = [cmd substringFromIndex:7];
        DOMHTMLElement *el = [self element:[@"t-" stringByAppendingString:tid]];
        if ([[current openThinking] containsObject:tid]) { [[current openThinking] removeObject:tid]; [el setClassName:@"think"]; }
        else { [[current openThinking] addObject:tid]; [el setClassName:@"think open"]; }
    } else if ([cmd hasPrefix:@"copy/"]) {
        NSArray *parts = [[cmd substringFromIndex:5] componentsSeparatedByString:@"/"];
        if ([parts count] == 2) {
            NSArray *blocks = [codes objectForKey:[parts objectAtIndex:0]];
            int n = [[parts objectAtIndex:1] intValue];
            if (n >= 0 && n < (int) [blocks count]) {
                NSPasteboard *pb = [NSPasteboard generalPasteboard];
                [pb declareTypes:[NSArray arrayWithObject:NSStringPboardType] owner:nil];
                [pb setString:[blocks objectAtIndex:n] forType:NSStringPboardType];
                [statusLine setStringValue:@"Code copied."];
            }
        }
    } else if ([cmd isEqual:@"retry"]) [self retry:nil];
    else if ([cmd isEqual:@"regenerate"]) [self regenerate:nil];
    else if ([cmd isEqual:@"edit"]) [self editLast:nil];
}

- (void)webView:(WebView *)v decidePolicyForNavigationAction:(NSDictionary *)action request:(NSURLRequest *)req
          frame:(WebFrame *)f decisionListener:(id <WebPolicyDecisionListener>)l {
    int type = [[action objectForKey:WebActionNavigationTypeKey] intValue];
    NSURL *u = [req URL];
    NSString *scheme = [[u scheme] lowercaseString];
    if (type == WebNavigationTypeOther && ([scheme isEqual:@"about"] || [scheme length] == 0)) { [l use]; return; }
    [l ignore];
    if ([scheme isEqual:@"ppccode"]) [self handleCommand:[u resourceSpecifier]];
    else if ([scheme isEqual:@"http"] || [scheme isEqual:@"https"] || [scheme isEqual:@"mailto"]) [[NSWorkspace sharedWorkspace] openURL:u];
}

- (void)webView:(WebView *)v decidePolicyForNewWindowAction:(NSDictionary *)a request:(NSURLRequest *)r
   newFrameName:(NSString *)n decisionListener:(id <WebPolicyDecisionListener>)l {
    [l ignore];
}

- (NSArray *)webView:(WebView *)v contextMenuItemsForElement:(NSDictionary *)el defaultMenuItems:(NSArray *)items {
    NSMutableArray *keep = [NSMutableArray array];
    NSEnumerator *e = [items objectEnumerator];
    NSMenuItem *i;
    while ((i = [e nextObject])) {
        int tag = [i tag];
        if (tag == WebMenuItemTagCopy || tag == WebMenuItemTagCopyLinkToClipboard) [keep addObject:i];
    }
    return keep;
}

- (unsigned)webView:(WebView *)v dragDestinationActionMaskForDraggingInfo:(id <NSDraggingInfo>)i { return WebDragDestinationActionNone; }

/* --- input --- */

- (BOOL)textView:(NSTextView *)tv doCommandBySelector:(SEL)sel {
    if (tv == input && sel == @selector(insertNewline:)) {
        if (PCReturnSends ([[NSApp currentEvent] modifierFlags])) { [self send:nil]; return YES; }
        [input insertNewlineIgnoringFieldEditor:nil];
        return YES;
    }
    return NO;
}

- (void)clearPending {
    NSEnumerator *e = [pending objectEnumerator];
    PCPending *p;
    while ((p = [e nextObject])) [p cancel];
    [pending removeAllObjects];
    [self rebuildStrip];
}

- (void)rebuildStrip {
    NSArray *old = [[[strip subviews] copy] autorelease];
    NSEnumerator *e = [old objectEnumerator];
    NSView *v;
    while ((v = [e nextObject])) [v removeFromSuperview];
    float x = 0;
    unsigned i;
    for (i = 0; i < [pending count]; i++) {
        PCPending *p = [pending objectAtIndex:i];
        NSString *t = [[p label] stringByAppendingString:@"  x"];
        NSButton *b = [[[NSButton alloc] initWithFrame:NSMakeRect (x, 2, 10, 22)] autorelease];
        [b setBezelStyle:NSRecessedBezelStyle];
        [b setTitle:t];
        [b setFont:[NSFont systemFontOfSize:11]];
        [b setTarget:self];
        [b setAction:@selector(removeAttachment:)];
        [b setTag:i];
        NSString *tip = [p state] == PCPendingFailed ? [p error] : [p note];
        if (tip != nil) [b setToolTip:tip];
        if ([p state] == PCPendingFailed) [b setFont:[NSFont boldSystemFontOfSize:11]];
        [b sizeToFit];
        NSRect f = [b frame];
        f.size.width = MIN (f.size.width, 260);
        [b setFrame:f];
        [strip addSubview:b];
        x += f.size.width + 6;
    }
    [strip setNeedsDisplay:YES];
    [self updateControls];
}

- (void)removeAttachment:(NSButton *)b {
    int i = [b tag];
    if (i < 0 || i >= (int) [pending count]) return;
    [[pending objectAtIndex:i] cancel];
    [pending removeObjectAtIndex:i];
    [self rebuildStrip];
}

- (void)pendingChanged:(PCPending *)p {
    if ([p state] == PCPendingFailed)
        [statusLine setStringValue:[NSString stringWithFormat:@"%@: %@", [p name], [p error]]];
    [self rebuildStrip];
}

- (void)addAttachmentPaths:(NSArray *)paths {
    NSEnumerator *e = [paths objectEnumerator];
    NSString *path;
    while ((path = [e nextObject])) {
        PCPending *p = [[[PCPending alloc] initWithPath:path library:library api:[PCSettings api] delegate:self] autorelease];
        [pending addObject:p];
        [p start];
    }
    [self rebuildStrip];
}

- (void)attach:(id)sender {
    NSOpenPanel *op = [NSOpenPanel openPanel];
    [op setAllowsMultipleSelection:YES];
    [op setCanChooseDirectories:NO];
    [op setPrompt:@"Attach"];
    [op beginSheetForDirectory:nil file:nil types:nil modalForWindow:[self window] modalDelegate:self
                didEndSelector:@selector(attachPanelEnded:code:context:) contextInfo:NULL];
}

- (void)attachPanelEnded:(NSOpenPanel *)op code:(int)code context:(void *)ctx {
    if (code == NSOKButton) [self addAttachmentPaths:[op filenames]];
}

/* --- actions --- */

/* New Chat: a chat without a project (a project's row, or its menu, starts one in it) */
- (void)newChat:(id)sender { [self newChatInProject:nil]; }

- (void)newChatInProject:(PCProject *)p {
    if (chatOnly) { [[mainWin window] makeKeyAndOrderFront:nil]; [mainWin newChatInProject:p]; return; }
    PCConversation *c = [current conversation];
    if (![c isLocked] && [[c messages] count] == 0 && [library projectOf:c] == p) {
        [self reselect];
        [[self window] makeFirstResponder:input];
        return;
    }
    [self showConversation:[library newConversationInProject:p]];
    [[self window] makeFirstResponder:input];
}

/* the project the selected row belongs to, else the current chat's */
- (PCProject *)contextProject {
    int row = [table selectedRow];
    id item = row >= 0 ? [table itemAtRow:row] : nil;
    if ([item isKindOfClass:[PCProject class]]) return item;
    return [library projectOf:[current conversation]];
}

/* --- per-chat settings --- */

- (void)chatSettingChanged:(id)sender {
    PCConversation *c = [current conversation];
    NSString *m = PCSelectedValue (modelPop);
    if (![m isEqual:[c model]]) [c setModel:m];
    [c setEffort:PCSelectedValue (effortPop)];
    [c setShowThinking:[thinkBox state] == NSOnState];
    if (![c setWebTools:[webBox state] == NSOnState]) [webBox setState:[c webTools] ? NSOnState : NSOffState];
    if ([c isLocked]) [library save:c];
    [self updateHeader];
}

/* --- projects --- */

- (PCProjectWindow *)projectWindow {
    if (projectWindow == nil) projectWindow = [[PCProjectWindow alloc] initWithLibrary:library owner:self];
    return projectWindow;
}

- (void)newProject:(id)sender {
    [[self projectWindow] newProjectNamed:[NSString stringWithFormat:@"Project %u", (unsigned) [[library projects] count] + 1]];
}

/* Create Project: show it, open, with a new chat in it */
- (void)projectCreated:(PCProject *)p {
    [collapsed removeObject:[p ident]];
    [self setSidebarHidden:NO];
    [self showConversation:[library newConversationInProject:p]];
    [[self window] makeFirstResponder:input];
}

- (void)editProject:(id)sender {
    PCProject *p = [self contextProject];
    if (p != nil) [[self projectWindow] editProject:p];
}

- (void)projectsChanged {
    [self reloadList];
    [self updateHeader];
}

/* --- this chat's instructions --- */

- (void)chatInstructions:(id)sender {
    if (instrSheet == nil) {
        instrSheet = [[NSWindow alloc] initWithContentRect:NSMakeRect (0, 0, 480, 300) styleMask:NSTitledWindowMask
                                                   backing:NSBackingStoreBuffered defer:YES];
        NSView *v = [instrSheet contentView];
        PCBold (v, @"Instructions for this chat", NSMakeRect (20, 268, 400, 18));
        instrNote = PCLabel (v, @"", NSMakeRect (20, 234, 440, 30), 11);
        instrText = PCTextArea (v, NSMakeRect (20, 56, 440, 174));
        NSButton *ok = PCButton (v, @"Save", NSMakeRect (374, 14, 92, 30), self, @selector(instructionsDone:));
        [ok setKeyEquivalent:@"\r"];
        [ok setTag:1];
        NSButton *cancel = PCButton (v, @"Cancel", NSMakeRect (282, 14, 92, 30), self, @selector(instructionsDone:));
        [cancel setKeyEquivalent:@"\033"];
    }
    PCConversation *c = [current conversation];
    [instrText setString:[c currentInstructions] ?: @""];
    [instrNote setStringValue:[c isLocked] ? @"This chat has started: changes are passed to Claude with your next message, "
                                             @"and the earlier part of the chat is kept as it was."
                                           : @"Starts out with your general (and project) instructions."];
    [NSApp beginSheet:instrSheet modalForWindow:[self window] modalDelegate:nil didEndSelector:NULL contextInfo:NULL];
}

- (void)instructionsDone:(NSButton *)b {
    if ([b tag] == 1) {
        PCConversation *c = [current conversation];
        NSString *s = [instrText string];
        if (![s isEqual:[c currentInstructions]]) {
            [c setInstructions:s];
            if (![c isLocked]) {
                NSMutableDictionary *x = [NSMutableDictionary dictionaryWithDictionary:[c extra]];
                [x setObject:[NSNumber numberWithBool:YES] forKey:@"customInstructions"];
                [c setExtra:x];
            }
            if ([c isLocked]) [library save:c];
            [statusLine setStringValue:[c isLocked] ? @"New instructions go to Claude with your next message." : @""];
        }
    }
    [NSApp endSheet:instrSheet];
    [instrSheet orderOut:nil];
}

- (void)deleteChat:(id)sender {
    PCConversation *c = [current conversation];
    if (![c isLocked]) return;
    NSAlert *a = [[[NSAlert alloc] init] autorelease];
    [a setMessageText:[NSString stringWithFormat:@"Delete \"%@\"?", [c title]]];
    [a setInformativeText:@"The chat and the attachments only it uses are deleted. This can't be undone."];
    [a addButtonWithTitle:@"Delete"];
    [a addButtonWithTitle:@"Cancel"];
    [a beginSheetModalForWindow:[self window] modalDelegate:self didEndSelector:@selector(deleteEnded:code:context:) contextInfo:NULL];
}

- (void)deleteEnded:(NSAlert *)a code:(int)code context:(void *)ctx {
    if (code == NSAlertFirstButtonReturn) [self reallyDelete];
}

- (void)reallyDelete {
    PCConversation *c = [current conversation];
    [current cancel];
    [current setDelegate:nil];
    [sessions removeObjectForKey:[c ident]];
    current = nil;
    [library remove:c];
    [library cleanUpFilesKeeping:[self pendingFileIDs]];
    [self reloadList];
    PCConversation *next = nil;
    int r;
    for (r = 0; r < [table numberOfRows] && next == nil; r++)
        if ([[table itemAtRow:r] isKindOfClass:[PCConversation class]]) next = [table itemAtRow:r];
    if (chatOnly) { [[self window] close]; return; }   /* its window goes with it */
    [self showConversation:next != nil ? next : [library newConversationInProject:nil]];
}

- (NSSet *)pendingFileIDs {
    NSMutableSet *s = [NSMutableSet set];
    NSEnumerator *e = [pending objectEnumerator];
    PCPending *p;
    while ((p = [e nextObject])) if ([[p record] objectForKey:@"file_id"]) [s addObject:[[p record] objectForKey:@"file_id"]];
    if (projectWindow != nil) [s unionSet:[projectWindow draftFileIDs]];
    return s;
}

- (void)filesCleaned:(NSNotification *)n {
    unsigned k = [[[n userInfo] objectForKey:@"deleted"] count];
    if (k > 0) [statusLine setStringValue:[NSString stringWithFormat:@"Removed %u attachment%@ no chat uses any more.", k, k == 1 ? @"" : @"s"]];
}

- (BOOL)needKeyThen:(SEL)again {
    if ([PCSettings api] != nil) return NO;
    if ([keyPrompt respondsToSelector:@selector(askForKeyThen:target:)]) [keyPrompt askForKeyThen:again target:self];
    return YES;
}

/* the chat is open in the ppccode tool (or another program replying in it) */
- (BOOL)busyElsewhere {
    NSString *who = [library claimantOf:[current conversation]];
    if (who == nil) return NO;
    NSBeep ();
    [statusLine setStringValue:[NSString stringWithFormat:@"This chat is in use in %@: carry on there, or leave it there first.", who]];
    return YES;
}

/* chats (and folder settings) the ppccode tool changed while we were away */
- (void)refreshFromDisk {
    NSMutableSet *busy = [NSMutableSet set];
    NSEnumerator *e = [allSessions objectEnumerator];
    PCChatSession *s;
    while ((s = [e nextObject])) if ([s isBusy]) [busy addObject:[[s conversation] ident]];
    [[library folderAccess] reload];
    NSArray *changed = [library refreshFromDiskSkipping:busy];
    [self updateFoldersMenu];
    if ([changed count] == 0) return;
    [[NSNotificationCenter defaultCenter] postNotificationName:PCChatListChanged object:nil];
    NSMutableArray *ws = [NSMutableArray arrayWithArray:chatWindows ?: [NSArray array]];
    if (mainWin != nil) [ws addObject:mainWin];
    e = [ws objectEnumerator];
    PCMainWindow *w;
    while ((w = [e nextObject]))
        if ([changed containsObject:[[w currentSession] conversation]]) { [w renderAll]; [w updateControls]; [w updateHeader]; }
}

- (void)send:(id)sender {
    if ([current isBusy] || [self busyElsewhere]) return;
    NSString *text = [[input string] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSMutableArray *ready = [NSMutableArray array], *att = [NSMutableArray array];
    NSEnumerator *e = [pending objectEnumerator];
    PCPending *p;
    while ((p = [e nextObject])) {
        if ([p state] == PCPendingPreparing || [p state] == PCPendingUploading) { NSBeep (); return; }
        if ([p state] != PCPendingReady) continue;
        [ready addObject:[p record]];
        NSMutableDictionary *a = [NSMutableDictionary dictionaryWithObjectsAndKeys:[p name], @"name",
            [[p record] objectForKey:@"kind"], @"kind", [[p record] objectForKey:@"file_id"], @"file_id", nil];
        if ([p note]) [a setObject:[p note] forKey:@"note"];
        [att addObject:a];
    }
    if ([text length] == 0 && [ready count] == 0) { NSBeep (); return; }
    if ([self needKeyThen:@selector(send:)]) return;
    PCConversation *c = [current conversation];
    if (![c isLocked]) {
        /* an unsent chat takes its project's (or the general) instructions and files as they are now */
        PCProject *pr = [library projectOf:c];
        [c setPreambleFiles:pr != nil ? [pr files] : nil];
        if (![[[c extra] objectForKey:@"customInstructions"] boolValue])
            [c setInstructions:PCCombinedInstructions ([PCSettings instructions], [pr instructions])];
        NSString *t = [[text componentsSeparatedByString:@"\n"] objectAtIndex:0];
        if ([t length] == 0) t = [[att objectAtIndex:0] objectForKey:@"name"];
        if ([t length] > 60) t = [[t substringToIndex:57] stringByAppendingString:@"..."];
        if (![[[c extra] objectForKey:@"customTitle"] boolValue]) [c setTitle:t];
    }
    [self refreshFoldersBeforeSending:c];
    PCMessage *m = [c appendUserContent:PCUserContent (text, ready)];
    if ([att count] > 0) [[m meta] setObject:att forKey:@"attachments"];
    [library save:c];
    [input setString:@""];
    [pending removeAllObjects];
    [self rebuildStrip];
    [current startWithAPI:[PCSettings api]];
}

- (void)stop:(id)sender { [current cancel]; }

- (void)retry:(id)sender {
    if ([current isBusy] || ![[current conversation] awaitingReply] || [self busyElsewhere]) return;
    if ([self needKeyThen:@selector(retry:)]) return;
    [current startWithAPI:[PCSettings api]];
}

/* the messages after the last user message */
- (PCMessage *)firstReplyAfterLastUser {
    NSArray *ms = [[current conversation] messages];
    int i, lastUser = -1;
    for (i = 0; i < (int) [ms count]; i++)   /* (tool results aren't the user's messages) */
        if ([[[ms objectAtIndex:i] role] isEqual:@"user"] && ![[[[ms objectAtIndex:i] meta] objectForKey:@"toolResults"] boolValue]) lastUser = i;
    for (i = lastUser + 1; i < (int) [ms count]; i++)
        if ([[[ms objectAtIndex:i] role] isEqual:@"assistant"]) return [ms objectAtIndex:i];
    return nil;
}

- (void)regenerate:(id)sender {
    if ([current isBusy] || [self busyElsewhere]) return;
    PCMessage *r = [self firstReplyAfterLastUser];
    if (r == nil) return;
    if ([self needKeyThen:@selector(regenerate:)]) return;
    [[current conversation] truncateToMessage:r];   /* cutting the tail keeps the rest valid */
    [library save:[current conversation]];
    [current startWithAPI:[PCSettings api]];
}

- (void)editLast:(id)sender {
    if ([current isBusy] || [self busyElsewhere]) return;
    NSArray *ms = [[current conversation] messages];
    int i;
    for (i = (int) [ms count] - 1; i >= 0; i--) {
        PCMessage *m = [ms objectAtIndex:i];
        if (![[m role] isEqual:@"user"] || [[[m meta] objectForKey:@"toolResults"] boolValue]) continue;
        [input setString:[m text]];
        [self clearPending];
        NSArray *att = [[m meta] objectForKey:@"attachments"];
        NSEnumerator *e = [att objectEnumerator];
        NSDictionary *a;
        while ((a = [e nextObject])) {
            NSDictionary *rec = [[library files] recordForFileID:[a objectForKey:@"file_id"]];
            NSMutableDictionary *r = [NSMutableDictionary dictionaryWithDictionary:rec ?: a];
            [r setObject:[a objectForKey:@"name"] forKey:@"originalName"];
            if ([r objectForKey:@"kind"] == nil) [r setObject:[a objectForKey:@"kind"] forKey:@"kind"];
            [pending addObject:[[[PCPending alloc] initWithRecord:r delegate:self] autorelease]];
        }
        [[current conversation] truncateToMessage:m];
        [library save:[current conversation]];
        [current clearError];
        [self rebuildStrip];
        [self renderAll];
        [[self window] makeFirstResponder:input];
        return;
    }
}

- (BOOL)validateMenuItem:(NSMenuItem *)item {
    SEL a = [item action];
    BOOL busy = [current isBusy];
    if (a == @selector(stop:)) return busy;
    if (a == @selector(send:)) return !busy;
    if (a == @selector(regenerate:)) return !busy && [self firstReplyAfterLastUser] != nil;
    if (a == @selector(deleteChat:)) return [[current conversation] isLocked];
    if (a == @selector(editProject:)) return [self contextProject] != nil;
    if (a == @selector(toggleSidebar:)) { [item setTitle:[self sidebarHidden] ? @"Show Sidebar" : @"Hide Sidebar"]; return !chatOnly; }
    if (a == @selector(renameCurrentChat:)) return current != nil;
    if (a == @selector(findNext:) || a == @selector(findPrevious:)) return [query length] > 0;
    return YES;
}
@end
