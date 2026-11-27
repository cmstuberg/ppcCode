#import "PCFoldersWindow.h"
#import "PCUI.h"

/* the popup's rows, in order */
static PCCommandsMode modeAt (int i) { return i == 1 ? PCCommandsAlways : (i == 2 ? PCCommandsNever : PCCommandsAsk); }
static int rowOf (PCCommandsMode m) { return m == PCCommandsAlways ? 1 : (m == PCCommandsNever ? 2 : 0); }

@implementation PCFoldersWindow

- (id)initWithLibrary:(PCLibrary *)l owner:(id)o {
    NSWindow *w = [[[NSWindow alloc] initWithContentRect:NSMakeRect (0, 0, 620, 320)
        styleMask:NSTitledWindowMask | NSClosableWindowMask | NSResizableWindowMask backing:NSBackingStoreBuffered defer:YES] autorelease];
    if (!(self = [super initWithWindow:w])) return nil;
    library = [l retain];
    owner = o;
    [w setTitle:@"Shared Folders"];
    [w setMinSize:NSMakeSize (480, 220)];
    NSView *v = [w contentView];
    NSTextField *info = PCLabel (v, @"Folders on this Mac that Claude can work in, in the chats you share them with. Claude can always look "
                                 "at everything inside. Changes apply right away; Claude is told with your next message.",
                                 NSMakeRect (20, 272, 580, 32), 11);
    [[info cell] setWraps:YES];
    [info setAutoresizingMask:NSViewWidthSizable | NSViewMinYMargin];

    NSScrollView *sv = [[[NSScrollView alloc] initWithFrame:NSMakeRect (20, 54, 580, 210)] autorelease];
    [sv setHasVerticalScroller:YES];
    [sv setBorderType:NSBezelBorder];
    [sv setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    table = [[[NSTableView alloc] initWithFrame:[[sv contentView] bounds]] autorelease];
    [table setRowHeight:22];
    [table setUsesAlternatingRowBackgroundColors:YES];
    NSTableColumn *c = [[[NSTableColumn alloc] initWithIdentifier:@"path"] autorelease];
    [[c headerCell] setStringValue:@"Folder"];
    [c setWidth:310];
    [c setEditable:NO];
    [[c dataCell] setLineBreakMode:NSLineBreakByTruncatingMiddle];
    [table addTableColumn:c];
    c = [[[NSTableColumn alloc] initWithIdentifier:@"write"] autorelease];
    [[c headerCell] setStringValue:@"Can change files"];
    [c setWidth:110];
    NSButtonCell *cb = [[[NSButtonCell alloc] init] autorelease];
    [cb setButtonType:NSSwitchButton];
    [cb setTitle:@""];
    [c setDataCell:cb];
    [table addTableColumn:c];
    c = [[[NSTableColumn alloc] initWithIdentifier:@"commands"] autorelease];
    [[c headerCell] setStringValue:@"Shell commands"];
    [c setWidth:140];
    NSPopUpButtonCell *pc = [[[NSPopUpButtonCell alloc] initTextCell:@"" pullsDown:NO] autorelease];
    [pc setBordered:NO];
    [pc addItemsWithTitles:[NSArray arrayWithObjects:@"Ask me each time", @"Always allow", @"Don't allow", nil]];
    [pc setControlSize:NSSmallControlSize];
    [pc setFont:[NSFont systemFontOfSize:[NSFont smallSystemFontSize]]];
    [c setDataCell:pc];
    [table addTableColumn:c];
    [table setDataSource:self];
    [table setDelegate:self];
    [sv setDocumentView:table];
    [v addSubview:sv];
    empty = PCLabel (v, @"No folders are shared yet. Use Share a Folder, or Chat > Share a Folder in a chat.",
                     NSMakeRect (40, 150, 540, 18), 12);
    [empty setAlignment:NSCenterTextAlignment];
    [empty setTextColor:[NSColor grayColor]];
    [empty setAutoresizingMask:NSViewWidthSizable | NSViewMinYMargin | NSViewMaxYMargin];

    NSButton *add = PCButton (v, @"Share a Folder...", NSMakeRect (14, 12, 150, 30), self, @selector(add:));
    [add setAutoresizingMask:NSViewMaxXMargin | NSViewMaxYMargin];
    NSButton *addR = PCButton (v, @"Remote...", NSMakeRect (166, 12, 96, 30), self, @selector(addRemote:));
    [addR setAutoresizingMask:NSViewMaxXMargin | NSViewMaxYMargin];
    [addR setToolTip:@"Share a folder on another machine (over SSH)"];
    removeButton = PCButton (v, @"Stop Sharing", NSMakeRect (264, 12, 124, 30), self, @selector(remove:));
    [removeButton setAutoresizingMask:NSViewMaxXMargin | NSViewMaxYMargin];
    NSButton *done = PCButton (v, @"Done", NSMakeRect (514, 12, 92, 30), self, @selector(done:));
    [done setKeyEquivalent:@"\r"];
    [done setAutoresizingMask:NSViewMinXMargin | NSViewMaxYMargin];
    [w center];
    [w setFrameAutosaveName:@"ppcCodeSharedFolders"];   /* after the views exist */
    [self refresh];
    return self;
}

- (void)dealloc { [library release]; [super dealloc]; }

- (NSArray *)grants { return [[library folderAccess] grants]; }

- (void)refresh {
    [table reloadData];
    BOOL any = [[self grants] count] > 0;
    [empty setHidden:any];
    [removeButton setEnabled:any && [table selectedRow] >= 0];
}

- (void)showWindow:(id)sender { [[library folderAccess] reload]; [self refresh]; [super showWindow:sender]; }
- (void)tableViewSelectionDidChange:(NSNotification *)n { [self refresh]; }

- (int)numberOfRowsInTableView:(NSTableView *)t { return [[self grants] count]; }

- (id)tableView:(NSTableView *)t objectValueForTableColumn:(NSTableColumn *)col row:(int)r {
    PCFolderGrant *g = [[self grants] objectAtIndex:r];
    NSString *k = [col identifier];
    if ([k isEqual:@"path"]) return [g isRemote] ? [g displayPath] : [[g path] stringByAbbreviatingWithTildeInPath];
    if ([k isEqual:@"write"]) return [NSNumber numberWithBool:[g canWrite]];
    return [NSNumber numberWithInt:rowOf ([g commands])];
}

- (void)changed {
    [[library folderAccess] save];
    if ([owner respondsToSelector:@selector(foldersChanged)]) [owner performSelector:@selector(foldersChanged)];
    [self refresh];
}

- (void)tableView:(NSTableView *)t setObjectValue:(id)v forTableColumn:(NSTableColumn *)col row:(int)r {
    PCFolderGrant *g = [[self grants] objectAtIndex:r];
    if ([[col identifier] isEqual:@"write"]) [g setCanWrite:[v boolValue]];
    else if ([[col identifier] isEqual:@"commands"]) [g setCommands:modeAt ([v intValue])];
    [self changed];
}

- (void)add:(id)sender { if ([owner respondsToSelector:@selector(shareFolder:)]) [owner performSelector:@selector(shareFolder:) withObject:self]; [self refresh]; }

- (void)addRemote:(id)sender { if ([owner respondsToSelector:@selector(shareRemoteFolder:)]) [owner performSelector:@selector(shareRemoteFolder:) withObject:self]; }

- (void)remove:(id)sender {
    int r = [table selectedRow];
    if (r >= 0) [self stopSharingRow:r];
}

- (void)done:(id)sender { [[self window] performClose:nil]; }

/* uitest */
- (int)rowCount { return [[self grants] count]; }
- (NSString *)pathAtRow:(int)r { return [[[self grants] objectAtIndex:r] path]; }
- (void)setWrite:(BOOL)w row:(int)r { [self tableView:table setObjectValue:[NSNumber numberWithBool:w] forTableColumn:[table tableColumnWithIdentifier:@"write"] row:r]; }
- (void)setCommands:(PCCommandsMode)c row:(int)r { [self tableView:table setObjectValue:[NSNumber numberWithInt:rowOf (c)] forTableColumn:[table tableColumnWithIdentifier:@"commands"] row:r]; }
- (void)stopSharingRow:(int)r {
    [[library folderAccess] revokeFolder:[[[self grants] objectAtIndex:r] path]];
    [self changed];
}
@end
