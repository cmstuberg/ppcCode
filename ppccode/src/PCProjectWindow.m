#import "PCProjectWindow.h"
#import "PCPending.h"
#import "PCSettings.h"
#import "PCModels.h"
#import "PCUI.h"
#import "PCSSH.h"
#import "PCRemotePicker.h"

@interface NSObject (PCProjectOwner)
- (void)projectsChanged;
- (void)projectCreated:(PCProject *)p;
- (void)foldersChanged;
- (void)askToShare:(NSString *)path system:(NSString *)system onWindow:(NSWindow *)w then:(id)target action:(SEL)action;
@end
@interface PCProjectWindow (Private)
- (void)reallyDelete;
- (void)dropDraft;
@end

@implementation PCProjectWindow

/* New Project shows a draft: nothing is saved until Create Project (Cancel or
 * closing the window drops it and any files uploaded for it). An existing
 * project saves as you edit; Done closes the window. */
- (id)initWithLibrary:(PCLibrary *)l owner:(id)o {
    const float W = 500, H = 660;
    NSWindow *w = [[[NSWindow alloc] initWithContentRect:NSMakeRect (0, 0, W, H)
        styleMask:NSTitledWindowMask | NSClosableWindowMask | NSResizableWindowMask backing:NSBackingStoreBuffered defer:YES] autorelease];
    if (!(self = [super initWithWindow:w])) return nil;
    library = [l retain];
    owner = o;
    uploading = [[NSMutableArray alloc] init];
    [w setDelegate:self];
    [w setContentMinSize:NSMakeSize (460, 600)];
    NSView *v = [w contentView];

    NSTextField *l0 = PCBold (v, @"Name", NSMakeRect (20, H - 32, 100, 18));
    [l0 setAutoresizingMask:NSViewMinYMargin];
    name = [[[NSTextField alloc] initWithFrame:NSMakeRect (20, H - 58, W - 40, 22)] autorelease];
    [name setDelegate:self];
    [name setAutoresizingMask:NSViewWidthSizable | NSViewMinYMargin];
    [v addSubview:name];

    NSTextField *l1 = PCBold (v, @"Instructions", NSMakeRect (20, H - 88, 300, 18));
    [l1 setAutoresizingMask:NSViewMinYMargin];
    NSTextField *l2 = PCLabel (v, @"Added after your general instructions in this project's new chats.", NSMakeRect (20, H - 106, W - 40, 16), 11);
    [l2 setAutoresizingMask:NSViewWidthSizable | NSViewMinYMargin];
    instructions = PCTextArea (v, NSMakeRect (20, H - 204, W - 40, 92));
    [[instructions enclosingScrollView] setAutoresizingMask:NSViewWidthSizable | NSViewMinYMargin];
    [instructions setDelegate:self];

    NSTextField *l3 = PCBold (v, @"Files", NSMakeRect (20, H - 234, 300, 18));
    [l3 setAutoresizingMask:NSViewMinYMargin];
    NSScrollView *ts = [[[NSScrollView alloc] initWithFrame:NSMakeRect (20, 256, W - 40, H - 238 - 256)] autorelease];
    [ts setHasVerticalScroller:YES];
    [ts setBorderType:NSBezelBorder];
    [ts setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    table = [[NSTableView alloc] initWithFrame:[[ts contentView] bounds]];
    NSTableColumn *c1 = [[[NSTableColumn alloc] initWithIdentifier:@"name"] autorelease];
    [[c1 headerCell] setStringValue:@"File"];
    [c1 setWidth:300];
    NSTableColumn *c2 = [[[NSTableColumn alloc] initWithIdentifier:@"size"] autorelease];
    [[c2 headerCell] setStringValue:@"About"];
    [c2 setWidth:140];
    [table addTableColumn:c1];
    [table addTableColumn:c2];
    [table setDataSource:self];
    [table setAllowsMultipleSelection:YES];
    [table registerForDraggedTypes:[NSArray arrayWithObject:NSFilenamesPboardType]];
    [ts setDocumentView:table];
    [v addSubview:ts];

    NSButton *add = PCButton (v, @"Add Files...", NSMakeRect (14, 220, 120, 28), self, @selector(addFiles:));
    NSButton *rem = PCButton (v, @"Remove", NSMakeRect (134, 220, 100, 28), self, @selector(removeFiles:));
    [add setAutoresizingMask:NSViewMaxYMargin]; [rem setAutoresizingMask:NSViewMaxYMargin];

    /* folders: every chat in the project gets them */
    NSTextField *l4 = PCBold (v, @"Folders", NSMakeRect (20, 196, 100, 18));
    [l4 setAutoresizingMask:NSViewMaxYMargin];
    NSTextField *l5 = PCLabel (v, @"Shared with Claude in every chat of this project.", NSMakeRect (90, 197, W - 110, 16), 11);
    [l5 setAutoresizingMask:NSViewWidthSizable | NSViewMaxYMargin];
    NSScrollView *fs = [[[NSScrollView alloc] initWithFrame:NSMakeRect (20, 120, W - 40, 72)] autorelease];
    [fs setHasVerticalScroller:YES];
    [fs setBorderType:NSBezelBorder];
    [fs setAutoresizingMask:NSViewWidthSizable | NSViewMaxYMargin];
    folderTable = [[NSTableView alloc] initWithFrame:[[fs contentView] bounds]];
    NSTableColumn *f1 = [[[NSTableColumn alloc] initWithIdentifier:@"folder"] autorelease];
    [[f1 headerCell] setStringValue:@"Folder"];
    [f1 setWidth:250];
    [[f1 dataCell] setLineBreakMode:NSLineBreakByTruncatingMiddle];
    NSTableColumn *f2 = [[[NSTableColumn alloc] initWithIdentifier:@"access"] autorelease];
    [[f2 headerCell] setStringValue:@"Claude may"];
    [f2 setWidth:190];
    [folderTable addTableColumn:f1];
    [folderTable addTableColumn:f2];
    [folderTable setDataSource:self];
    [fs setDocumentView:folderTable];
    [v addSubview:fs];
    NSButton *fa = PCButton (v, @"Add Folder...", NSMakeRect (14, 84, 120, 28), self, @selector(addFolder:));
    NSButton *fr = PCButton (v, @"Add Remote Folder...", NSMakeRect (134, 84, 170, 28), self, @selector(addRemoteFolder:));
    NSButton *fx = PCButton (v, @"Remove", NSMakeRect (304, 84, 100, 28), self, @selector(removeFolder:));
    [fa setAutoresizingMask:NSViewMaxYMargin]; [fr setAutoresizingMask:NSViewMaxYMargin]; [fx setAutoresizingMask:NSViewMaxYMargin];
    info = PCLabel (v, @"", NSMakeRect (244, 212, W - 264, 40), 10);   /* beside the Files buttons */
    [[info cell] setWraps:YES];
    [info setAutoresizingMask:NSViewWidthSizable | NSViewMaxYMargin];

    /* bottom row: Delete Project... on the left; Done, or Cancel + Create Project, on the right */
    deleteButton = PCButton (v, @"Delete Project...", NSMakeRect (14, 12, 150, 30), self, @selector(deleteProject:));
    [deleteButton setAutoresizingMask:NSViewMaxXMargin | NSViewMaxYMargin];
    createButton = PCButton (v, @"Create Project", NSMakeRect (W - 14 - 140, 12, 140, 30), self, @selector(create:));
    [createButton setAutoresizingMask:NSViewMinXMargin | NSViewMaxYMargin];
    cancelButton = PCButton (v, @"Cancel", NSMakeRect (W - 14 - 140 - 100, 12, 100, 30), self, @selector(cancel:));
    [cancelButton setAutoresizingMask:NSViewMinXMargin | NSViewMaxYMargin];
    [cancelButton setKeyEquivalent:@"\033"];
    doneButton = PCButton (v, @"Done", NSMakeRect (W - 14 - 100, 12, 100, 30), self, @selector(done:));
    [doneButton setAutoresizingMask:NSViewMinXMargin | NSViewMaxYMargin];
    [w center];
    return self;
}

- (void)dealloc { [library release]; [project release]; [table release]; [folderTable release]; [remotePicker release]; [uploading release]; [super dealloc]; }

/* --- folders --- */

- (void)foldersEdited {
    if (!isDraft) [library saveProjects];
    [folderTable reloadData];
    if ([owner respondsToSelector:@selector(foldersChanged)]) [owner foldersChanged];
}

- (void)addProjectFolder:(NSString *)path {
    [project addFolder:path];
    [self foldersEdited];
}

- (void)addFolderPaths:(NSArray *)paths {
    NSEnumerator *e = [paths objectEnumerator];
    NSString *p;
    while ((p = [e nextObject])) {
        BOOL dir = NO;
        NSString *r = PCResolvePath (p, nil);
        if (r == nil || ![[NSFileManager defaultManager] fileExistsAtPath:r isDirectory:&dir] || !dir) { NSBeep (); continue; }
        [owner askToShare:r system:nil onWindow:[self window] then:self action:@selector(addProjectFolder:)];
    }
}

- (void)addFolder:(id)sender {
    NSOpenPanel *p = [NSOpenPanel openPanel];
    [p setCanChooseDirectories:YES];
    [p setCanChooseFiles:NO];
    [p setAllowsMultipleSelection:YES];
    [p setPrompt:@"Add"];
    if ([p runModalForDirectory:nil file:nil types:nil] == NSOKButton) [self addFolderPaths:[p filenames]];
}

- (void)addRemoteFolder:(id)sender {
    if (remotePicker == nil) remotePicker = [[PCRemotePicker alloc] init];
    [remotePicker pickForWindow:[self window] delegate:self];
}

- (void)remotePicker:(PCRemotePicker *)p picked:(NSString *)url system:(NSString *)system {
    [owner askToShare:url system:system onWindow:[self window] then:self action:@selector(addProjectFolder:)];
}

- (void)removeFolderAtRow:(int)r {
    if (r < 0 || r >= (int) [[project folders] count]) return;
    [project removeFolder:[[project folders] objectAtIndex:r]];
    [self foldersEdited];
}
- (void)removeFolder:(id)sender { [self removeFolderAtRow:[folderTable selectedRow]]; }
- (NSTableView *)folderTableT { return folderTable; }
- (PCProject *)project { return project; }
- (BOOL)isDraft { return isDraft; }

- (void)updateInfo {
    double t = [project estimatedTokens];
    NSDictionary *opus = PCModelInfo (PC_DEFAULT_MODEL);
    double first = t * [[opus objectForKey:@"cacheWrite"] doubleValue] / 1e6, later = t * [[opus objectForKey:@"cacheRead"] doubleValue] / 1e6;
    if ([[project files] count] == 0) [info setStringValue:@"New chats in this project start with these files. Drop files on the list to add them."];
    else [info setStringValue:[NSString stringWithFormat:@"The files add about %@ tokens to each new chat: about %@ for its first "
                               @"message with Opus 5.5, then about %@ per message while cached.",
                               t >= 1000 ? [NSString stringWithFormat:@"%.0fK", t / 1000] : [NSString stringWithFormat:@"%.0f", t],
                               PCFormatCost (first), PCFormatCost (later)]];
}

/* show the buttons for a draft (Cancel, Create Project) or a saved project (Delete, Done) */
- (void)showMode {
    [createButton setHidden:!isDraft];
    [cancelButton setHidden:!isDraft];
    [deleteButton setHidden:isDraft];
    [doneButton setHidden:isDraft];
    [createButton setKeyEquivalent:isDraft ? @"\r" : @""];
    [doneButton setKeyEquivalent:isDraft ? @"" : @"\r"];
    [[self window] setTitle:isDraft ? @"New Project" : [NSString stringWithFormat:@"Project: %@", [project name]]];
}

- (void)load:(PCProject *)p draft:(BOOL)d {
    if (isDraft) [self dropDraft];
    else [self save];
    [project release];
    project = [p retain];
    isDraft = d;
    [name setStringValue:[p name]];
    [instructions setString:[p instructions]];
    [uploading removeAllObjects];
    [table reloadData];
    [folderTable reloadData];
    [self updateInfo];
    [self showMode];
    [self showWindow:nil];
    if (d) { [[self window] makeFirstResponder:name]; [name selectText:nil]; }
}

- (void)editProject:(PCProject *)p { [self load:p draft:NO]; }

- (void)newProjectNamed:(NSString *)n {
    [self load:[[[PCProject alloc] initWithName:n] autorelease] draft:YES];
}

/* the draft's uploaded files, so a clean-up meanwhile keeps them */
- (NSSet *)draftFileIDs {
    NSMutableSet *s = [NSMutableSet set];
    if (!isDraft) return s;
    NSEnumerator *e = [[project files] objectEnumerator];
    NSDictionary *f;
    while ((f = [e nextObject])) if ([f objectForKey:@"file_id"]) [s addObject:[f objectForKey:@"file_id"]];
    e = [uploading objectEnumerator];
    PCPending *pp;
    while ((pp = [e nextObject])) if ([[pp record] objectForKey:@"file_id"]) [s addObject:[[pp record] objectForKey:@"file_id"]];
    return s;
}

/* forget the draft and delete what was uploaded for it */
- (void)dropDraft {
    if (!isDraft) return;
    NSEnumerator *e = [uploading objectEnumerator];
    PCPending *pp;
    while ((pp = [e nextObject])) [pp cancel];
    [uploading removeAllObjects];
    isDraft = NO;
    [project release];
    project = nil;
    [library cleanUpFilesKeeping:nil];
}

- (void)save {
    if (project == nil) return;
    NSString *n = [[name stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([n length] > 0) [project setName:n];
    [project setInstructions:[instructions string]];
    if (isDraft) return;                 /* nothing is saved before Create Project */
    [library saveProjects];
    [[self window] setTitle:[NSString stringWithFormat:@"Project: %@", [project name]]];
    if ([owner respondsToSelector:@selector(projectsChanged)]) [owner projectsChanged];
}

- (void)create:(id)sender {
    if (!isDraft) return;
    NSString *n = [[name stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([n length] == 0) { NSBeep (); [[self window] makeFirstResponder:name]; return; }
    [self save];
    PCProject *p = [[project retain] autorelease];
    isDraft = NO;
    [library addProject:p];
    [library saveProjects];
    closing = YES;
    [[self window] orderOut:nil];
    closing = NO;
    [self showMode];
    if ([owner respondsToSelector:@selector(projectCreated:)]) [owner projectCreated:p];
}

- (void)cancel:(id)sender {
    closing = YES;
    [[self window] orderOut:nil];
    closing = NO;
    [self dropDraft];
}

- (void)done:(id)sender {
    [self save];
    closing = YES;
    [[self window] orderOut:nil];
    closing = NO;
}

- (void)controlTextDidEndEditing:(NSNotification *)n { [self save]; }
- (void)textDidEndEditing:(NSNotification *)n { [self save]; }
- (void)windowWillClose:(NSNotification *)n { if (closing) return; if (isDraft) [self dropDraft]; else [self save]; }

/* files table: the project's files, then ones uploading */
- (int)numberOfRowsInTableView:(NSTableView *)t {
    if (t == folderTable) return [[project folders] count];
    return [[project files] count] + [uploading count];
}

- (id)tableView:(NSTableView *)t objectValueForTableColumn:(NSTableColumn *)col row:(int)row {
    if (t == folderTable) {
        NSString *p = [[project folders] objectAtIndex:row];
        if ([[col identifier] isEqual:@"folder"]) return [p hasPrefix:@"ssh://"] ? PCRemoteDisplay (p) : [p stringByAbbreviatingWithTildeInPath];
        PCFolderGrant *g = [[library folderAccess] grantForFolder:p];
        if (g == nil) return @"(no longer shared)";
        return [NSString stringWithFormat:@"%@, %@", [g canWrite] ? @"read & write" : @"read",
                [g commands] == PCCommandsAlways ? @"run commands" : ([g commands] == PCCommandsNever ? @"no commands" : @"commands if asked")];
    }
    unsigned nf = [[project files] count];
    BOOL isName = [[col identifier] isEqual:@"name"];
    if ((unsigned) row >= nf) {
        PCPending *p = [uploading objectAtIndex:row - nf];
        return isName ? [p label] : ([p state] == PCPendingFailed ? [p error] : @"");
    }
    NSDictionary *f = [[project files] objectAtIndex:row];
    if (isName) return [f objectForKey:@"originalName"] ?: [f objectForKey:@"name"];
    double tok = [[f objectForKey:@"tokens"] doubleValue];
    if (tok <= 0) return @"";
    return tok >= 1000 ? [NSString stringWithFormat:@"%.1fK tokens", tok / 1000] : [NSString stringWithFormat:@"%.0f tokens", tok];
}

- (NSDragOperation)tableView:(NSTableView *)t validateDrop:(id <NSDraggingInfo>)drag proposedRow:(int)row proposedDropOperation:(NSTableViewDropOperation)op {
    [t setDropRow:-1 dropOperation:NSTableViewDropOn];
    return NSDragOperationCopy;
}

- (BOOL)tableView:(NSTableView *)t acceptDrop:(id <NSDraggingInfo>)drag row:(int)row dropOperation:(NSTableViewDropOperation)op {
    [self addPaths:[[drag draggingPasteboard] propertyListForType:NSFilenamesPboardType]];
    return YES;
}

- (void)addPaths:(NSArray *)paths {
    NSEnumerator *e = [paths objectEnumerator];
    NSString *path;
    while ((path = [e nextObject])) {
        PCPending *p = [[[PCPending alloc] initWithPath:path library:library api:[PCSettings api] delegate:self] autorelease];
        [uploading addObject:p];
        [p start];
    }
    [table reloadData];
}

- (void)pendingChanged:(PCPending *)p {
    if ([p state] == PCPendingReady) {
        NSMutableDictionary *r = [NSMutableDictionary dictionaryWithDictionary:[p record]];
        if ([r objectForKey:@"originalName"] == nil) [r setObject:[p name] forKey:@"originalName"];
        [project addFile:r];
        [uploading removeObjectIdenticalTo:p];
        [self save];
        [self updateInfo];
    }
    [table reloadData];
}

- (void)addFiles:(id)sender {
    NSOpenPanel *op = [NSOpenPanel openPanel];
    [op setAllowsMultipleSelection:YES];
    [op setPrompt:@"Add"];
    [op beginSheetForDirectory:nil file:nil types:nil modalForWindow:[self window] modalDelegate:self
                didEndSelector:@selector(addEnded:code:context:) contextInfo:NULL];
}

- (void)addEnded:(NSOpenPanel *)op code:(int)code context:(void *)ctx { if (code == NSOKButton) [self addPaths:[op filenames]]; }

- (void)removeFiles:(id)sender {
    NSIndexSet *rows = [table selectedRowIndexes];
    NSMutableArray *ids = [NSMutableArray array];
    unsigned i = [rows firstIndex];
    while (i != NSNotFound) {
        if (i < [[project files] count]) [ids addObject:[[[project files] objectAtIndex:i] objectForKey:@"file_id"]];
        i = [rows indexGreaterThanIndex:i];
    }
    NSEnumerator *e = [ids objectEnumerator];
    NSString *fid;
    while ((fid = [e nextObject])) [project removeFileID:fid];
    [table deselectAll:nil];
    [self save];
    [self updateInfo];
    [table reloadData];
}

- (void)deleteProject:(id)sender {
    NSAlert *a = [[[NSAlert alloc] init] autorelease];
    [a setMessageText:[NSString stringWithFormat:@"Delete the project \"%@\"?", [project name]]];
    [a setInformativeText:@"Its chats are kept (without a project). Files only this project used are removed."];
    [a addButtonWithTitle:@"Delete"];
    [a addButtonWithTitle:@"Cancel"];
    [a beginSheetModalForWindow:[self window] modalDelegate:self didEndSelector:@selector(deleteEnded:code:context:) contextInfo:NULL];
}

- (void)deleteEnded:(NSAlert *)a code:(int)code context:(void *)ctx { if (code == NSAlertFirstButtonReturn) [self reallyDelete]; }

- (void)reallyDelete {
    PCProject *p = [project autorelease];
    project = nil;
    [library removeProject:p];
    [library cleanUpFilesKeeping:nil];
    [[self window] orderOut:nil];
    if ([owner respondsToSelector:@selector(projectsChanged)]) [owner projectsChanged];
}

/* uitest */
- (void)setName:(NSString *)n instructions:(NSString *)s { [name setStringValue:n]; [instructions setString:s]; [self save]; }
- (int)uploadingCount { return [uploading count]; }
- (NSArray *)visibleButtons {
    NSMutableArray *a = [NSMutableArray array];
    NSButton *bs[] = { createButton, cancelButton, deleteButton, doneButton };
    int i;
    for (i = 0; i < 4; i++) if (![bs[i] isHidden]) [a addObject:[bs[i] title]];
    return a;
}
- (NSString *)infoText { return [info stringValue]; }
@end
