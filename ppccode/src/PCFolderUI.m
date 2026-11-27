#import "PCFolderUI.h"
#import "PCFoldersWindow.h"
#import "PCUI.h"
#import "PCSSH.h"
#import "PCRemotePicker.h"

/* "site" or "site on mini" */
static NSString *folderName (NSString *path) {
    NSString *spec = nil;
    return PCSplitRemote (path, &spec, NULL) ? [NSString stringWithFormat:@"%@ on %@", [path lastPathComponent], spec] : [path lastPathComponent];
}

static NSString *describe (NSDictionary *state) {
    NSString *c = [state objectForKey:@"commands"];
    return [NSString stringWithFormat:@"%@: %@, %@", folderName ([state objectForKey:@"path"]),
            [[state objectForKey:@"write"] boolValue] ? @"read & write" : @"read only",
            [c isEqual:@"Always"] ? @"runs commands" : ([c isEqual:@"Never"] ? @"no commands" : @"asks before commands")];
}

@interface PCMainWindow (FoldersPrivate)
- (void)addFolderToChat:(NSString *)path;
- (void)setChatFolders:(NSArray *)paths;
- (void)askNextShare;
- (void)askNextApproval;
@end

@implementation PCMainWindow (Folders)

- (void)buildFolderControls {
    foldersPop = [[NSPopUpButton alloc] initWithFrame:NSMakeRect (518, 4, 96, 24) pullsDown:YES];
    [[foldersPop cell] setControlSize:NSSmallControlSize];
    [foldersPop setFont:[NSFont systemFontOfSize:[NSFont smallSystemFontSize]]];
    [[foldersPop cell] setArrowPosition:NSPopUpArrowAtBottom];
    [foldersPop setAutoresizingMask:NSViewMaxXMargin];
    [bottomBar addSubview:foldersPop];
    [self updateFoldersMenu];
}

- (void)updateFoldersMenu {
    PCConversation *c = [current conversation];
    NSArray *states = c != nil ? [library folderStatesFor:[library folderPathsFor:c]] : [NSArray array];
    NSArray *fromProject = c != nil ? [library projectFolderPathsFor:c] : [NSArray array];
    NSMenu *m = [[[NSMenu alloc] initWithTitle:@""] autorelease];
    [m addItemWithTitle:[states count] > 0 ? [NSString stringWithFormat:@"Folders (%u)", (unsigned) [states count]] : @"Folders"
                 action:NULL keyEquivalent:@""];
    NSMutableArray *shown = [NSMutableArray array];
    NSEnumerator *se = [states objectEnumerator];
    NSDictionary *st;
    while ((st = [se nextObject])) [shown addObject:PCRemoteDisplay ([st objectForKey:@"path"])];
    [foldersPop setToolTip:[states count] == 0 ? @"Folders Claude can work in, in this chat: none shared"
                          : [@"Shared with Claude in this chat: " stringByAppendingString:[shown componentsJoinedByString:@", "]]];
    if ([states count] == 0) [[m addItemWithTitle:@"No folders shared in this chat" action:NULL keyEquivalent:@""] setEnabled:NO];
    NSEnumerator *e = [states objectEnumerator];
    NSDictionary *s;
    while ((s = [e nextObject])) {
        BOOL proj = [fromProject containsObject:[s objectForKey:@"path"]];
        NSMenuItem *i = [m addItemWithTitle:[describe (s) stringByAppendingString:proj ? @" (project)" : @""] action:NULL keyEquivalent:@""];
        [i setEnabled:NO];
        [i setToolTip:PCRemoteDisplay ([s objectForKey:@"path"])];
    }
    [m addItem:[NSMenuItem separatorItem]];
    NSMenuItem *i = [m addItemWithTitle:@"Share a Folder..." action:@selector(shareFolder:) keyEquivalent:@""];
    [i setTarget:self];
    i = [m addItemWithTitle:@"Share a Remote Folder..." action:@selector(shareRemoteFolder:) keyEquivalent:@""];
    [i setTarget:self];
    if ([states count] > [fromProject count]) {   /* the project's folders go with the project */
        NSMenu *stop = [[[NSMenu alloc] initWithTitle:@""] autorelease];
        e = [states objectEnumerator];
        while ((s = [e nextObject])) {
            if ([fromProject containsObject:[s objectForKey:@"path"]]) continue;
            NSMenuItem *x = [stop addItemWithTitle:folderName ([s objectForKey:@"path"]) action:@selector(stopSharingFolder:) keyEquivalent:@""];
            [x setTarget:self];
            [x setRepresentedObject:[s objectForKey:@"path"]];
        }
        [[m addItemWithTitle:@"Stop Sharing" action:NULL keyEquivalent:@""] setSubmenu:stop];
    }
    i = [m addItemWithTitle:@"Shared Folders..." action:@selector(showSharedFolders:) keyEquivalent:@""];
    [i setTarget:self];
    [foldersPop setMenu:m];
    [foldersPop setEnabled:![current isBusy]];
}

- (void)setChatFolders:(NSArray *)paths {
    PCConversation *c = [current conversation];
    [c setFolders:[library folderStatesFor:paths]];
    [library applyProjectFolders:c];   /* + the project's */
    if ([[c messages] count] > 0) [library save:c];
    [self updateFoldersMenu];
}

- (void)refreshFoldersBeforeSending:(PCConversation *)c {
    /* settings changed since (or a folder no longer shared at all), the project's folders:
     * Claude hears with this message */
    [library applyProjectFolders:c];
}

- (void)shareFolder:(id)sender {
    NSOpenPanel *p = [NSOpenPanel openPanel];
    [p setCanChooseDirectories:YES];
    [p setCanChooseFiles:NO];
    [p setAllowsMultipleSelection:YES];
    [p setPrompt:@"Share"];
    [p setTitle:@"Share a Folder with Claude"];
    if ([p runModalForDirectory:nil file:nil types:nil] != NSOKButton) return;
    [self shareFolderPaths:[p filenames]];
}

/* --- asking before a folder is shared the first time --- */

- (void)buildShareSheet {
    shareSheet = [[NSWindow alloc] initWithContentRect:NSMakeRect (0, 0, 460, 210) styleMask:NSTitledWindowMask
                                               backing:NSBackingStoreBuffered defer:YES];
    NSView *v = [shareSheet contentView];
    shareTitle = PCBold (v, @"", NSMakeRect (20, 176, 420, 18));
    sharePath = PCLabel (v, @"", NSMakeRect (20, 140, 420, 32), 11);
    [[sharePath cell] setWraps:YES];
    shareWrite = PCCheckbox (v, @"Claude can change files in it (create and edit)", NSMakeRect (20, 112, 420, 20), nil, NULL);
    PCLabel (v, @"Shell commands:", NSMakeRect (20, 84, 130, 18), 13);
    shareCommands = PCPopUp (v, NSMakeRect (150, 78, 200, 26),
        [NSArray arrayWithObjects:@"Ask me each time", @"Always allow", @"Don't allow", nil],
        [NSArray arrayWithObjects:[NSNumber numberWithInt:PCCommandsAsk], [NSNumber numberWithInt:PCCommandsAlways], [NSNumber numberWithInt:PCCommandsNever], nil], nil, NULL);
    PCLabel (v, @"Claude can always look at everything in the folder. You can change this later in Shared Folders.",
             NSMakeRect (20, 46, 420, 28), 11);
    NSButton *ok = PCButton (v, @"Share", NSMakeRect (354, 10, 92, 30), self, @selector(shareSheetDone:));
    [ok setTag:1];
    [ok setKeyEquivalent:@"\r"];
    NSButton *no = PCButton (v, @"Cancel", NSMakeRect (262, 10, 92, 30), self, @selector(shareSheetDone:));
    [no setKeyEquivalent:@"\033"];
}

/* Share a folder (a local path or an ssh:// address, resolved): asked the first time
 * (a sheet on `w`), then [target action:<the folder's path>]. Already shared: at once. */
- (void)askToShare:(NSString *)path system:(NSString *)system onWindow:(NSWindow *)w then:(id)target action:(SEL)action {
    PCFolderGrant *g = [[library folderAccess] grantForFolder:path];
    if (g != nil) { [target performSelector:action withObject:[g path]]; return; }
    if (shareQueue == nil) shareQueue = [[NSMutableArray alloc] init];
    NSEnumerator *e = [shareQueue objectEnumerator];
    NSDictionary *q;
    while ((q = [e nextObject])) if ([[q objectForKey:@"path"] isEqual:path]) return;
    [shareQueue addObject:[NSDictionary dictionaryWithObjectsAndKeys:path, @"path", w, @"window", target, @"target",
                           NSStringFromSelector (action), @"action", system ?: @"", @"system", nil]];
    [self askNextShare];
}

- (void)askNextShare {
    if ([shareQueue count] == 0 || [shareSheet isVisible]) return;
    if (shareSheet == nil) [self buildShareSheet];
    NSDictionary *q = [shareQueue objectAtIndex:0];
    NSString *p = [q objectForKey:@"path"];
    [shareTitle setStringValue:[NSString stringWithFormat:@"Share \"%@\" with Claude?", folderName (p)]];
    [sharePath setStringValue:[[q objectForKey:@"system"] length] ? [NSString stringWithFormat:@"%@\n(%@)", PCRemoteDisplay (p), [q objectForKey:@"system"]]
                                                                   : PCRemoteDisplay (p)];
    [shareWrite setState:NSOnState];
    PCSelectValue (shareCommands, [NSNumber numberWithInt:PCCommandsAsk]);
    [NSApp beginSheet:shareSheet modalForWindow:[q objectForKey:@"window"] modalDelegate:nil didEndSelector:NULL contextInfo:NULL];
}

- (void)shareSheetDone:(NSButton *)b {
    NSDictionary *q = [[[shareQueue objectAtIndex:0] retain] autorelease];
    NSString *p = [q objectForKey:@"path"];
    [shareQueue removeObjectAtIndex:0];
    [NSApp endSheet:shareSheet];
    [shareSheet orderOut:nil];
    if ([b tag] == 1) {
        PCFolderAccess *a = [library folderAccess];
        BOOL w = [shareWrite state] == NSOnState;
        PCCommandsMode cm = [PCSelectedValue (shareCommands) intValue];
        PCFolderGrant *g = [p hasPrefix:@"ssh://"] ? [a grantRemoteFolder:p write:w commands:cm system:[q objectForKey:@"system"]]
                                                   : [a grantFolder:p write:w commands:cm];
        [a save];
        [foldersWindow refresh];
        if (g != nil) [[q objectForKey:@"target"] performSelector:NSSelectorFromString ([q objectForKey:@"action"]) withObject:[g path]];
    }
    [self askNextShare];
}

- (void)addFolderToChat:(NSString *)path {
    NSMutableArray *ps = [NSMutableArray arrayWithArray:[[current conversation] folderPaths]];
    if (![ps containsObject:path]) [ps addObject:path];
    [self setChatFolders:ps];
    [statusLine setStringValue:[NSString stringWithFormat:@"Claude can use %@ from your next message", folderName (path)]];
    [foldersWindow refresh];
}

- (void)shareFolderPaths:(NSArray *)paths {
    NSEnumerator *e = [paths objectEnumerator];
    NSString *p;
    while ((p = [e nextObject])) {
        BOOL dir = NO;
        NSString *r = PCResolvePath (p, nil);
        if (r == nil || ![[NSFileManager defaultManager] fileExistsAtPath:r isDirectory:&dir] || !dir) { NSBeep (); continue; }
        [self askToShare:r system:nil onWindow:[self window] then:self action:@selector(addFolderToChat:)];
    }
}

/* --- a folder on another machine --- */

- (PCRemotePicker *)remotePicker {
    if (remotePicker == nil) remotePicker = [[PCRemotePicker alloc] init];
    return remotePicker;
}

- (void)shareRemoteFolder:(id)sender { [[self remotePicker] pickForWindow:[self window] delegate:self]; }

- (void)remotePicker:(PCRemotePicker *)p picked:(NSString *)url system:(NSString *)system {
    [self askToShare:url system:system onWindow:[self window] then:self action:@selector(addFolderToChat:)];
}

- (void)stopSharingFolder:(id)sender {
    /* read the item first: rebuilding the menu frees it */
    NSString *path = [[[sender representedObject] retain] autorelease];
    NSMutableArray *ps = [NSMutableArray arrayWithArray:[[current conversation] folderPaths]];
    [ps removeObject:path];
    [self setChatFolders:ps];
    [statusLine setStringValue:[NSString stringWithFormat:@"%@ is no longer shared in this chat (from your next message)", [path lastPathComponent]]];
}

- (void)showSharedFolders:(id)sender {
    if (foldersWindow == nil) foldersWindow = [[PCFoldersWindow alloc] initWithLibrary:library owner:self];
    [foldersWindow showWindow:nil];
}

/* the Shared Folders window changed something */
- (void)foldersChanged {
    [self updateFoldersMenu];
}

/* --- approving a command --- */

- (void)buildApprovalSheet {
    approvalSheet = [[NSWindow alloc] initWithContentRect:NSMakeRect (0, 0, 480, 250) styleMask:NSTitledWindowMask
                                                  backing:NSBackingStoreBuffered defer:YES];
    NSView *v = [approvalSheet contentView];
    PCBold (v, @"Claude wants to run a command", NSMakeRect (20, 216, 440, 18));
    approvalWhere = PCLabel (v, @"", NSMakeRect (20, 180, 440, 32), 11);
    [[approvalWhere cell] setWraps:YES];
    approvalText = PCTextArea (v, NSMakeRect (20, 84, 440, 92));
    [approvalText setEditable:NO];
    [approvalText setFont:[NSFont fontWithName:@"Monaco" size:11] ?: [NSFont userFixedPitchFontOfSize:11]];
    approvalAlways = PCCheckbox (v, @"", NSMakeRect (20, 54, 440, 20), nil, NULL);
    NSButton *run = PCButton (v, @"Run", NSMakeRect (374, 10, 92, 30), self, @selector(approvalDone:));
    [run setTag:1];
    [run setKeyEquivalent:@"\r"];
    NSButton *no = PCButton (v, @"Don't Run", NSMakeRect (266, 10, 108, 30), self, @selector(approvalDone:));
    [no setKeyEquivalent:@"\033"];
}

- (void)askNextApproval {
    if ([approvals count] == 0 || [approvalSheet isVisible]) return;
    if ([shareSheet isVisible] || [[self window] attachedSheet] != nil) {   /* another sheet first */
        [self performSelector:@selector(askNextApproval) withObject:nil afterDelay:0.5];
        return;
    }
    NSArray *q = [approvals objectAtIndex:0];
    PCChatSession *s = [q objectAtIndex:0];
    PCToolCall *c = [q objectAtIndex:1];
    if (s != current) [self showConversation:[s conversation]];
    if (approvalSheet == nil) [self buildApprovalSheet];
    PCFolderGrant *g = [c grant];
    [approvalWhere setStringValue:g != nil
        ? [NSString stringWithFormat:@"In %@ (shared folder \"%@\"):", [c path], [g name]]
        : [NSString stringWithFormat:@"In %@, which is outside the folders shared in this chat:", [c path]]];
    [approvalText setString:[c command] ?: @""];
    [approvalAlways setTitle:g != nil ? [NSString stringWithFormat:@"Always allow commands in \"%@\"", [g name]] : @""];
    [approvalAlways setState:NSOffState];
    [approvalAlways setHidden:g == nil];
    [[self window] makeKeyAndOrderFront:nil];
    [NSApp beginSheet:approvalSheet modalForWindow:[self window] modalDelegate:nil didEndSelector:NULL contextInfo:NULL];
    if (![NSApp isActive]) [notifier approvalNeededIn:[s conversation] command:[c command]];
}

- (void)approvalDone:(NSButton *)b {
    NSArray *q = [[[approvals objectAtIndex:0] retain] autorelease];
    [approvals removeObjectAtIndex:0];
    [NSApp endSheet:approvalSheet];
    [approvalSheet orderOut:nil];
    PCChatSession *s = [q objectAtIndex:0];
    PCToolCall *c = [q objectAtIndex:1];
    BOOL run = [b tag] == 1;
    if (run && ![approvalAlways isHidden] && [approvalAlways state] == NSOnState && [c grant] != nil) {
        [[c grant] setCommands:PCCommandsAlways];
        [[library folderAccess] save];
        [foldersWindow refresh];
        [self updateFoldersMenu];
    }
    [s answer:c allow:run];
    [self askNextApproval];
}

- (void)session:(PCChatSession *)s needsApproval:(PCToolCall *)c {
    if (approvals == nil) approvals = [[NSMutableArray alloc] init];
    [approvals addObject:[NSArray arrayWithObjects:s, c, nil]];
    [self askNextApproval];
}

- (void)session:(PCChatSession *)s stoppedAsking:(PCToolCall *)c {
    unsigned i;
    for (i = 0; i < [approvals count]; i++) {
        if ([[approvals objectAtIndex:i] objectAtIndex:1] != c) continue;
        if (i == 0 && [approvalSheet isVisible]) { [NSApp endSheet:approvalSheet]; [approvalSheet orderOut:nil]; }
        [approvals removeObjectAtIndex:i];
        break;
    }
    [self askNextApproval];
}

/* uitest */
- (NSPopUpButton *)foldersPopT { return foldersPop; }
- (NSWindow *)shareSheetT { return shareSheet; }
- (void)answerShareWrite:(BOOL)w commands:(PCCommandsMode)cm share:(BOOL)share {
    [shareWrite setState:w ? NSOnState : NSOffState];
    PCSelectValue (shareCommands, [NSNumber numberWithInt:cm]);
    NSButton *b = [[[NSButton alloc] init] autorelease];
    [b setTag:share ? 1 : 0];
    [self shareSheetDone:b];
}
- (BOOL)shareDefaultsAreWriteAndAsk { return [shareWrite state] == NSOnState && [PCSelectedValue (shareCommands) intValue] == PCCommandsAsk; }
- (NSWindow *)approvalSheetT { return approvalSheet; }
- (NSString *)approvalCommandT { return [approvalText string]; }
- (void)answerApproval:(BOOL)run always:(BOOL)always {
    [approvalAlways setState:always ? NSOnState : NSOffState];
    NSButton *b = [[[NSButton alloc] init] autorelease];
    [b setTag:run ? 1 : 0];
    [self approvalDone:b];
}
- (PCFoldersWindow *)foldersWindowT { return foldersWindow; }
- (PCRemotePicker *)remotePickerT { return remotePicker; }
@end
