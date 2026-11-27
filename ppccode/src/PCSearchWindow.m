#import "PCSearchWindow.h"

@interface PCSearchWindow (Private)
- (void)openRow:(int)row;
@end

@implementation PCSearchWindow

- (id)initWithSource:(id <PCSearchSource>)s {
    const float W = 620, H = 460;
    NSWindow *w = [[[NSWindow alloc] initWithContentRect:NSMakeRect (0, 0, W, H)
        styleMask:NSTitledWindowMask | NSClosableWindowMask | NSResizableWindowMask backing:NSBackingStoreBuffered defer:YES] autorelease];
    if (!(self = [super initWithWindow:w])) return nil;
    source = s;
    [w setTitle:@"Search Chats"];
    [w setContentMinSize:NSMakeSize (400, 260)];
    NSView *v = [w contentView];

    field = [[NSSearchField alloc] initWithFrame:NSMakeRect (16, H - 42, W - 32, 26)];
    [field setFont:[NSFont systemFontOfSize:14]];
    [[field cell] setPlaceholderString:@"Search chats, attachments and projects"];
    [[field cell] setSendsWholeSearchString:NO];
    [field setTarget:self];
    [field setAction:@selector(searchChanged:)];
    [field setDelegate:self];
    [field setAutoresizingMask:NSViewWidthSizable | NSViewMinYMargin];
    [v addSubview:field];

    NSScrollView *sv = [[[NSScrollView alloc] initWithFrame:NSMakeRect (16, 16, W - 32, H - 42 - 12 - 16)] autorelease];
    [sv setHasVerticalScroller:YES];
    [sv setBorderType:NSBezelBorder];
    [sv setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    table = [[NSTableView alloc] initWithFrame:[[sv contentView] bounds]];
    NSTableColumn *col = [[[NSTableColumn alloc] initWithIdentifier:@"chat"] autorelease];
    [col setWidth:W - 40];
    [col setResizingMask:NSTableColumnAutoresizingMask];
    [[col dataCell] setWraps:YES];
    [col setEditable:NO];
    [table addTableColumn:col];
    [table setHeaderView:nil];
    [table setRowHeight:50];
    [table setColumnAutoresizingStyle:NSTableViewUniformColumnAutoresizingStyle];
    [table setDataSource:self];
    [table setDelegate:self];
    [table setTarget:self];
    [table setDoubleAction:@selector(tableDoubleClicked:)];
    [sv setDocumentView:table];
    [v addSubview:sv];

    empty = [[[NSTextField alloc] initWithFrame:NSMakeRect (16, H / 2, W - 32, 20)] autorelease];
    [empty setBezeled:NO]; [empty setDrawsBackground:NO]; [empty setEditable:NO]; [empty setSelectable:NO];
    [empty setAlignment:NSCenterTextAlignment];
    [empty setTextColor:[NSColor grayColor]];
    [empty setStringValue:@"No chats match."];
    [empty setAutoresizingMask:NSViewWidthSizable | NSViewMinYMargin | NSViewMaxYMargin];
    [empty setHidden:YES];
    [v addSubview:empty];
    [w center];
    [w setFrameAutosaveName:@"ppcCodeSearch"];   /* after the views exist */
    return self;
}

- (void)dealloc { [table release]; [field release]; [results release]; [query release]; [super dealloc]; }

- (void)refresh {
    NSString *q = [[field stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    [query release];
    query = [q length] > 0 ? [q copy] : nil;
    [results release];
    results = [[source chatsMatching:query] retain];
    [table reloadData];
    if ([results count] > 0) [table selectRow:0 byExtendingSelection:NO];
    [empty setHidden:[results count] > 0 || query == nil];
}

- (void)showSearch {
    [self showWindow:nil];
    [[self window] makeFirstResponder:field];
    [field selectText:nil];
    [self refresh];
}

- (void)searchChanged:(id)sender { [self refresh]; }

/* --- the results --- */

- (int)numberOfRowsInTableView:(NSTableView *)t { return [results count]; }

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

- (id)tableView:(NSTableView *)t objectValueForTableColumn:(NSTableColumn *)col row:(int)row {
    id item = [results objectAtIndex:row];
    if ([item isKindOfClass:[PCProject class]]) {
        NSMutableAttributedString *a = [[[NSMutableAttributedString alloc] initWithString:[item name]
            attributes:attrs ([NSFont boldSystemFontOfSize:13], [NSColor blackColor])] autorelease];
        NSString *sub = [NSString stringWithFormat:@"\nProject - %u file%@", (unsigned) [[item files] count], [[item files] count] == 1 ? @"" : @"s"];
        NSString *snip = query != nil ? [source snippetFor:item query:query] : nil;
        if (snip != nil) sub = [sub stringByAppendingFormat:@"\n%@", snip];
        [a appendAttributedString:[[[NSAttributedString alloc] initWithString:sub
            attributes:attrs ([NSFont systemFontOfSize:11], [NSColor grayColor])] autorelease]];
        return a;
    }
    PCConversation *c = item;
    NSMutableAttributedString *a = [[[NSMutableAttributedString alloc] initWithString:[c title]
        attributes:attrs ([NSFont boldSystemFontOfSize:13], [NSColor blackColor])] autorelease];
    NSString *when = [[c modified] descriptionWithCalendarFormat:@"%b %e, %Y %H:%M" timeZone:nil locale:nil];
    NSString *p = [source projectNameOf:c];
    NSString *sub = p != nil ? [NSString stringWithFormat:@"\n%@ - %@", p, when] : [NSString stringWithFormat:@"\n%@", when];
    NSString *snip = query != nil ? [source snippetFor:c query:query] : nil;
    if (snip != nil) sub = [sub stringByAppendingFormat:@"\n%@", snip];
    [a appendAttributedString:[[[NSAttributedString alloc] initWithString:sub
        attributes:attrs ([NSFont systemFontOfSize:11], [NSColor grayColor])] autorelease]];
    return a;
}

- (BOOL)tableView:(NSTableView *)t shouldEditTableColumn:(NSTableColumn *)col row:(int)row { return NO; }

- (void)openRow:(int)row {
    if (row < 0 || row >= (int) [results count]) { NSBeep (); return; }
    id c = [[[results objectAtIndex:row] retain] autorelease];
    NSString *q = [[query retain] autorelease];
    [[self window] orderOut:nil];
    [source openSearchResult:c query:q];
}

- (void)tableDoubleClicked:(id)sender { [self openRow:[table clickedRow]]; }

/* Return opens the selected result, Up/Down move through them, Esc clears, then closes */
- (BOOL)control:(NSControl *)c textView:(NSTextView *)tv doCommandBySelector:(SEL)cmd {
    int row = [table selectedRow], n = [results count];
    if (cmd == @selector(insertNewline:)) { [self openRow:row >= 0 ? row : 0]; return YES; }
    if (cmd == @selector(moveDown:) && n > 0) { [table selectRow:MIN (row + 1, n - 1) byExtendingSelection:NO]; [table scrollRowToVisible:[table selectedRow]]; return YES; }
    if (cmd == @selector(moveUp:) && n > 0) { [table selectRow:MAX (row - 1, 0) byExtendingSelection:NO]; [table scrollRowToVisible:[table selectedRow]]; return YES; }
    if (cmd == @selector(cancelOperation:)) {
        if ([[field stringValue] length] > 0) { [field setStringValue:@""]; [self refresh]; }
        else [[self window] orderOut:nil];
        return YES;
    }
    return NO;
}

- (void)keyDown:(NSEvent *)e {
    NSString *k = [e charactersIgnoringModifiers];
    if ([k length] == 1 && [k characterAtIndex:0] == '\r') { [self openRow:[table selectedRow]]; return; }
    if ([k length] == 1 && [k characterAtIndex:0] == 27) { [[self window] orderOut:nil]; return; }
    [super keyDown:e];
}

/* uitest */
- (void)setQueryForTest:(NSString *)q { [field setStringValue:q]; [self refresh]; }
- (NSArray *)results { return results; }
- (NSString *)resultText:(int)row { return [[self tableView:table objectValueForTableColumn:nil row:row] string]; }
- (void)openResultForTest:(int)row { [self openRow:row]; }
- (BOOL)showsNoMatches { return ![empty isHidden]; }
@end
