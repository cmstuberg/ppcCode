#import "PCAppController.h"
#import "PCSettings.h"
#import "PCHTTP.h"
#import "PCKeychain.h"
#import "PCSSH.h"
#import "PCSSHDialogs.h"
#import <Sparkle/Sparkle.h>
#include "ppctls.h"

@interface PCAppController (UITest)
- (void)runUITest;
@end

static NSMenuItem *item (NSMenu *m, NSString *title, SEL a, NSString *key, unsigned mods) {
    NSMenuItem *i = [m addItemWithTitle:title action:a keyEquivalent:key ?: @""];
    if (mods != 0) [i setKeyEquivalentModifierMask:mods];
    return i;
}

@implementation PCAppController

- (id)initWithUITestDir:(NSString *)dir {
    if ((self = [super init])) uiTestDir = [dir copy];
    return self;
}

- (void)dealloc { [library release]; [main release]; [prefs release]; [uiTestDir release]; [keySheet release]; [super dealloc]; }
- (PCMainWindow *)mainWindow { return main; }
- (PCLibrary *)library { return library; }
- (id)sshDialogs { return sshDialogs; }

- (void)buildMenus {
    NSMenu *bar = [[[NSMenu alloc] initWithTitle:@""] autorelease];
    NSMenu *app = [[[NSMenu alloc] initWithTitle:@"ppcCode"] autorelease];
    item (app, @"About ppcCode", @selector(orderFrontStandardAboutPanel:), nil, 0);
    [item (app, @"Check for Updates...", @selector(checkForUpdates:), nil, 0) setTarget:self];
    [app addItem:[NSMenuItem separatorItem]];
    [item (app, @"Preferences...", @selector(showPreferences:), @",", 0) setTarget:self];
    [item (app, @"Set API Key...", @selector(setAPIKey:), nil, 0) setTarget:self];
    [app addItem:[NSMenuItem separatorItem]];
    item (app, @"Hide ppcCode", @selector(hide:), @"h", 0);
    item (app, @"Hide Others", @selector(hideOtherApplications:), @"h", NSCommandKeyMask | NSAlternateKeyMask);
    item (app, @"Show All", @selector(unhideAllApplications:), nil, 0);
    [app addItem:[NSMenuItem separatorItem]];
    item (app, @"Quit ppcCode", @selector(terminate:), @"q", 0);
    [[bar addItemWithTitle:@"ppcCode" action:NULL keyEquivalent:@""] setSubmenu:app];
    if ([NSApp respondsToSelector:@selector(setAppleMenu:)]) [NSApp performSelector:@selector(setAppleMenu:) withObject:app];

    NSMenu *file = [[[NSMenu alloc] initWithTitle:@"File"] autorelease];
    item (file, @"New Chat", @selector(newChat:), @"n", 0);
    item (file, @"New Project...", @selector(newProject:), @"N", 0);
    item (file, @"Edit Project...", @selector(editProject:), nil, 0);
    item (file, @"Attach File...", @selector(attach:), @"o", 0);
    [file addItem:[NSMenuItem separatorItem]];
    item (file, @"Delete Chat...", @selector(deleteChat:), [NSString stringWithFormat:@"%C", (unichar) 0x08], 0);
    item (file, @"Close Window", @selector(performClose:), @"w", 0);
    [[bar addItemWithTitle:@"File" action:NULL keyEquivalent:@""] setSubmenu:file];

    NSMenu *edit = [[[NSMenu alloc] initWithTitle:@"Edit"] autorelease];
    item (edit, @"Undo", @selector(undo:), @"z", 0);
    item (edit, @"Redo", @selector(redo:), @"Z", 0);
    [edit addItem:[NSMenuItem separatorItem]];
    item (edit, @"Cut", @selector(cut:), @"x", 0);
    item (edit, @"Copy", @selector(copy:), @"c", 0);
    item (edit, @"Paste", @selector(paste:), @"v", 0);
    item (edit, @"Select All", @selector(selectAll:), @"a", 0);
    [edit addItem:[NSMenuItem separatorItem]];
    item (edit, @"Search Chats", @selector(focusSearch:), @"f", 0);
    item (edit, @"Find Next", @selector(findNext:), @"g", 0);
    item (edit, @"Find Previous", @selector(findPrevious:), @"G", 0);
    [[bar addItemWithTitle:@"Edit" action:NULL keyEquivalent:@""] setSubmenu:edit];

    NSMenu *view = [[[NSMenu alloc] initWithTitle:@"View"] autorelease];
    item (view, @"Hide Sidebar", @selector(toggleSidebar:), @"s", NSCommandKeyMask | NSAlternateKeyMask);
    [[bar addItemWithTitle:@"View" action:NULL keyEquivalent:@""] setSubmenu:view];

    NSMenu *chat = [[[NSMenu alloc] initWithTitle:@"Chat"] autorelease];
    item (chat, @"Send", @selector(send:), @"\r", 0);
    item (chat, @"Stop", @selector(stop:), @".", 0);
    item (chat, @"Regenerate Reply", @selector(regenerate:), @"r", 0);
    item (chat, @"Edit Last Message", @selector(editLast:), @"e", NSCommandKeyMask | NSAlternateKeyMask);
    [chat addItem:[NSMenuItem separatorItem]];
    item (chat, @"Rename Chat...", @selector(renameCurrentChat:), nil, 0);
    item (chat, @"Chat Instructions...", @selector(chatInstructions:), @"i", NSCommandKeyMask | NSAlternateKeyMask);
    item (chat, @"Share a Folder...", @selector(shareFolder:), @"o", NSCommandKeyMask | NSAlternateKeyMask);
    item (chat, @"Share a Remote Folder...", @selector(shareRemoteFolder:), nil, 0);
    item (chat, @"Shared Folders...", @selector(showSharedFolders:), nil, 0);
    [[bar addItemWithTitle:@"Chat" action:NULL keyEquivalent:@""] setSubmenu:chat];

    NSMenu *win = [[[NSMenu alloc] initWithTitle:@"Window"] autorelease];
    item (win, @"Minimize", @selector(performMiniaturize:), @"m", 0);
    [item (win, @"ppcCode", @selector(showMain:), @"0", 0) setTarget:self];
    [[bar addItemWithTitle:@"Window" action:NULL keyEquivalent:@""] setSubmenu:win];
    [NSApp setWindowsMenu:win];
    [NSApp setMainMenu:bar];
}

- (void)applicationDidFinishLaunching:(NSNotification *)n {
    ppctls_global_init ();
    /* a test run starts with no key: one left by a run that crashed would make the
     * keychain ask (nobody can answer in a test session) as soon as the window reads it */
    if (uiTestDir != nil) [PCKeychain removeSecretForAccount:@"api-key"];
    [self buildMenus];
    library = [[PCLibrary alloc] init];
    [[PCSSHPool sharedPool] setKnownHostsFile:[[library supportDir] stringByAppendingPathComponent:@"known_hosts"]];
    sshDialogs = [[PCSSHDialogs alloc] init];
    [[PCSSHPool sharedPool] setPrompter:sshDialogs];   /* (a uitest gives it answers instead) */
    main = [[PCMainWindow alloc] initWithLibrary:library];
    [main setKeyPrompt:self];
    [main showWindow:nil];
    if (uiTestDir != nil) { [self performSelector:@selector(runUITest) withObject:nil afterDelay:0.5]; return; }
    [SUUpdater sharedUpdater];   /* scheduled update checks (Sparkle asks first) */
    if ([PCSettings apiKey] == nil) [self performSelector:@selector(setAPIKey:) withObject:nil afterDelay:0.3];
}

- (void)applicationDidBecomeActive:(NSNotification *)n { if (uiTestDir == nil) [main refreshFromDisk]; }

- (BOOL)applicationShouldHandleReopen:(NSApplication *)a hasVisibleWindows:(BOOL)v { [self showMain:nil]; return YES; }
- (void)showMain:(id)sender { [main showWindow:nil]; }
- (void)checkForUpdates:(id)sender {
    [NSApp activateIgnoringOtherApps:YES];
    [[SUUpdater sharedUpdater] checkForUpdates:sender];
}

- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)a {
    if (uiTestDir != nil || ![main anyBusy]) return NSTerminateNow;
    NSAlert *al = [[[NSAlert alloc] init] autorelease];
    [al setMessageText:@"Claude is still writing a reply."];
    [al setInformativeText:@"If you quit now, the reply stops where it is."];
    [al addButtonWithTitle:@"Quit"];
    [al addButtonWithTitle:@"Cancel"];
    return [al runModal] == NSAlertFirstButtonReturn ? NSTerminateNow : NSTerminateCancel;
}

/* --- the API key sheet --- */

- (NSTextField *)label:(NSString *)s frame:(NSRect)f size:(float)size {
    NSTextField *t = [[[NSTextField alloc] initWithFrame:f] autorelease];
    [t setStringValue:s]; [t setBezeled:NO]; [t setDrawsBackground:NO]; [t setEditable:NO]; [t setSelectable:NO];
    [t setFont:[NSFont systemFontOfSize:size]];
    return t;
}

- (void)buildKeySheet {
    keySheet = [[NSWindow alloc] initWithContentRect:NSMakeRect (0, 0, 460, 190) styleMask:NSTitledWindowMask
                                             backing:NSBackingStoreBuffered defer:YES];
    NSView *v = [keySheet contentView];
    [v addSubview:[self label:@"Claude API key" frame:NSMakeRect (20, 152, 420, 18) size:13]];
    NSTextField *help = [self label:@"ppcCode talks to the Claude API directly with your own key, from console.anthropic.com "
                         "(API usage is billed there, separately from a Claude subscription). The key is kept in your keychain."
                              frame:NSMakeRect (20, 100, 420, 48) size:11];
    [[help cell] setWraps:YES];
    [v addSubview:help];
    keyField = [[[NSSecureTextField alloc] initWithFrame:NSMakeRect (20, 72, 420, 22)] autorelease];
    [v addSubview:keyField];
    keyMessage = [self label:@"" frame:NSMakeRect (20, 48, 420, 18) size:11];
    [keyMessage setTextColor:[NSColor colorWithCalibratedRed:0.7 green:0.15 blue:0.1 alpha:1]];
    [v addSubview:keyMessage];
    keySave = [[[NSButton alloc] initWithFrame:NSMakeRect (330, 12, 112, 30)] autorelease];
    [keySave setBezelStyle:NSRoundedBezelStyle]; [keySave setTitle:@"Check & Save"];
    [keySave setTarget:self]; [keySave setAction:@selector(checkKey:)]; [keySave setKeyEquivalent:@"\r"];
    [v addSubview:keySave];
    NSButton *cancel = [[[NSButton alloc] initWithFrame:NSMakeRect (230, 12, 100, 30)] autorelease];
    [cancel setBezelStyle:NSRoundedBezelStyle]; [cancel setTitle:@"Cancel"];
    [cancel setTarget:self]; [cancel setAction:@selector(cancelKey:)]; [cancel setKeyEquivalent:@"\033"];
    [v addSubview:cancel];
    keyAnyway = [[[NSButton alloc] initWithFrame:NSMakeRect (14, 12, 160, 30)] autorelease];
    [keyAnyway setBezelStyle:NSRoundedBezelStyle]; [keyAnyway setTitle:@"Save Without Checking"];
    [keyAnyway setTarget:self]; [keyAnyway setAction:@selector(saveKeyAnyway:)]; [keyAnyway setHidden:YES];
    [v addSubview:keyAnyway];
}

- (void)setAPIKey:(id)sender { [self askForKeyThen:NULL target:nil]; }

- (void)showPreferences:(id)sender {
    if (prefs == nil) prefs = [[PCPrefsWindow alloc] initWithLibrary:library keyOwner:self];
    [prefs showWindow:nil];
}
- (PCPrefsWindow *)prefs { return prefs; }

- (void)askForKeyThen:(SEL)sel target:(id)t {
    if (keySheet == nil) [self buildKeySheet];
    if ([keySheet isVisible]) return;
    afterKey = sel;
    afterKeyTarget = t;
    [keyField setStringValue:@""];
    [keyMessage setStringValue:[PCSettings apiKey] != nil ? @"A key is saved. Enter a new one to replace it." : @""];
    [keyAnyway setHidden:YES];
    [keySave setEnabled:YES];
    [NSApp beginSheet:keySheet modalForWindow:[main window] modalDelegate:nil didEndSelector:NULL contextInfo:NULL];
    [keySheet makeFirstResponder:keyField];
}

- (void)endKey:(BOOL)saved {
    [NSApp endSheet:keySheet];
    [keySheet orderOut:nil];
    [prefs refresh];
    if (saved && afterKey != NULL && [PCSettings api] != nil) [afterKeyTarget performSelector:afterKey withObject:nil];
    afterKey = NULL;
}

- (void)cancelKey:(id)sender { if (!checking) [self endKey:NO]; }

- (void)saveKeyAnyway:(id)sender {
    [PCSettings setAPIKey:[keyField stringValue]];
    [self endKey:YES];
}

- (void)checkKey:(id)sender {
    NSString *k = [[keyField stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([k length] == 0) { NSBeep (); return; }
    checking = YES;
    [keySave setEnabled:NO];
    [keyMessage setTextColor:[NSColor grayColor]];
    [keyMessage setStringValue:@"Checking the key with the API..."];
    [NSThread detachNewThreadSelector:@selector(keyJob:) toTarget:self withObject:k];
}

- (void)keyJob:(NSString *)k {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    PCHTTPOptions o = { NULL, NULL, NULL, -1, 0 };
    NSDictionary *r = PCHTTPRequest ([PCAPI apiWithBaseURL:[PCSettings baseURL] key:k], @"GET", @"/v1/models/claude-haiku-5-5", nil, nil, &o);
    [self performSelectorOnMainThread:@selector(keyChecked:) withObject:[NSArray arrayWithObjects:k, r, nil] waitUntilDone:NO];
    [pool release];
}

- (void)keyChecked:(NSArray *)a {
    checking = NO;
    [keySave setEnabled:YES];
    NSDictionary *r = [a objectAtIndex:1];
    long st = [[r objectForKey:@"status"] longValue];
    [keyMessage setTextColor:[NSColor colorWithCalibratedRed:0.7 green:0.15 blue:0.1 alpha:1]];
    if (st == 200) {
        if (![PCSettings setAPIKey:[a objectAtIndex:0]]) { [keyMessage setStringValue:@"The keychain didn't take the key."]; return; }
        [self endKey:YES];
    } else if (st == 401 || st == 403) {
        [keyMessage setStringValue:@"The API refused that key."];
    } else {
        [keyMessage setStringValue:[NSString stringWithFormat:@"Couldn't check the key: %@", [r objectForKey:@"error"]]];
        [keyAnyway setHidden:NO];
    }
}

/* uitest hooks */
- (NSWindow *)keySheet { return keySheet; }
- (void)typeKey:(NSString *)k { [keyField setStringValue:k]; }
- (NSString *)keyMessageText { return [keyMessage stringValue]; }
@end
