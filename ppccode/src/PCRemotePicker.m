#import "PCRemotePicker.h"
#import "PCUI.h"

@implementation PCRemotePicker

- (void)dealloc { [sheet release]; [entries release]; [conn release]; [spec release]; [super dealloc]; }

- (void)build {
    sheet = [[NSWindow alloc] initWithContentRect:NSMakeRect (0, 0, 520, 400) styleMask:NSTitledWindowMask backing:NSBackingStoreBuffered defer:YES];
    NSView *v = [sheet contentView];
    PCBold (v, @"Share a folder on another machine", NSMakeRect (20, 366, 480, 18));
    PCLabel (v, @"Machine:", NSMakeRect (20, 332, 70, 18), 13);
    machine = [[[NSComboBox alloc] initWithFrame:NSMakeRect (92, 328, 300, 26)] autorelease];
    [machine setCompletes:YES];
    [v addSubview:machine];
    NSButton *c = PCButton (v, @"Connect", NSMakeRect (398, 326, 108, 30), self, @selector(connect:));
    [c setKeyEquivalent:@"\r"];
    status = PCLabel (v, @"A host from your ~/.ssh/config, or user@host (add :port if it isn't 22).", NSMakeRect (20, 300, 480, 18), 11);
    PCLabel (v, @"Folder:", NSMakeRect (20, 270, 70, 18), 13);
    path = [[[NSTextField alloc] initWithFrame:NSMakeRect (92, 266, 302, 22)] autorelease];
    [path setTarget:self];
    [path setAction:@selector(pathEntered:)];
    [v addSubview:path];
    upButton = PCButton (v, @"Up", NSMakeRect (398, 262, 108, 30), self, @selector(up:));
    NSScrollView *sv = [[[NSScrollView alloc] initWithFrame:NSMakeRect (20, 56, 480, 200)] autorelease];
    [sv setHasVerticalScroller:YES];
    [sv setBorderType:NSBezelBorder];
    table = [[[NSTableView alloc] initWithFrame:[[sv contentView] bounds]] autorelease];
    NSTableColumn *col = [[[NSTableColumn alloc] initWithIdentifier:@"name"] autorelease];
    [[col headerCell] setStringValue:@"Folders (double-click to open)"];
    [col setWidth:460];
    [col setEditable:NO];
    [table addTableColumn:col];
    [table setDataSource:self];
    [table setTarget:self];
    [table setDoubleAction:@selector(openRow:)];
    [sv setDocumentView:table];
    [v addSubview:sv];
    shareButton = PCButton (v, @"Share This Folder", NSMakeRect (346, 12, 160, 30), self, @selector(share:));
    NSButton *no = PCButton (v, @"Cancel", NSMakeRect (254, 12, 92, 30), self, @selector(cancel:));
    [no setKeyEquivalent:@"\033"];
}

- (void)enable {
    BOOL on = conn != nil;
    [path setEnabled:on]; [upButton setEnabled:on]; [shareButton setEnabled:on]; [table setEnabled:on];
}

- (void)pickForWindow:(NSWindow *)w delegate:(id)d {
    delegate = d;
    parent = w;
    if (sheet == nil) [self build];
    [machine removeAllItems];
    NSMutableArray *names = [NSMutableArray arrayWithArray:[[NSUserDefaults standardUserDefaults] arrayForKey:@"RemoteMachines"] ?: [NSArray array]];
    NSEnumerator *e = [[PCSSHTarget configuredHosts] objectEnumerator];
    NSString *h;
    while ((h = [e nextObject])) if (![names containsObject:h]) [names addObject:h];
    [machine addItemsWithObjectValues:names];
    if ([names count] > 0 && [[machine stringValue] length] == 0) [machine setStringValue:[names objectAtIndex:0]];
    [conn release]; conn = nil;
    [entries release]; entries = [[NSArray alloc] init];
    [path setStringValue:@""];
    [table reloadData];
    [self enable];
    [NSApp beginSheet:sheet modalForWindow:w modalDelegate:nil didEndSelector:NULL contextInfo:NULL];
    [sheet makeFirstResponder:machine];
}

- (void)close { [NSApp endSheet:sheet]; [sheet orderOut:nil]; }
- (void)cancel:(id)sender { [self close]; }

- (void)list:(NSString *)p {
    NSArray *all = [conn list:p];
    if (all == nil) { NSBeep (); [status setStringValue:[NSString stringWithFormat:@"Can't open %@ there.", p]]; return; }
    NSMutableArray *dirs = [NSMutableArray array];
    NSEnumerator *e = [all objectEnumerator];
    NSDictionary *d;
    while ((d = [e nextObject]))
        if ([[d objectForKey:@"isDir"] boolValue] && ![[d objectForKey:@"name"] hasPrefix:@"."]) [dirs addObject:[d objectForKey:@"name"]];
    [entries release];
    entries = [dirs copy];
    [path setStringValue:p];
    [table reloadData];
    [table deselectAll:nil];   /* a row left selected from the last folder would be shared instead */
    NSString *sys = [conn system];
    NSRange b = [sys rangeOfString:@", GNU bash"];   /* the line has room for the system, not the shell */
    [status setStringValue:[NSString stringWithFormat:@"Connected to %@: %@", spec, b.location != NSNotFound ? [sys substringToIndex:b.location] : sys]];
}

- (void)goTo:(NSString *)p {
    if (conn == nil) return;
    if (![p hasPrefix:@"/"]) p = [[path stringValue] stringByAppendingPathComponent:p];
    NSString *r = [conn realpath:p];
    if (r == nil) { NSBeep (); [status setStringValue:[NSString stringWithFormat:@"There's no folder %@ there.", p]]; return; }
    [self list:r];
}

- (void)connect:(id)sender {
    NSString *m = [[machine stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    if ([m length] == 0) { NSBeep (); return; }
    [status setStringValue:[NSString stringWithFormat:@"Connecting to %@...", m]];
    [status display];
    NSString *err = nil;
    PCSSHConnection *c = [[PCSSHPool sharedPool] connectionTo:m error:&err];
    [conn release];
    conn = [c retain];
    [spec release];
    spec = [m copy];
    [self enable];
    if (c == nil) { [status setStringValue:err ?: @"Couldn't connect."]; return; }
    NSMutableArray *recent = [NSMutableArray arrayWithArray:[[NSUserDefaults standardUserDefaults] arrayForKey:@"RemoteMachines"] ?: [NSArray array]];
    [recent removeObject:m];
    [recent insertObject:m atIndex:0];
    [[NSUserDefaults standardUserDefaults] setObject:[recent subarrayWithRange:NSMakeRange (0, MIN (10u, [recent count]))] forKey:@"RemoteMachines"];
    [self list:[conn realpath:@"."] ?: @"/"];   /* your home folder there */
    [sheet makeFirstResponder:table];
}

- (void)pathEntered:(id)sender { [self goTo:[path stringValue]]; }
- (void)up:(id)sender { if ([[path stringValue] length] > 1) [self goTo:[[path stringValue] stringByDeletingLastPathComponent]]; }
- (void)openRow:(id)sender {
    int r = [table clickedRow];
    if (r >= 0 && r < (int) [entries count]) [self goTo:[entries objectAtIndex:r]];
}

- (void)share:(id)sender {
    if (conn == nil) return;
    NSString *p = [path stringValue];
    int sel = [table selectedRow];   /* a selected folder in the list is the one meant */
    if (sel >= 0 && sel < (int) [entries count]) p = [p stringByAppendingPathComponent:[entries objectAtIndex:sel]];
    NSString *r = [conn realpath:p];
    if (r == nil) { NSBeep (); return; }
    [self close];
    if ([delegate respondsToSelector:@selector(remotePicker:picked:system:)])
        [delegate remotePicker:self picked:PCRemoteURL (spec, r) system:[conn system]];
}

- (int)numberOfRowsInTableView:(NSTableView *)t { return [entries count]; }
- (id)tableView:(NSTableView *)t objectValueForTableColumn:(NSTableColumn *)c row:(int)r { return [entries objectAtIndex:r]; }

/* uitest */
- (NSWindow *)sheetT { return sheet; }
- (void)setMachineForTest:(NSString *)m { [machine setStringValue:m]; }
- (NSArray *)entriesT { return entries; }
- (NSString *)pathT { return [path stringValue]; }
- (NSString *)statusT { return [status stringValue]; }
@end
