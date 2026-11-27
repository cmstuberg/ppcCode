#import "PCPrefsWindow.h"
#import "PCSettings.h"
#import "PCModels.h"
#import "PCUI.h"
#import "PCNotifier.h"
#include <unistd.h>

@implementation PCPrefsWindow

- (id)initWithLibrary:(PCLibrary *)l keyOwner:(id)k {
    NSWindow *w = [[[NSWindow alloc] initWithContentRect:NSMakeRect (0, 0, 480, 640)
        styleMask:NSTitledWindowMask | NSClosableWindowMask backing:NSBackingStoreBuffered defer:YES] autorelease];
    if (!(self = [super initWithWindow:w])) return nil;
    library = [l retain];
    keyOwner = k;
    [w setTitle:@"ppcCode Preferences"];
    [w setDelegate:self];
    NSView *v = [w contentView];

    PCBold (v, @"Claude API key", NSMakeRect (20, 604, 300, 18));
    keyStatus = PCLabel (v, @"", NSMakeRect (20, 580, 260, 18), 12);
    PCButton (v, @"Change...", NSMakeRect (280, 572, 96, 28), self, @selector(changeKey:));
    removeKey = PCButton (v, @"Remove", NSMakeRect (376, 572, 90, 28), self, @selector(removeKey:));

    PCBold (v, @"New chats", NSMakeRect (20, 540, 300, 18));
    model = PCModelPopUp (v, NSMakeRect (18, 510, 200, 26), self, @selector(changed:));
    effort = PCEffortPopUp (v, NSMakeRect (226, 510, 160, 26), self, @selector(changed:));
    thinking = PCCheckbox (v, @"Show Claude's thinking (summaries)", NSMakeRect (20, 484, 400, 20), self, @selector(changed:));
    web = PCCheckbox (v, @"Let Claude search and read the web (about a cent per search)", NSMakeRect (20, 462, 440, 20), self, @selector(changed:));
    PCLabel (v, @"Opus 5.5 is the most capable; Sonnet 5.5 costs half as much; Haiku 5.5 is cheapest and fastest. "
             "Each chat can change its model and effort at any time.", NSMakeRect (20, 422, 440, 32), 11);

    PCBold (v, @"Custom instructions", NSMakeRect (20, 392, 300, 18));
    PCLabel (v, @"Given to Claude at the start of every new chat (projects add their own).", NSMakeRect (20, 372, 440, 16), 11);
    instructions = PCTextArea (v, NSMakeRect (20, 244, 440, 124));
    [instructions setDelegate:self];

    PCBold (v, @"Notifications", NSMakeRect (20, 212, 300, 18));
    growl = PCCheckbox (v, @"Show a Growl notice when a reply finishes while I'm elsewhere", NSMakeRect (20, 188, 440, 20), self, @selector(changed:));
    growlState = PCLabel (v, @"", NSMakeRect (38, 154, 422, 30), 11);

    PCBold (v, @"Command-line tool", NSMakeRect (20, 124, 300, 18));
    NSTextField *cliInfo = PCLabel (v, @"ppccode: chat with Claude in Terminal (or over SSH) in the folder you're in, "
                                    "with this app's chats, settings, key and shared folders. ppccode --help for more.",
                                    NSMakeRect (20, 88, 330, 32), 11);
    [[cliInfo cell] setWraps:YES];
    cliButton = PCButton (v, @"Install...", NSMakeRect (356, 88, 110, 30), self, @selector(installCLI:));
    cliStatus = PCLabel (v, @"", NSMakeRect (20, 64, 440, 18), 11);
    spent = PCLabel (v, @"", NSMakeRect (20, 16, 440, 34), 11);
    [self refresh];
    [w center];
    return self;
}

- (void)dealloc { [library release]; [super dealloc]; }

/* where Install puts ppccode (tests: PPCCODE_CLI_INSTALL_DIR) */
static NSString *cliDir (void) {
    const char *d = getenv ("PPCCODE_CLI_INSTALL_DIR");
    return d != NULL && *d ? [NSString stringWithUTF8String:d] : @"/usr/local/bin";
}
static NSString *cliScript (void) {
    return [NSString stringWithFormat:@"#!/bin/sh\n# ppccode: ppcCode's command-line tool (installed by ppcCode > Preferences). ppccode --help\n"
            "exec '%@' --cli \"$@\"\n", [[NSBundle mainBundle] executablePath]];
}

- (void)refreshCLI {
    NSString *path = [cliDir () stringByAppendingPathComponent:@"ppccode"];
    NSString *now = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
    if (now == nil) { [cliStatus setStringValue:@"Not installed."]; [cliButton setTitle:@"Install..."]; return; }
    if ([now isEqual:cliScript ()]) { [cliStatus setStringValue:[NSString stringWithFormat:@"Installed: %@", path]]; [cliButton setTitle:@"Reinstall"]; return; }
    [cliStatus setStringValue:[NSString stringWithFormat:@"%@ starts another copy of ppcCode: Reinstall to use this one.", path]];
    [cliButton setTitle:@"Reinstall"];
}

- (void)installCLI:(id)sender {
    NSString *dir = cliDir (), *path = [dir stringByAppendingPathComponent:@"ppccode"];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *tmp = [NSTemporaryDirectory () stringByAppendingPathComponent:[NSString stringWithFormat:@"ppccode-%d", (int) getpid ()]];
    [cliScript () writeToFile:tmp atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    BOOL ok = NO;
    BOOL dirOK = [fm fileExistsAtPath:dir] ? [fm isWritableFileAtPath:dir] : [fm isWritableFileAtPath:[dir stringByDeletingLastPathComponent]];
    if (dirOK && (![fm fileExistsAtPath:path] || [fm isWritableFileAtPath:path])) {
        [fm createDirectoryAtPath:dir attributes:nil];
        [fm removeFileAtPath:path handler:nil];
        ok = [fm movePath:tmp toPath:path handler:nil] &&
             [fm changeFileAttributes:[NSDictionary dictionaryWithObject:[NSNumber numberWithInt:0755] forKey:NSFilePosixPermissions] atPath:path];
    } else {   /* /usr/local/bin belongs to root: ask for an administrator's password */
        NSString *src = [NSString stringWithFormat:@"do shell script \"mkdir -p \" & quoted form of \"%@\" & \" && cp \" & quoted form of \"%@\" & \" \" & "
                         "quoted form of \"%@\" & \" && chmod 755 \" & quoted form of \"%@\" with administrator privileges", dir, tmp, path, path];
        NSDictionary *e = nil;
        ok = [[[[NSAppleScript alloc] initWithSource:src] autorelease] executeAndReturnError:&e] != nil;
    }
    [fm removeFileAtPath:tmp handler:nil];
    [self refreshCLI];
    if (!ok) [cliStatus setStringValue:[NSString stringWithFormat:@"Couldn't install %@.", path]];
}

- (void)refresh {
    [self refreshCLI];
    BOOL has = [PCSettings apiKey] != nil;
    [keyStatus setStringValue:has ? @"A key is saved in your keychain." : @"No key yet."];
    [removeKey setEnabled:has];
    PCSelectValue (model, [PCSettings defaultModel]);
    PCSelectValue (effort, [PCSettings defaultEffort]);
    [thinking setState:[PCSettings showThinking] ? NSOnState : NSOffState];
    [web setState:[PCSettings webTools] ? NSOnState : NSOffState];
    [growl setState:[PCSettings growlNotices] ? NSOnState : NSOffState];
    [growlState setStringValue:[PCNotifier growlState]];
    if (![[[self window] firstResponder] isEqual:instructions]) [instructions setString:[PCSettings instructions]];
    [spent setStringValue:[NSString stringWithFormat:@"All saved chats so far: %@ (estimated from list prices; "
                           "your bill is at console.anthropic.com).", PCFormatCost ([library totalCost])]];
}

- (void)showWindow:(id)sender { [self refresh]; [super showWindow:sender]; }
- (void)windowDidBecomeKey:(NSNotification *)n { [self refresh]; }

- (void)changed:(id)sender {
    [PCSettings setDefaultModel:PCSelectedValue (model)];
    [PCSettings setDefaultEffort:PCSelectedValue (effort)];
    [PCSettings setShowThinking:[thinking state] == NSOnState];
    [PCSettings setWebTools:[web state] == NSOnState];
    [PCSettings setGrowlNotices:[growl state] == NSOnState];
}

- (void)saveInstructions { [PCSettings setInstructions:[instructions string]]; }
- (void)textDidChange:(NSNotification *)n { [self saveInstructions]; }
- (void)windowWillClose:(NSNotification *)n { [self saveInstructions]; }

- (void)changeKey:(id)sender {
    [[self window] orderOut:nil];
    [keyOwner performSelector:@selector(setAPIKey:) withObject:nil];
}

- (void)removeKey:(id)sender {
    [PCSettings removeAPIKey];
    [self refresh];
}

/* uitest */
- (NSPopUpButton *)modelPopUp { return model; }
- (NSPopUpButton *)effortPopUp { return effort; }
- (NSButton *)thinkingBox { return thinking; }
- (NSButton *)webBox { return web; }
- (NSButton *)growlBox { return growl; }
- (NSString *)growlStateText { return [growlState stringValue]; }
- (NSTextView *)instructionsView { return instructions; }
- (NSString *)spentText { return [spent stringValue]; }
- (NSString *)cliStatusText { return [cliStatus stringValue]; }
@end
