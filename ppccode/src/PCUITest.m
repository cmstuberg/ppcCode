/* --uitest DIR: drive the real app (the test copy has its own bundle id, so its
 * own defaults + keychain item) against test/fake-anthropic.py.
 *   PPCCODE_TEST_PYTHON, PPCCODE_TEST_FAKE: the fake; PPCCODE_TEST_FAKE_GROWL:
 *   ../growl/test's FakeGrowl.app (logs to DIR/growl.plist); PPCCODE_SUPPORT_DIR /
 *   PPCCODE_CACHE_DIR: a fresh library. Window snapshots go to DIR.
 * Prints "  ok / FAIL  step"; exits 0 if every step passed. */
#import "PCAppController.h"
#import "PCMainWindow.h"
#import "PCSettings.h"
#import "PCKeychain.h"
#import "PCJSON.h"
#import "PCRender.h"
#import "PCPrefsWindow.h"
#import "PCUI.h"
#import "PCProjectWindow.h"
#import "PCFolderUI.h"
#import "PCFoldersWindow.h"
#import "PCRemotePicker.h"
#import "PCSSHDialogs.h"
#import "PCSSH.h"
#import <WebKit/WebKit.h>
#include <sys/stat.h>
#import <Growl/Growl.h>
#include <ApplicationServices/ApplicationServices.h>

static int failures, steps;
static NSString *dir, *base;

static void spin (double t) { [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:t]]; }
#define WAIT(cond, secs) ({ NSDate *u_ = [NSDate dateWithTimeIntervalSinceNow:(secs)]; \
    while (!(cond) && [u_ timeIntervalSinceNow] > 0) spin (0.05); (BOOL) (cond); })

static void expect (BOOL ok, NSString *what) {
    steps++;
    if (!ok) failures++;
    printf ("  %s  %s\n", ok ? "ok  " : "FAIL", [what UTF8String]);
    fflush (stdout);
}

static void snap (NSWindow *w, NSString *name) {
    NSView *v = [[w contentView] superview];
    [v display];
    NSBitmapImageRep *rep = [v bitmapImageRepForCachingDisplayInRect:[v bounds]];
    [v cacheDisplayInRect:[v bounds] toBitmapImageRep:rep];
    [[rep representationUsingType:NSPNGFileType properties:[NSDictionary dictionary]]
        writeToFile:[dir stringByAppendingPathComponent:[name stringByAppendingString:@".png"]] atomically:YES];
}

static id http (NSString *method, NSString *path, id body) {
    NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:[base stringByAppendingString:path]]];
    [r setHTTPMethod:method];
    if (body != nil) [r setHTTPBody:[PCJSONFromObject (body) dataUsingEncoding:NSUTF8StringEncoding]];
    NSData *d = [NSURLConnection sendSynchronousRequest:r returningResponse:NULL error:NULL];
    return d != nil ? PCObjectFromJSONString ([[[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] autorelease]) : nil;
}
static void script (NSArray *a) { http (@"POST", @"/_ctl/script", a); }

/* run the ppccode tool (a path to it), feeding stdin; -> (exit status, output, errors) */
static NSArray *runCLI (NSString *tool, NSArray *args, NSString *input, NSDictionary *env) {
    NSTask *t = [[[NSTask alloc] init] autorelease];
    [t setLaunchPath:tool];
    [t setArguments:args];
    NSMutableDictionary *e = [NSMutableDictionary dictionaryWithDictionary:[[NSProcessInfo processInfo] environment]];
    [e removeObjectForKey:@"ANTHROPIC_API_KEY"];
    [e setObject:@"1" forKey:@"NO_COLOR"];
    [e setObject:[[NSBundle mainBundle] bundleIdentifier] forKey:@"PPCCODE_APP_ID"];
    [e addEntriesFromDictionary:env];
    [t setEnvironment:e];
    NSPipe *in = [NSPipe pipe], *out = [NSPipe pipe], *err = [NSPipe pipe];
    [t setStandardInput:in]; [t setStandardOutput:out]; [t setStandardError:err];
    [t launch];
    [[in fileHandleForWriting] writeData:[input ?: @"" dataUsingEncoding:NSUTF8StringEncoding]];
    [[in fileHandleForWriting] closeFile];
    NSData *o = [[out fileHandleForReading] readDataToEndOfFile], *x = [[err fileHandleForReading] readDataToEndOfFile];
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:30];
    while ([t isRunning] && [until timeIntervalSinceNow] > 0) [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    if ([t isRunning]) { [t terminate]; return [NSArray arrayWithObjects:[NSNumber numberWithInt:-1], @"", @"timed out", nil]; }
    return [NSArray arrayWithObjects:[NSNumber numberWithInt:[t terminationStatus]],
            [[[NSString alloc] initWithData:o encoding:NSUTF8StringEncoding] autorelease] ?: @"",
            [[[NSString alloc] initWithData:x encoding:NSUTF8StringEncoding] autorelease] ?: @"", nil];
}
/* what the fake Growl got: "register" / "post" dictionaries */
static NSArray *growlEvents (NSString *kind) {
    NSMutableArray *r = [NSMutableArray array];
    NSEnumerator *e = [[NSArray arrayWithContentsOfFile:[dir stringByAppendingPathComponent:@"growl.plist"]] objectEnumerator];
    NSDictionary *d;
    while ((d = [e nextObject])) if ([[d objectForKey:@"event"] isEqual:kind]) [r addObject:[d objectForKey:@"dict"]];
    return r;
}
static NSArray *reqlog (void) { return http (@"GET", @"/_ctl/log", nil); }
static NSArray *serverFiles (void) { return [http (@"POST", @"/_ctl/files", nil) objectForKey:@"files"]; }
static NSDictionary *lastMessagesReq (void) {
    NSEnumerator *e = [reqlog () reverseObjectEnumerator];
    NSDictionary *q;
    while ((q = [e nextObject])) if ([[q objectForKey:@"path"] isEqual:@"/v1/messages"]) return q;
    return nil;
}
static int uploads (void) {
    int n = 0;
    NSEnumerator *e = [reqlog () objectEnumerator];
    NSDictionary *q;
    while ((q = [e nextObject])) if ([[q objectForKey:@"path"] isEqual:@"/v1/files"] && [[q objectForKey:@"method"] isEqual:@"POST"]) n++;
    return n;
}
static NSDictionary *D (id k, id v) { return [NSDictionary dictionaryWithObject:v forKey:k]; }

/* a minimal NSDraggingInfo for drop tests */
@interface FakeDrag : NSObject <NSDraggingInfo> { NSPasteboard *pb; }
- (id)initWithPasteboard:(NSPasteboard *)p;
@end
@implementation FakeDrag
- (id)initWithPasteboard:(NSPasteboard *)p { if ((self = [super init])) pb = [p retain]; return self; }
- (void)dealloc { [pb release]; [super dealloc]; }
- (NSWindow *)draggingDestinationWindow { return nil; }
- (NSDragOperation)draggingSourceOperationMask { return NSDragOperationCopy | NSDragOperationGeneric; }
- (NSPoint)draggingLocation { return NSMakePoint (20, 20); }
- (NSPoint)draggedImageLocation { return NSMakePoint (20, 20); }
- (NSImage *)draggedImage { return nil; }
- (NSPasteboard *)draggingPasteboard { return pb; }
- (id)draggingSource { return nil; }
- (int)draggingSequenceNumber { return 1; }
- (void)slideDraggedImageTo:(NSPoint)p {}
- (NSArray *)namesOfPromisedFilesDroppedAtDestination:(NSURL *)u { return nil; }
@end

@interface PCAppController (UITestHooks)
- (NSWindow *)keySheet;
- (void)typeKey:(NSString *)k;
- (NSString *)keyMessageText;
- (void)checkKey:(id)sender;
@end

@interface PCPrefsWindow (UITest)
- (NSPopUpButton *)modelPopUp;
- (NSPopUpButton *)effortPopUp;
- (NSButton *)thinkingBox;
- (NSButton *)webBox;
- (NSButton *)growlBox;
- (NSString *)growlStateText;
- (NSTextView *)instructionsView;
- (NSString *)spentText;
- (void)installCLI:(id)sender;
- (NSString *)cliStatusText;
- (void)changed:(id)sender;
@end
@interface PCSearchWindow (UITest)
- (void)setQueryForTest:(NSString *)q;
- (NSArray *)results;
- (NSString *)resultText:(int)row;
- (void)openResultForTest:(int)row;
- (BOOL)showsNoMatches;
@end
@interface PCProjectWindow (UITest)
- (void)setName:(NSString *)n instructions:(NSString *)s;
- (int)uploadingCount;
- (NSString *)infoText;
- (NSArray *)visibleButtons;
- (void)reallyDelete;
@end
@interface PCAppController (Prefs)
- (PCPrefsWindow *)prefs;
@end

@interface PCMainWindow (Hidden)
- (PCRemotePicker *)remotePickerT;
- (id)projectWindow;
- (void)newChatInProject:(PCProject *)p;
+ (NSArray *)chatWindows;
- (NSWindow *)renameSheetT;
- (NSString *)renameFieldText;
- (void)answerRename:(NSString *)t ok:(BOOL)ok;
- (void)projectsChanged;
- (NSPopUpButton *)foldersPopT;
- (NSWindow *)shareSheetT;
- (void)answerShareWrite:(BOOL)w commands:(PCCommandsMode)cm share:(BOOL)share;
- (BOOL)shareDefaultsAreWriteAndAsk;
- (NSWindow *)approvalSheetT;
- (NSString *)approvalCommandT;
- (void)answerApproval:(BOOL)run always:(BOOL)always;
- (PCFoldersWindow *)foldersWindowT;
+ (void)setInFrontForTest:(int)v;
- (BOOL)outlineView:(NSOutlineView *)o writeItems:(NSArray *)items toPasteboard:(NSPasteboard *)pb;
- (NSDragOperation)outlineView:(NSOutlineView *)o validateDrop:(id <NSDraggingInfo>)info proposedItem:(id)item proposedChildIndex:(int)index;
- (BOOL)outlineView:(NSOutlineView *)o acceptDrop:(id <NSDraggingInfo>)info item:(id)item childIndex:(int)index;
- (void)menuMoveChat:(NSMenuItem *)i;
- (void)reloadList;
- (NSString *)snippetFor:(id)item query:(NSString *)q;
- (NSMenu *)menuForItem:(id)item;
- (void)handleCommand:(NSString *)cmd;
- (void)reallyDelete;
- (void)clearPending;
- (NSURLRequest *)webView:(WebView *)v resource:(id)ident willSendRequest:(NSURLRequest *)req
         redirectResponse:(NSURLResponse *)redir fromDataSource:(WebDataSource *)ds;
@end
@interface PCMainWindow (UITest)
- (NSString *)html:(NSString *)ident;
- (int)count:(NSString *)tag;
- (void)typeText:(NSString *)s;
- (NSString *)inputText;
- (NSArray *)stripLabels;
- (int)liveRenders;
- (NSString *)status;
- (NSString *)sendTitle;
- (int)rows;
- (WebView *)web;
- (BOOL)atBottom;
- (NSTextView *)inputView;
- (void)clearAttachmentsForTest;
- (NSPopUpButton *)modelPop;
- (NSPopUpButton *)effortPop;
- (NSButton *)thinkBox;
- (NSButton *)webBoxT;
- (NSOutlineView *)outlineT;
- (NSArray *)rowItems;
- (NSView *)bottomBarT;
- (NSButton *)navButton:(int)i;
- (id)searchWindowT;
- (NSString *)lastQuery;
- (void)clickRowItem:(id)item;
- (NSString *)selectedChatText;
- (NSString *)headerText;
- (NSSplitView *)splitT;
- (NSTextField *)headerField;
- (PCProjectWindow *)projectWindowT;
- (PCNotifier *)notifierT;
- (void)setInstructionsForTest:(NSString *)s;
@end

/* every visible subview of v inside v, none overlapping another */
static NSString *childrenProblem (NSView *v) {
    NSArray *a = [v subviews];
    unsigned i, j;
    for (i = 0; i < [a count]; i++) {
        NSView *x = [a objectAtIndex:i];
        if ([x isHidden]) continue;
        NSRect fx = [x frame];
        if (!NSContainsRect (NSInsetRect ([v bounds], -0.5, -0.5), fx))
            return [NSString stringWithFormat:@"%@ %@ outside %@ %@", [x className], NSStringFromRect (fx), [v className], NSStringFromRect ([v bounds])];
        for (j = i + 1; j < [a count]; j++) {
            NSView *y = [a objectAtIndex:j];
            if ([y isHidden]) continue;
            if (NSIntersectsRect (NSInsetRect (fx, 0.5, 0.5), NSInsetRect ([y frame], 0.5, 0.5)))
                return [NSString stringWithFormat:@"%@ %@ overlaps %@ %@", [x className], NSStringFromRect (fx), [y className], NSStringFromRect ([y frame])];
        }
    }
    return nil;
}

/* Layout: the bottom bar along the bottom, the split filling the rest; in the
 * bar and each pane every visible control sits inside and overlaps no other;
 * the chat side is at least 500 wide and the title gets (nearly) all of it.
 * Returns nil or what is wrong. */
static NSString *layoutProblem (NSWindow *w, NSSplitView *split, NSView *bar, NSTextField *title) {
    NSRect cb = [[w contentView] bounds];
    float B = NSHeight ([bar frame]);
    if (!NSEqualRects ([bar frame], NSMakeRect (0, 0, NSWidth (cb), B)) ||
        !NSEqualRects ([split frame], NSMakeRect (0, B, NSWidth (cb), NSHeight (cb) - B)))
        return [NSString stringWithFormat:@"bar %@ + split %@ do not fill %@", NSStringFromRect ([bar frame]), NSStringFromRect ([split frame]), NSStringFromRect (cb)];
    NSString *why = childrenProblem (bar);
    if (why != nil) return [@"bottom bar: " stringByAppendingString:why];
    NSArray *panes = [split subviews];
    if ([panes count] == 1) {
        if (!NSEqualRects ([[panes objectAtIndex:0] frame], [split bounds])) return @"the only pane does not fill the window";
    } else if ([panes count] != 2) return @"split has no two panes";
    NSView *r = [panes lastObject];
    if ([panes count] == 2) {
        NSView *l = [panes objectAtIndex:0];
        if (NSMaxX ([r frame]) > NSWidth ([split bounds]) + 0.5 || NSHeight ([r frame]) != NSHeight ([split bounds]) ||
            NSHeight ([l frame]) != NSHeight ([split bounds]))
            return [NSString stringWithFormat:@"panes %@ %@ in %@", NSStringFromRect ([l frame]), NSStringFromRect ([r frame]), NSStringFromRect ([split bounds])];
        if (NSWidth ([l frame]) < 189.5 || NSWidth ([r frame]) < 499.5)
            return [NSString stringWithFormat:@"list %.0f / chat %.0f too narrow", NSWidth ([l frame]), NSWidth ([r frame])];
    }
    int pi;
    for (pi = 0; pi < (int) [panes count]; pi++)
        if ((why = childrenProblem ([panes objectAtIndex:pi])) != nil) return why;
    if (NSWidth ([title frame]) < NSWidth ([r frame]) - 30)
        return [NSString stringWithFormat:@"title only %.0f of %.0f wide", NSWidth ([title frame]), NSWidth ([r frame])];
    return nil;
}


/* the project row a chat row sits under (NSOutlineView's parentForItem: is 10.5) */
static id parentOf (NSOutlineView *o, id item) {
    int r = [o rowForItem:item];
    if (r < 0 || [o levelForRow:r] == 0) return nil;
    while (--r >= 0) if ([o levelForRow:r] == 0) return [o itemAtRow:r];
    return nil;
}


/* a one-page PDF with real text (CoreGraphics), for search */
static void makePDF (NSString *path, NSString *text) {
    CFURLRef u = CFURLCreateFromFileSystemRepresentation (NULL, (const UInt8 *) [path fileSystemRepresentation], strlen ([path fileSystemRepresentation]), false);
    CGRect box = CGRectMake (0, 0, 612, 792);
    CGContextRef c = CGPDFContextCreateWithURL (u, &box, NULL);
    CFRelease (u);
    CGContextBeginPage (c, &box);
    CGContextSelectFont (c, "Helvetica", 24, kCGEncodingMacRoman);
    CGContextSetTextDrawingMode (c, kCGTextFill);
    CGContextSetRGBFillColor (c, 0, 0, 0, 1);
    CGContextShowTextAtPoint (c, 72, 600, [text UTF8String], strlen ([text UTF8String]));
    CGContextEndPage (c);
    CGContextRelease (c);
}

static void checkLayout (PCMainWindow *m, NSString *what) {
    NSString *why = layoutProblem ([m window], [m splitT], [m bottomBarT], [m headerField]);
    expect (why == nil, why == nil ? what : [NSString stringWithFormat:@"%@: %@", what, why]);
}

static void resizeTo (NSWindow *w, float cw, float ch) {
    NSRect f = [w frameRectForContentRect:NSMakeRect (0, 0, cw, ch)];
    NSRect old = [w frame];
    f.origin = NSMakePoint (old.origin.x, NSMaxY (old) - f.size.height);
    [w setFrame:f display:YES];
    spin (0.2);
}
@implementation PCMainWindow (UITest)
- (DOMHTMLElement *)el:(NSString *)i { return (DOMHTMLElement *) [[[web mainFrame] DOMDocument] getElementById:i]; }
- (NSString *)html:(NSString *)i { return [[self el:i] innerHTML] ?: @""; }
- (int)count:(NSString *)tag { return [[[[web mainFrame] DOMDocument] getElementsByTagName:tag] length]; }
- (void)typeText:(NSString *)s { [input setString:s]; }
- (NSString *)inputText { return [input string]; }
- (NSArray *)stripLabels {
    NSMutableArray *a = [NSMutableArray array];
    NSEnumerator *e = [[strip subviews] objectEnumerator];
    NSButton *b;
    while ((b = [e nextObject])) [a addObject:[b title]];
    return a;
}
- (int)liveRenders { return liveRenders; }
- (NSString *)status { return [statusLine stringValue]; }
- (NSString *)sendTitle { return [sendButton title]; }
- (int)rows {
    int n = 0, r;
    for (r = 0; r < [table numberOfRows]; r++) if ([[table itemAtRow:r] isKindOfClass:[PCConversation class]]) n++;
    return n;
}
- (NSArray *)rowItems {
    NSMutableArray *a = [NSMutableArray array];
    int r;
    for (r = 0; r < [table numberOfRows]; r++) [a addObject:[table itemAtRow:r]];
    return a;
}
- (NSOutlineView *)outlineT { return table; }
- (NSView *)bottomBarT { return bottomBar; }
- (NSButton *)navButton:(int)i { return navButtons[i]; }
- (id)searchWindowT { return searchWindow; }
- (NSString *)lastQuery { return query; }
- (void)clickRowItem:(id)item { [table selectRow:[table rowForItem:item] byExtendingSelection:NO]; [self performSelector:@selector(clickedItem:) withObject:item]; }
- (NSString *)selectedChatText { DOMRange *r = [web selectedDOMRange]; return r != nil ? [r toString] : nil; }
- (WebView *)web { return web; }
- (NSTextView *)inputView { return input; }
- (void)clearAttachmentsForTest { [self clearPending]; }
- (NSPopUpButton *)modelPop { return modelPop; }
- (NSPopUpButton *)effortPop { return effortPop; }
- (NSButton *)thinkBox { return thinkBox; }
- (NSButton *)webBoxT { return webBox; }
- (NSString *)headerText { return [header stringValue]; }
- (NSSplitView *)splitT { return split; }
- (NSTextField *)headerField { return header; }
- (PCProjectWindow *)projectWindowT { return projectWindow; }
- (PCNotifier *)notifierT { return notifier; }
- (void)setInstructionsForTest:(NSString *)s { [self chatInstructions:nil]; [instrText setString:s];
    NSButton *b = [[[NSButton alloc] init] autorelease]; [b setTag:1]; [self performSelector:@selector(instructionsDone:) withObject:b]; }
- (BOOL)atBottom {
    NSView *dv = [[[web mainFrame] frameView] documentView];
    return NSMaxY ([dv visibleRect]) >= NSHeight ([dv bounds]) - 2;
}
@end

@implementation PCAppController (UITest)

- (BOOL)idle { return ![[main currentSession] isBusy]; }

- (void)finish {
    [PCKeychain removeSecretForAccount:@"api-key"];
    http (@"POST", @"/_ctl/quit", nil);
    [[NSDistributedNotificationCenter defaultCenter] postNotificationName:@"PPCFakeGrowlQuit" object:nil userInfo:nil deliverImmediately:YES];
    printf ("%d steps, %d failed\n", steps, failures);
    exit (failures > 0);
}

- (void)runUITest {
    dir = [uiTestDir retain];
    NSString *bid = [[NSBundle mainBundle] bundleIdentifier];
    expect ([bid hasSuffix:@".uitest"], [NSString stringWithFormat:@"test copy has its own bundle id (%@)", bid]);
    if (![bid hasSuffix:@".uitest"]) exit (1);
    [PCKeychain removeSecretForAccount:@"api-key"];

    /* updates: Sparkle in the bundle, its keys set, Check for Updates in the app menu */
    NSDictionary *info = [[NSBundle mainBundle] infoDictionary];
    NSMenu *appMenu = [[[NSApp mainMenu] itemAtIndex:0] submenu];
    int cu = [appMenu indexOfItemWithTitle:@"Check for Updates..."];
    expect (NSClassFromString (@"SUUpdater") != nil && [[info objectForKey:@"SUFeedURL"] hasPrefix:@"https://"] &&
            [[info objectForKey:@"SUPublicEDKey"] length] == 44 && cu == 1 &&
            [[appMenu itemAtIndex:cu] action] == @selector(checkForUpdates:) && [[appMenu itemAtIndex:cu] target] == self,
            @"Sparkle: framework loaded, feed + public key set, Check for Updates in the app menu");
    expect ([[info objectForKey:@"CFBundleIconFile"] isEqual:@"ppcCode"] &&
            [[NSFileManager defaultManager] fileExistsAtPath:[[NSBundle mainBundle] pathForResource:@"ppcCode" ofType:@"icns"]] &&
            [[NSApp applicationIconImage] isValid], @"the app icon is in the bundle");

    /* the fake API */
    NSString *portFile = [dir stringByAppendingPathComponent:@"port"];
    NSTask *fake = [[NSTask alloc] init];
    [fake setLaunchPath:[NSString stringWithUTF8String:getenv ("PPCCODE_TEST_PYTHON")]];
    [fake setArguments:[NSArray arrayWithObjects:[NSString stringWithUTF8String:getenv ("PPCCODE_TEST_FAKE")], portFile, @"--key", @"sk-test-key", nil]];
    [fake launch];
    int port = 0;
    WAIT ((port = [[NSString stringWithContentsOfFile:portFile] intValue]) > 0, 10);
    base = [[NSString alloc] initWithFormat:@"http://127.0.0.1:%d", port];
    [[NSUserDefaults standardUserDefaults] setObject:base forKey:@"APIBaseURL"];
    expect (port > 0, @"fake API running");

    /* the fake Growl, standing in for GrowlHelperApp */
    NSTask *growl = [[NSTask alloc] init];
    [growl setLaunchPath:[[NSBundle bundleWithPath:[NSString stringWithUTF8String:getenv ("PPCCODE_TEST_FAKE_GROWL")]] executablePath]];
    [growl setEnvironment:[NSDictionary dictionaryWithObject:[dir stringByAppendingPathComponent:@"growl.plist"] forKey:@"FAKE_GROWL_LOG"]];
    [growl launch];
    expect (WAIT ([PCNotifier isGrowlRunning], 10), @"fake Growl running");

    NSWindow *w = [main window];
    PCMainWindow *m = main;
    expect (WAIT ([[m html:@"msgs"] rangeOfString:@"Set your API key"].location != NSNotFound, 10), @"empty chat asks for a key");
    expect ([w isVisible] && [m rows] == 0, @"window up, no chats yet");
    snap (w, @"01-empty");

    /* --- layout: the saved frame (the Makefile writes one), then sizes --- */
    NSSize cs0 = [[w contentView] frame].size;
    expect (fabs (cs0.width - 1100) < 1 && fabs (cs0.height - 740) < 1,
            [NSString stringWithFormat:@"window opens at its saved size (%.0fx%.0f)", cs0.width, cs0.height]);
    checkLayout (m, @"layout at the saved size");
    snap (w, @"00-layout-saved");
    NSSize cmin = [w contentMinSize];
    expect (cmin.width >= 719.5 && cmin.height >= 459.5, [NSString stringWithFormat:@"window has a minimum size (%.0fx%.0f)", cmin.width, cmin.height]);
    resizeTo (w, cmin.width, cmin.height);
    checkLayout (m, @"layout at the minimum size");
    snap (w, @"00-layout-min");
    resizeTo (w, 1400, 1000);
    checkLayout (m, @"layout at 1400x1000");
    expect (fabs (NSWidth ([[[[m splitT] subviews] objectAtIndex:0] frame]) - 230) < 1, @"the chat list keeps its width as the window grows");
    snap (w, @"00-layout-large");
    /* dragging the divider (as NSSplitView does: set the frames, then notify) */
    NSSplitView *sp = [m splitT];
    NSView *lp = [[sp subviews] objectAtIndex:0], *rp = [[sp subviews] objectAtIndex:1];
    float dtk = [sp dividerThickness];
    [lp setFrame:NSMakeRect (0, 0, 300, NSHeight ([sp bounds]))];
    [rp setFrame:NSMakeRect (300 + dtk, 0, NSWidth ([sp bounds]) - 300 - dtk, NSHeight ([sp bounds]))];
    [[NSNotificationCenter defaultCenter] postNotificationName:NSSplitViewDidResizeSubviewsNotification object:sp];
    resizeTo (w, 720, 460);
    resizeTo (w, 1200, 800);
    checkLayout (m, @"layout after dragging the divider");
    expect (fabs (NSWidth ([lp frame]) - 300) < 1 && [[NSUserDefaults standardUserDefaults] floatForKey:@"ListWidth"] == 300,
            @"a dragged list width is kept (and saved) through a small window");
    resizeTo (w, 900, 640);
    checkLayout (m, @"layout at 900x640");

    /* --- key sheet, first message --- */
    [m typeText:@"Hello **world**"];
    [m send:nil];
    expect (WAIT ([[self keySheet] isVisible], 5), @"Send without a key opens the key sheet");
    [self typeKey:@"sk-wrong"];
    [self checkKey:nil];
    expect (WAIT ([[self keyMessageText] rangeOfString:@"refused"].location != NSNotFound, 10), @"a wrong key is refused (checked with the API)");
    snap ([self keySheet], @"02-keysheet");
    [self typeKey:@"sk-test-key"];
    [self checkKey:nil];
    expect (WAIT (![[self keySheet] isVisible], 10), @"the right key is saved, the sheet closes");
    expect ([[PCKeychain secretForAccount:@"api-key"] isEqual:@"sk-test-key"], @"key in the keychain (test bundle id's item)");
    expect (WAIT ([[m currentSession] isBusy] || [[m html:@"msgs"] rangeOfString:@"Echo"].location != NSNotFound, 5), @"...and the message goes out");
    expect (WAIT ([self idle] && [[m html:@"msgs"] rangeOfString:@"Echo: Hello <strong>world</strong>"].location != NSNotFound, 15),
            @"reply rendered as Markdown");
    expect ([[m html:@"msgs"] rangeOfString:@"Hello **world**"].location != NSNotFound, @"the user's text shown as typed");
    PCConversation *c1 = [[m currentSession] conversation];
    expect ([[c1 title] isEqual:@"Hello **world**"] && [m rows] == 1, @"chat titled from the first line, listed");
    NSString *cfile = [[[[library supportDir] stringByAppendingPathComponent:@"Conversations"] stringByAppendingPathComponent:[c1 ident]] stringByAppendingPathExtension:@"plist"];
    expect ([[NSFileManager defaultManager] fileExistsAtPath:cfile], @"conversation saved to disk");
    expect ([[m status] rangeOfString:@"This chat so far: $"].location != NSNotFound, [NSString stringWithFormat:@"cost shown (%@)", [m status]]);
    expect ([[[lastMessagesReq () objectForKey:@"body"] objectForKey:@"thinking"] objectForKey:@"block_binding"] != nil &&
            [[[[[lastMessagesReq () objectForKey:@"body"] objectForKey:@"thinking"] objectForKey:@"block_binding"] objectForKey:@"prefix_mismatch_behavior"] isEqual:@"drop_block"],
            @"the app sends prefix_mismatch_behavior drop_block");
    expect ([[[lastMessagesReq () objectForKey:@"headers"] objectForKey:@"user-agent"] hasPrefix:[@"ppcCode/" stringByAppendingString:[[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"]]], @"user agent names the app version");
    snap (w, @"03-first-reply");

    /* --- streaming shows up while it happens --- */
    int before = [m liveRenders];
    script ([NSArray arrayWithObject:[NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithInt:3], @"chunk",
             [NSNumber numberWithDouble:0.03], @"delay", @"Streaming text arrives a few letters at a time, and the window shows it as it comes in, well before the end.", @"text", nil]]);
    [m typeText:@"stream please"];
    [m send:nil];
    expect (WAIT ([[m html:@"live"] rangeOfString:@"Streaming text"].location != NSNotFound, 10), @"partial reply visible while streaming");
    expect ([[m sendTitle] isEqual:@"Stop"], @"Send turns into Stop");
    expect (WAIT ([self idle], 15) && [m liveRenders] - before >= 4, [NSString stringWithFormat:@"live part redrawn %d times (throttled)", [m liveRenders] - before]);
    expect ([[m html:@"live"] length] == 0 && [[m sendTitle] isEqual:@"Send"], @"done: live part cleared, Send back");

    /* --- Markdown, and nothing the model writes can run --- */
    NSString *md = @"## Heading\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\n```python\nprint(\"hi\")\n```\n\n<script>alert(1)</script> <b>bold?</b>\n\n![img](http://example.com/x.png) [a link](https://example.com/page)";
    script ([NSArray arrayWithObject:D (@"text", md)]);
    [m typeText:@"show me markdown"];
    [m send:nil];
    WAIT ([self idle], 15);
    NSString *h = [m html:@"msgs"];
    expect ([h rangeOfString:@"<h2>Heading</h2>"].location != NSNotFound && [m count:@"table"] == 1, @"heading + table rendered");
    expect ([m count:@"script"] == 0 && [h rangeOfString:@"&lt;script&gt;"].location != NSNotFound && [m count:@"b"] == 0, @"raw HTML from the reply is shown as text, never run");
    expect ([h rangeOfString:@"ppccode:copy/"].location != NSNotFound, @"code block has a Copy link");
    NSRange cr = [h rangeOfString:@"ppccode:copy/"];
    NSString *copyCmd = [[[h substringFromIndex:cr.location + 8] componentsSeparatedByString:@"\""] objectAtIndex:0];
    [[NSPasteboard generalPasteboard] declareTypes:[NSArray arrayWithObject:NSStringPboardType] owner:nil];
    [[NSPasteboard generalPasteboard] setString:@"" forType:NSStringPboardType];
    [m handleCommand:copyCmd];
    expect ([[[NSPasteboard generalPasteboard] stringForType:NSStringPboardType] hasPrefix:@"print(\"hi\")"], @"Copy puts the code on the pasteboard");
    NSURLRequest *remote = [NSURLRequest requestWithURL:[NSURL URLWithString:@"http://example.com/x.png"]];
    expect ([m webView:[m web] resource:nil willSendRequest:remote redirectResponse:nil fromDataSource:nil] == nil, @"remote image loads are blocked");
    expect (![[[m web] preferences] isJavaScriptEnabled], @"JavaScript is off in the chat view");
    expect ([h rangeOfString:@"[image: img]</a>"].location != NSNotFound && [m count:@"img"] == 0, @"images in a reply become links");
    expect (WAIT ([m atBottom], 2), @"the chat is scrolled to the newest reply");
    snap (w, @"04-markdown");

    /* --- thinking --- */
    [c1 setShowThinking:YES];
    [m typeText:@"think about it"];
    [m send:nil];
    WAIT ([self idle], 15);
    int idx = (int) [[c1 messages] count] - 1;
    NSString *tid = [NSString stringWithFormat:@"%d-0", idx];
    expect ([[m html:@"msgs"] rangeOfString:[@"t-" stringByAppendingString:tid]].location != NSNotFound &&
            [[m html:@"msgs"] rangeOfString:@"Considering: think about it"].location != NSNotFound, @"thinking summary kept, collapsed");
    [m handleCommand:[@"toggle/" stringByAppendingString:tid]];
    expect ([[m html:@"msgs"] rangeOfString:@"class=\"think open\""].location != NSNotFound, @"Thinking link opens it");
    snap (w, @"05-thinking");
    [m handleCommand:[@"toggle/" stringByAppendingString:tid]];
    expect ([[m html:@"msgs"] rangeOfString:@"class=\"think open\""].location == NSNotFound, @"...and closes it");
    [c1 setShowThinking:NO];

    /* --- stop, regenerate --- */
    script ([NSArray arrayWithObject:[NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithInt:1], @"chunk",
             [NSNumber numberWithDouble:0.05], @"delay", @"This is a long answer that will be stopped part way through by the user.", @"text", nil]]);
    [m typeText:@"long one"];
    [m send:nil];
    WAIT ([[m html:@"live"] rangeOfString:@"This is"].location != NSNotFound, 10);
    [m stop:nil];
    expect (WAIT ([self idle], 10) && [[m html:@"msgs"] rangeOfString:@"Stopped"].location != NSNotFound, @"Stop ends the reply, marked Stopped");
    unsigned nmsgs = [[c1 messages] count];
    expect ([[m html:@"msgs"] rangeOfString:@"ppccode:regenerate"].location != NSNotFound, @"last reply offers Regenerate");
    [m handleCommand:@"regenerate"];
    expect (WAIT ([self idle] && [[[c1 messages] lastObject] text] != nil && [[[[c1 messages] lastObject] text] isEqual:@"Echo: long one"], 15) &&
            [[c1 messages] count] == nmsgs, @"Regenerate replaces the stopped reply");

    /* --- an error, then Try again --- */
    script ([NSArray arrayWithObject:[NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithInt:400], @"status",
             @"invalid_request_error", @"type", @"scripted trouble", @"message", nil]]);
    [m typeText:@"this fails"];
    [m send:nil];
    expect (WAIT ([self idle] && [[m html:@"msgs"] rangeOfString:@"scripted trouble"].location != NSNotFound, 10) &&
            [[m html:@"msgs"] rangeOfString:@"ppccode:retry"].location != NSNotFound, @"an API error is shown with Try again");
    snap (w, @"06-error");
    [m handleCommand:@"retry"];
    expect (WAIT ([self idle] && [[[[c1 messages] lastObject] text] isEqual:@"Echo: this fails"], 10) &&
            [[m html:@"msgs"] rangeOfString:@"scripted trouble"].location == NSNotFound, @"Try again works, the error goes away");

    /* --- edit the last message --- */
    [m handleCommand:@"edit"];
    expect ([[m inputText] isEqual:@"this fails"] && [[[[c1 messages] lastObject] role] isEqual:@"assistant"], @"Edit puts the last message back in the box, cuts it off the chat");
    [m typeText:@"this was edited"];
    [m send:nil];
    expect (WAIT ([self idle] && [[[[c1 messages] lastObject] text] isEqual:@"Echo: this was edited"], 10), @"edited message sent");

    /* --- attachments --- */
    NSString *att = [dir stringByAppendingPathComponent:@"attach"];
    [[NSFileManager defaultManager] createDirectoryAtPath:att attributes:nil];
    NSString *notes = [att stringByAppendingPathComponent:@"notes.md"], *tiff = [att stringByAppendingPathComponent:@"scan.tiff"],
             *zip = [att stringByAppendingPathComponent:@"stuff.zip"];
    [@"# Notes\nThe secret is periwinkle.\n" writeToFile:notes atomically:YES encoding:NSUTF8StringEncoding error:nil];
    {
        CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB ();
        CGContextRef g = CGBitmapContextCreate (NULL, 40, 30, 8, 160, cs, kCGImageAlphaPremultipliedLast);
        CGContextSetRGBFillColor (g, 0, 0.6, 0, 1); CGContextFillRect (g, CGRectMake (0, 0, 40, 30));
        CGImageRef img = CGBitmapContextCreateImage (g);
        CFURLRef u = CFURLCreateFromFileSystemRepresentation (NULL, (const UInt8 *) [tiff fileSystemRepresentation], strlen ([tiff fileSystemRepresentation]), false);
        CGImageDestinationRef d = CGImageDestinationCreateWithURL (u, CFSTR ("public.tiff"), 1, NULL);
        CGImageDestinationAddImage (d, img, NULL); CGImageDestinationFinalize (d);
        CFRelease (d); CFRelease (u); CGImageRelease (img); CGContextRelease (g); CGColorSpaceRelease (cs);
    }
    unsigned char z[] = { 'P', 'K', 3, 4, 0, 0, 0, 0 };
    [[NSData dataWithBytes:z length:sizeof z] writeToFile:zip atomically:YES];
    [m addAttachmentPaths:[NSArray arrayWithObjects:notes, tiff, zip, nil]];
    expect ([[m stripLabels] count] == 3, @"three attachments in the strip");
    expect (WAIT ([[[m stripLabels] componentsJoinedByString:@"|"] rangeOfString:@"uploading"].location == NSNotFound &&
                  [[[m stripLabels] componentsJoinedByString:@"|"] rangeOfString:@"preparing"].location == NSNotFound, 15),
            [NSString stringWithFormat:@"uploads finish (%@)", [[m stripLabels] componentsJoinedByString:@" | "]]);
    expect ([[[m stripLabels] objectAtIndex:2] rangeOfString:@"failed"].location != NSNotFound, @"the zip is refused (failed chip)");
    snap (w, @"07-attachments");
    int up1 = uploads ();
    [m typeText:@"What are these?"];
    [m send:nil];
    WAIT ([self idle], 15);
    NSArray *content = [[[[lastMessagesReq () objectForKey:@"body"] objectForKey:@"messages"] lastObject] objectForKey:@"content"];
    NSMutableArray *types = [NSMutableArray array];
    NSEnumerator *te = [content objectEnumerator];
    NSDictionary *tb;
    while ((tb = [te nextObject])) [types addObject:[tb objectForKey:@"type"]];
    expect ([[types componentsJoinedByString:@","] isEqual:@"document,image,text"], [NSString stringWithFormat:@"sent: %@ (the failed one left out)", [types componentsJoinedByString:@","]]);
    expect ([[m html:@"msgs"] rangeOfString:@"notes.md"].location != NSNotFound && [[m html:@"msgs"] rangeOfString:@"scan.tiff"].location != NSNotFound,
            @"the message shows its attachments");
    expect ([[m stripLabels] count] == 0, @"strip cleared after sending");
    [m addAttachmentPaths:[NSArray arrayWithObject:notes]];
    expect (WAIT ([[m stripLabels] count] == 1 && [[[m stripLabels] objectAtIndex:0] rangeOfString:@"("].location == NSNotFound, 10) && uploads () == up1,
            @"the same file again: ready at once, no second upload");
    [m typeText:@"again"];
    [m send:nil];
    WAIT ([self idle], 15);
    snap (w, @"08-sent-attachments");

    /* --- a file dropped on the input box becomes an attachment, not its path --- */
    {
        NSPasteboard *pb = [NSPasteboard pasteboardWithName:@"ppcCodeTestDrag"];
        [pb declareTypes:[NSArray arrayWithObjects:NSFilenamesPboardType, NSStringPboardType, nil] owner:nil];
        [pb setPropertyList:[NSArray arrayWithObject:notes] forType:NSFilenamesPboardType];
        [pb setString:notes forType:NSStringPboardType];
        FakeDrag *fd = [[[FakeDrag alloc] initWithPasteboard:pb] autorelease];
        [m typeText:@""];
        NSTextView *box = [m inputView];
        BOOL took = [box draggingEntered:fd] == NSDragOperationCopy && [box prepareForDragOperation:fd] && [box performDragOperation:fd];
        [box concludeDragOperation:fd];
        expect (took && [[m inputText] length] == 0 && WAIT ([[m stripLabels] count] == 1, 10) &&
                [[[m stripLabels] objectAtIndex:0] hasPrefix:@"notes.md"], @"a file dropped on the text box is attached (its path isn't typed)");
        [m handleCommand:@"noop"];
        [[m inputView] setString:@""];
        [m clearAttachmentsForTest];
    }

    /* --- a second chat while the first is writing --- */
    script ([NSArray arrayWithObject:[NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithInt:2], @"chunk",
             [NSNumber numberWithDouble:0.05], @"delay", @"A slow reply that keeps going while you look at another chat for a while.", @"text", nil]]);
    [m typeText:@"slow in chat one"];
    [m send:nil];
    WAIT ([[m currentSession] isBusy], 5);
    [m newChat:nil];
    PCConversation *c2 = [[m currentSession] conversation];
    expect (c2 != c1 && [[m html:@"live"] length] == 0, @"New Chat while chat one is still writing");
    NSString *only = [att stringByAppendingPathComponent:@"only-here.txt"];
    [@"used by one chat only" writeToFile:only atomically:YES encoding:NSUTF8StringEncoding error:nil];
    [m addAttachmentPaths:[NSArray arrayWithObject:only]];
    WAIT ([[m stripLabels] count] == 1 && [[[m stripLabels] objectAtIndex:0] rangeOfString:@"("].location == NSNotFound, 10);
    [m typeText:@"quick in chat two"];
    [m send:nil];
    expect (WAIT ([self idle], 15) && [[[[c2 messages] lastObject] text] isEqual:@"Echo: quick in chat two"], @"chat two answered");
    [m showConversation:c1];
    BOOL stillLive = [[m currentSession] isBusy] && [[m html:@"live"] length] > 0;
    expect (WAIT ([self idle], 15) && [[[[c1 messages] lastObject] text] hasPrefix:@"A slow reply"], stillLive ? @"back in chat one: still streaming, then done" : @"chat one finished in the background");
    expect ([m rows] == 2, @"two chats listed");

    /* --- Growl: a notice when a reply ends in a chat you aren't looking at --- */
    expect ([PCSettings growlNotices], @"Growl notices are on by default");
    NSArray *all = [NSArray arrayWithObjects:@"Reply finished", @"Reply failed", @"Needs your OK", nil];
    /* (Growl takes the registration as a file: the fake logs "regdict") */
    expect (WAIT ([growlEvents (@"regdict") count] > 0, 10) &&
            [[[growlEvents (@"regdict") lastObject] objectForKey:GROWL_APP_NAME] isEqual:@"ppcCode"] &&
            [[[growlEvents (@"regdict") lastObject] objectForKey:GROWL_NOTIFICATIONS_DEFAULT] isEqual:all],
            @"registered with Growl: Reply finished, Reply failed, Needs your OK");
    [PCMainWindow setInFrontForTest:1];   /* gui-run's apps never become active */
    unsigned n0 = [growlEvents (@"post") count];
    script ([NSArray arrayWithObject:[NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithInt:2], @"chunk",
             [NSNumber numberWithDouble:0.05], @"delay", @"Growl me: peas and herbs share the sunny corner by the path.", @"text", nil]]);
    [m typeText:@"notify me"];
    [m send:nil];
    WAIT ([[m currentSession] isBusy], 5);
    [m showConversation:c2];
    expect (WAIT ([growlEvents (@"post") count] == n0 + 1, 15), @"a reply that ends while another chat is shown: one notice");
    NSDictionary *note = [growlEvents (@"post") lastObject];
    expect ([[note objectForKey:GROWL_NOTIFICATION_NAME] isEqual:@"Reply finished"] && [[note objectForKey:GROWL_NOTIFICATION_TITLE] isEqual:[c1 title]] &&
            [[note objectForKey:GROWL_NOTIFICATION_DESCRIPTION] hasPrefix:@"Growl me: peas and herbs share"],
            [NSString stringWithFormat:@"the notice: Reply finished, the chat's title, the start of the reply (%@)", [note objectForKey:GROWL_NOTIFICATION_DESCRIPTION]]);
    [[m notifierT] performSelector:@selector(growlNotificationWasClicked:) withObject:[c1 ident]];
    expect ([[m currentSession] conversation] == c1, @"clicking the notice shows that chat");
    [m typeText:@"no notice please"];
    [m send:nil];
    WAIT ([self idle], 15);
    spin (0.5);
    expect ([growlEvents (@"post") count] == n0 + 1, @"no notice for the chat you're looking at");
    /* ppcCode in the background: a failure in the chat on screen gets one */
    script ([NSArray arrayWithObject:[NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithInt:400], @"status",
             @"invalid_request_error", @"type", @"scripted trouble", @"message", nil]]);
    [PCMainWindow setInFrontForTest:0];
    [m typeText:@"this fails"];
    [m send:nil];
    expect (WAIT ([growlEvents (@"post") count] == n0 + 2, 10) &&
            [[[growlEvents (@"post") lastObject] objectForKey:GROWL_NOTIFICATION_NAME] isEqual:@"Reply failed"] &&
            [[[growlEvents (@"post") lastObject] objectForKey:GROWL_NOTIFICATION_DESCRIPTION] rangeOfString:@"scripted trouble"].location != NSNotFound,
            @"ppcCode in the background: a failed reply gets a Reply failed notice");
    /* notices off: nothing */
    [PCSettings setGrowlNotices:NO];
    [m handleCommand:@"retry"];
    WAIT ([self idle] && [[[[c1 messages] lastObject] text] isEqual:@"Echo: this fails"], 10);
    spin (0.5);
    expect ([growlEvents (@"post") count] == n0 + 2, @"notices turned off: none, even with ppcCode in the background");
    [PCSettings setGrowlNotices:YES];
    [PCMainWindow setInFrontForTest:1];

    /* --- delete chat two: its own attachment goes too --- */
    unsigned filesBefore = [serverFiles () count];
    [m showConversation:c2];
    [m reallyDelete];
    expect (WAIT ([serverFiles () count] == filesBefore - 1, 10), @"deleting a chat removes the upload only it used");
    expect ([m rows] == 1 && [[m currentSession] conversation] == c1, @"back to the remaining chat");

    /* --- web search + citations, refusal --- */
    script ([NSArray arrayWithObject:D (@"web_search", [NSNumber numberWithBool:YES])]);
    [m typeText:@"search the web"];
    [m send:nil];
    WAIT ([self idle], 15);
    h = [m html:@"msgs"];
    expect ([h rangeOfString:@"Searched the web for"].location != NSNotFound && [h rangeOfString:@"Sources:"].location != NSNotFound &&
            [h rangeOfString:@"[1]</a></sup></p>"].location != NSNotFound, @"web search: what was searched, citation, sources");
    WAIT ([m atBottom], 2);
    snap (w, @"09-search");
    script ([NSArray arrayWithObject:D (@"refusal", @"pre")]);
    [m typeText:@"refuse this"];
    [m send:nil];
    expect (WAIT ([self idle] && [[m html:@"msgs"] rangeOfString:@"Claude declined this request (cyber)"].location != NSNotFound, 10), @"refusal shown");

    /* --- keys --- */
    expect (PCReturnSends (0) && !PCReturnSends (NSShiftKeyMask) && !PCReturnSends (NSAlternateKeyMask), @"Return sends; Shift/Option-Return = new line");

    /* ===== slice 4: preferences, per-chat settings, chat instructions, projects ===== */
    [self showPreferences:nil];
    PCPrefsWindow *pw = [self prefs];
    expect ([[pw window] isVisible] && [[pw spentText] rangeOfString:@"All saved chats so far: $"].location != NSNotFound,
            [NSString stringWithFormat:@"Preferences open, total spent shown (%@)", [pw spentText]]);
    PCSelectValue ([pw modelPopUp], @"claude-haiku-5-5");
    PCSelectValue ([pw effortPopUp], @"low");
    [[pw thinkingBox] setState:NSOnState];
    [[pw webBox] setState:NSOffState];
    expect ([[pw growlBox] state] == NSOnState && [[pw growlStateText] isEqual:@"Growl is running."],
            [NSString stringWithFormat:@"Preferences: Growl notices on, Growl's state (%@)", [pw growlStateText]]);
    [[pw growlBox] setState:NSOffState];
    [pw changed:nil];
    expect (![PCSettings growlNotices], @"the checkbox turns Growl notices off");
    [[pw growlBox] setState:NSOnState];
    [pw changed:nil];
    [[pw instructionsView] setString:@"Be brief."];
    [[pw window] performClose:nil];
    snap ([pw window], @"10-prefs");
    expect ([[PCSettings defaultModel] isEqual:@"claude-haiku-5-5"] && [[PCSettings defaultEffort] isEqual:@"low"] && [PCSettings showThinking] &&
            ![PCSettings webTools] && [[PCSettings instructions] isEqual:@"Be brief."], @"preferences saved");
    [m newChat:nil];
    PCConversation *c3 = [[m currentSession] conversation];
    expect ([PCSelectedValue ([m modelPop]) isEqual:@"claude-haiku-5-5"] && [PCSelectedValue ([m effortPop]) isEqual:@"low"] &&
            [[m thinkBox] state] == NSOnState && [[m webBoxT] state] == NSOffState && [[m webBoxT] isEnabled], @"a new chat starts with the defaults; web search still changeable");
    [[m webBoxT] setState:NSOnState];
    [m performSelector:@selector(chatSettingChanged:) withObject:nil];
    expect ([c3 webTools], @"web search turned on for this chat before it starts");
    [m typeText:@"defaults test"];
    [m send:nil];
    WAIT ([self idle], 15);
    NSDictionary *b3 = [lastMessagesReq () objectForKey:@"body"];
    expect ([[b3 objectForKey:@"model"] isEqual:@"claude-haiku-5-5"] && [[[b3 objectForKey:@"output_config"] objectForKey:@"effort"] isEqual:@"low"] &&
            [[[b3 objectForKey:@"thinking"] objectForKey:@"display"] isEqual:@"summarized"] && [[b3 objectForKey:@"tools"] count] == 2 &&
            [[[[b3 objectForKey:@"system"] objectAtIndex:0] objectForKey:@"text"] isEqual:@"Be brief."] && [b3 objectForKey:@"fallbacks"] == nil,
            @"request: haiku, low effort, thinking summaries, web tools, the instructions, no fallbacks");
    expect (![[m webBoxT] isEnabled], @"web search fixed once the chat has started");
    snap (w, @"11-chat-settings");
    PCSelectValue ([m modelPop], @"claude-sonnet-5-5");
    PCSelectValue ([m effortPop], @"high");
    [[m thinkBox] setState:NSOffState];
    [m performSelector:@selector(chatSettingChanged:) withObject:nil];
    [m setInstructionsForTest:@"Answer in French."];
    [m typeText:@"switched"];
    [m send:nil];
    WAIT ([self idle], 15);
    NSDictionary *b4 = [lastMessagesReq () objectForKey:@"body"];
    NSArray *ms4 = [b4 objectForKey:@"messages"];
    expect ([[b4 objectForKey:@"model"] isEqual:@"claude-sonnet-5-5"] && [[[b4 objectForKey:@"output_config"] objectForKey:@"effort"] isEqual:@"high"] &&
            [[[b4 objectForKey:@"thinking"] objectForKey:@"display"] isEqual:@"omitted"] && [[b4 objectForKey:@"fallbacks"] isEqual:@"default"],
            @"switched to Sonnet, high effort, thinking hidden mid-chat");
    expect ([[[b4 objectForKey:@"system"] objectAtIndex:0] objectForKey:@"text"] != nil &&
            [[[[b4 objectForKey:@"system"] objectAtIndex:0] objectForKey:@"text"] isEqual:@"Be brief."] &&
            [[[ms4 lastObject] objectForKey:@"role"] isEqual:@"system"] && [[[ms4 lastObject] objectForKey:@"content"] rangeOfString:@"Answer in French."].location != NSNotFound,
            @"chat instructions changed: system prompt kept, the change appended after the message");
    expect ([[c3 currentInstructions] isEqual:@"Answer in French."] && [[m html:@"msgs"] rangeOfString:@"instructions for this chat changed"].location != NSNotFound,
            @"the change is shown in the chat");
    expect ([[[lastMessagesReq () objectForKey:@"input_transformations"] description] rangeOfString:@"prefix_binding"].location == NSNotFound,
            @"nothing in the history was edited (only a model switch)");

    /* projects: New Project is a draft (Cancel drops it and its files) */
    NSString *plan = [att stringByAppendingPathComponent:@"plan.txt"];
    [@"Beds: 4. Tomatoes in bed 2." writeToFile:plan atomically:YES encoding:NSUTF8StringEncoding error:nil];
    unsigned files0 = [serverFiles () count];
    [m newProject:nil];
    PCProjectWindow *prw = [m projectWindowT];
    expect ([[prw window] isVisible] && [prw isDraft] && [[library projects] count] == 0 &&
            [[prw visibleButtons] isEqual:[NSArray arrayWithObjects:@"Create Project", @"Cancel", nil]],
            [NSString stringWithFormat:@"New Project: a draft with Create Project + Cancel (%@)", [[prw visibleButtons] componentsJoinedByString:@", "]]);
    snap ([prw window], @"12-new-project");
    [prw setName:@"Scratch" instructions:@"none"];
    [prw addPaths:[NSArray arrayWithObject:plan]];
    WAIT ([prw uploadingCount] == 0 && [[[prw project] files] count] == 1, 10);
    expect ([serverFiles () count] == files0 + 1 && [[library projects] count] == 0, @"a draft's file uploads; the draft is not saved");
    [prw cancel:nil];
    expect (![[prw window] isVisible] && [[library projects] count] == 0 && WAIT ([serverFiles () count] == files0, 10),
            @"Cancel: no project, its uploaded file deleted");
    [m newProject:nil];
    [prw setName:@"Scratch 2" instructions:@""];
    [[prw window] performClose:nil];
    expect ([[library projects] count] == 0, @"closing a draft's window drops it too");

    expect ([[[m navButton:0] title] hasSuffix:@"New Chat"] && [[[m navButton:1] title] hasSuffix:@"Search"] && [[[m navButton:2] title] hasSuffix:@"New Project"],
            @"sidebar rows: New Chat, Search, New Project");
    [[m navButton:2] performClick:nil];
    expect ([[prw window] isVisible] && [prw isDraft], @"the New Project row opens New Project");
    [prw setName:@"Garden" instructions:@"You help plan a vegetable garden."];
    [prw addPaths:[NSArray arrayWithObject:plan]];
    expect (WAIT ([prw uploadingCount] == 0 && [[[prw project] files] count] == 1, 10) && [[prw infoText] rangeOfString:@"tokens to each new chat"].location != NSNotFound,
            [NSString stringWithFormat:@"project file uploaded; cost note (%@)", [prw infoText]]);
    [prw create:nil];
    PCProject *garden = [[library projects] count] == 1 ? [[library projects] objectAtIndex:0] : nil;
    PCConversation *early = [[m currentSession] conversation];
    expect (garden != nil && [[garden name] isEqual:@"Garden"] && ![[prw window] isVisible] && [library projectOf:early] == garden &&
            [[m outlineT] selectedRow] == -1,
            @"Create Project: saved, listed, a new (unsent, unlisted) chat in it");
    expect ([[[m rowItems] objectAtIndex:0] isEqual:garden] && [[[m rowItems] objectAtIndex:1] isEqual:@"Chats"] && [m rows] == 2 &&
            ![[m outlineT] isExpandable:garden] && [m outlineView:[m outlineT] heightOfRowByItem:garden] == 34,
            [NSString stringWithFormat:@"the list: the empty project (no triangle, no New chat row), then Chats with the other two (%@)", [[m rowItems] description]]);
    [m typeText:@"What goes in bed 2?"];
    [m send:nil];
    WAIT ([self idle], 15);
    NSDictionary *b5 = [lastMessagesReq () objectForKey:@"body"];
    NSArray *c5 = [[[b5 objectForKey:@"messages"] objectAtIndex:0] objectForKey:@"content"];
    expect ([[[c5 objectAtIndex:0] objectForKey:@"type"] isEqual:@"document"] && [[[c5 objectAtIndex:1] objectForKey:@"type"] isEqual:@"text"] &&
            [[[[b5 objectForKey:@"system"] objectAtIndex:0] objectForKey:@"text"] isEqual:@"Be brief.\n\nYou help plan a vegetable garden."],
            @"the project's chat starts with its file and instructions");
    NSOutlineView *ov = [m outlineT];
    expect ([m rows] == 3 && [ov levelForItem:early] == 1 && parentOf (ov, early) == garden && [ov itemAtRow:[ov selectedRow]] == early &&
            [[m headerText] rangeOfString:@"(Garden)"].location != NSNotFound, @"the sent chat is listed inside the project, selected; header names it");
    snap (w, @"13-sidebar");

    /* open and close a project: its triangle, or a click on its row */
    [ov collapseItem:garden];
    expect ([m rows] == 2 && [ov selectedRow] == -1 && [[m currentSession] conversation] == early &&
            [[[NSUserDefaults standardUserDefaults] arrayForKey:@"CollapsedProjects"] containsObject:[garden ident]],
            @"closing the project hides its chats (remembered), the chat stays open");
    [m reloadList];
    expect ([m rows] == 2, @"still closed after the list reloads");
    [m clickRowItem:garden];
    expect ([m rows] == 3 && [ov isItemExpanded:garden] && [ov itemAtRow:[ov selectedRow]] == garden && [[m currentSession] conversation] == early,
            @"clicking the project's row opens it and highlights it (no new chat; the chat stays open)");
    [m clickRowItem:garden];
    expect ([m rows] == 2 && ![ov isItemExpanded:garden], @"and clicking again closes it");
    [ov expandItem:garden];
    expect ([m rows] == 3 && ![[[NSUserDefaults standardUserDefaults] arrayForKey:@"CollapsedProjects"] containsObject:[garden ident]] &&
            [ov itemAtRow:[ov selectedRow]] == garden, @"opening it shows them again (the project still highlighted)");
    [m clickRowItem:early];
    expect ([ov itemAtRow:[ov selectedRow]] == early && [[m currentSession] conversation] == early, @"clicking the chat moves the highlight back to it");

    /* right-click > New Chat in Project starts a chat in the project; New Chat starts one without */
    NSMenu *pm = [m menuForItem:garden], *cm = [m menuForItem:early];
    NSMenuItem *nci = [pm itemAtIndex:0];
    expect ([[nci title] isEqual:@"New Chat in Project"], @"a project's menu starts with New Chat in Project");
    [[nci target] performSelector:[nci action] withObject:nci];
    PCConversation *fresh = [[m currentSession] conversation];
    expect (fresh != early && ![fresh isLocked] && [library projectOf:fresh] == garden && [[m rowItems] count] == 5 &&
            [[m headerText] rangeOfString:@"(Garden)"].location != NSNotFound, @"New Chat in Project: a new chat in the project (no extra rows)");
    [m newChat:nil];
    expect ([library projectOf:[[m currentSession] conversation]] == nil, @"New Chat: a chat without a project");
    NSMenu *mv = [[cm itemWithTitle:@"Move to Project"] submenu];
    NSArray *pmt = [[pm itemArray] valueForKey:@"title"], *cmt = [[cm itemArray] valueForKey:@"title"];
    expect ([pmt isEqual:[NSArray arrayWithObjects:@"New Chat in Project", @"Pin Project", @"Edit Project...", @"", @"Delete Project...", nil]] &&
            [cmt isEqual:[NSArray arrayWithObjects:@"Rename Chat...", @"Open in New Window", @"Pin Chat", @"", @"Move to Project", @"", @"Delete Chat...", nil]] &&
            [[[mv itemAtIndex:0] title] isEqual:@"Garden"] && [[mv itemAtIndex:0] state] == NSOnState && [[[mv itemArray] lastObject] state] == NSOffState,
            [NSString stringWithFormat:@"right-click menus: a project's (%@); a chat's (%@)", [pmt componentsJoinedByString:@"|"], [cmt componentsJoinedByString:@"|"]]);

    /* drag a started chat into the project: its files and instructions join from the next message */
    NSPasteboard *dpb = [NSPasteboard pasteboardWithUniqueName];
    expect ([m outlineView:ov writeItems:[NSArray arrayWithObject:c1] toPasteboard:dpb], @"a chat can be dragged");
    FakeDrag *fd = [[[FakeDrag alloc] initWithPasteboard:dpb] autorelease];
    expect ([m outlineView:ov validateDrop:fd proposedItem:nil proposedChildIndex:0] == NSDragOperationNone &&
            [m outlineView:ov validateDrop:fd proposedItem:early proposedChildIndex:-1] == NSDragOperationMove &&
            [ov rowForItem:garden] >= 0, @"no drop where it already is; a drop on a chat in the project means the project");
    NSArray *before1 = [[PCObjectFromJSONString ([[[NSString alloc] initWithData:[c1 requestBodyWithMaxTokens:100] encoding:NSUTF8StringEncoding] autorelease])
                         objectForKey:@"messages"] retain];
    [m showConversation:c1];
    expect ([m outlineView:ov acceptDrop:fd item:garden childIndex:-1] && [library projectOf:c1] == garden && parentOf (ov, c1) == garden &&
            [[m status] rangeOfString:@"Moved to Garden"].location != NSNotFound,
            [NSString stringWithFormat:@"dropped on Garden: moved, listed inside it (%@)", [m status]]);
    snap (w, @"13a-moved");
    [m typeText:@"Which bed has tomatoes?"];
    [m send:nil];
    WAIT ([self idle], 15);
    NSDictionary *mreq = lastMessagesReq ();
    NSArray *mmsgs = [[mreq objectForKey:@"body"] objectForKey:@"messages"];
    NSArray *ucontent = [[mmsgs objectAtIndex:[before1 count]] objectForKey:@"content"];
    expect ([mmsgs count] >= [before1 count] + 2 && [[mmsgs subarrayWithRange:NSMakeRange (0, [before1 count])] isEqual:before1] &&
            [[[ucontent objectAtIndex:0] objectForKey:@"type"] isEqual:@"document"] && [[[ucontent objectAtIndex:0] objectForKey:@"title"] isEqual:@"plan.txt"],
            @"next message: the history unchanged, the project's file before the text");
    expect ([[[mmsgs objectAtIndex:[before1 count] + 1] objectForKey:@"role"] isEqual:@"system"] &&
            [[[mmsgs objectAtIndex:[before1 count] + 1] objectForKey:@"content"] rangeOfString:@"You help plan a vegetable garden."].location != NSNotFound &&
            [[[mreq objectForKey:@"input_transformations"] description] rangeOfString:@"prefix_binding"].location == NSNotFound,
            @"and the project's instructions as a system message; nothing earlier edited");
    [before1 release];
    /* and out again, from the menu */
    NSMenuItem *noProject = [[[[[m menuForItem:c1] itemWithTitle:@"Move to Project"] submenu] itemArray] lastObject];
    [m menuMoveChat:noProject];
    expect ([library projectOf:c1] == nil && parentOf (ov, c1) == nil && [[c1 currentInstructions] isEqual:@"Be brief."],
            [NSString stringWithFormat:@"Move to Project > No Project: out, general instructions from the next message (%@)", [c1 currentInstructions]]);
    PCLibrary *again1 = [[[PCLibrary alloc] init] autorelease];
    expect ([again1 projectOf:[again1 conversationWithID:[c1 ident]]] == nil, @"the move is saved");
    [m showConversation:early];

    [[m projectWindowT] editProject:garden];
    expect ([[prw visibleButtons] isEqual:[NSArray arrayWithObjects:@"Delete Project...", @"Done", nil]], @"editing a saved project: Delete Project... + Done");
    [prw done:nil];
    expect (![[prw window] isVisible], @"Done closes it");

    /* a PDF attached to a chat: its text is saved for search when it's attached */
    [m showConversation:early];
    NSString *guide = [att stringByAppendingPathComponent:@"fieldguide.pdf"];
    makePDF (guide, @"Marigolds keep pests away");
    [m addAttachmentPaths:[NSArray arrayWithObject:guide]];
    WAIT ([[[m stripLabels] componentsJoinedByString:@"|"] rangeOfString:@"uploading"].location == NSNotFound &&
          [[[m stripLabels] componentsJoinedByString:@"|"] rangeOfString:@"preparing"].location == NSNotFound, 15);
    [m typeText:@"Here is the guide."];
    [m send:nil];
    WAIT ([self idle], 15);
    expect ([[m snippetFor:early query:@"marigolds"] hasPrefix:@"In fieldguide.pdf: "],
            [NSString stringWithFormat:@"a PDF's text is searchable (%@)", [m snippetFor:early query:@"marigolds"]]);

    /* search: its own window; titles, what was said, attachments, projects */
    [[m navButton:1] performClick:nil];
    PCSearchWindow *sw = [m searchWindowT];
    expect ([[sw window] isVisible] && [[sw results] count] == 3 && ![sw showsNoMatches], @"the Search row opens Search Chats, listing every chat");
    unsigned ei = [[sw results] indexOfObjectIdenticalTo:early];
    expect (ei != NSNotFound && [[sw resultText:ei] rangeOfString:@"Garden - "].location != NSNotFound,
            [NSString stringWithFormat:@"a result names its project (%@)", ei != NSNotFound ? [sw resultText:ei] : @"?"]);
    [sw setQueryForTest:@"bed 2"];
    expect ([[sw results] containsObject:early] && [m snippetFor:early query:@"bed 2"] == nil &&
            [[sw results] containsObject:c1] && [[m snippetFor:c1 query:@"bed 2"] hasPrefix:@"In plan.txt: "],
            @"search finds a chat by its title, and the moved chat by the project file it now has");
    [sw setQueryForTest:@"periwinkle"];
    expect ([[sw results] count] == 1 && [[sw results] objectAtIndex:0] == c1 && [[sw resultText:0] rangeOfString:@"In notes.md: "].location != NSNotFound,
            [NSString stringWithFormat:@"a word inside an attachment finds its chat (%@)", [[sw results] count] ? [sw resultText:0] : @""]);
    [sw setQueryForTest:@"scan.tiff"];
    expect ([[sw results] containsObject:c1] && [[m snippetFor:c1 query:@"scan.tiff"] isEqual:@"Attached: scan.tiff"], @"an attachment's name finds its chat");
    [sw setQueryForTest:@"Tomatoes"];
    expect ([[sw results] count] >= 2 && [[sw results] objectAtIndex:0] == garden && [[sw resultText:0] rangeOfString:@"In plan.txt: "].location != NSNotFound &&
            [[sw results] containsObject:early], [NSString stringWithFormat:@"a project file's text: the project, and its chats that have the file (%@)", [[sw results] description]]);
    [sw setQueryForTest:@"vegetable"];
    expect ([[sw results] objectAtIndex:0] == garden && [[sw resultText:0] rangeOfString:@"Instructions: "].location != NSNotFound, @"a project's instructions");
    snap ([sw window], @"13b-search-project");
    [sw setQueryForTest:@"zzqx"];
    expect ([[sw results] count] == 0 && [sw showsNoMatches], @"no match: No chats match");
    [sw setQueryForTest:@"Echo: defaults"];
    expect ([[sw results] count] == 1 && [[sw resultText:0] rangeOfString:@"Echo: defaults test"].location != NSNotFound,
            [NSString stringWithFormat:@"a match in a reply shows a line of it (%@)", [[sw results] count] ? [sw resultText:0] : @""]);
    snap ([sw window], @"13b-search");
    PCConversation *found = [[sw results] objectAtIndex:0];
    [sw openResultForTest:0];
    expect (![[sw window] isVisible] && [[m currentSession] conversation] == found &&
            WAIT ([[[m selectedChatText] lowercaseString] isEqual:@"echo: defaults"], 3),
            [NSString stringWithFormat:@"opening a result: the chat, the match selected (%@)", [m selectedChatText]]);
    expect ([[m lastQuery] isEqual:@"Echo: defaults"] && [m rows] == 3, @"Find Next uses the search; the sidebar list is not filtered");
    [m focusSearch:nil];
    [sw setQueryForTest:@"vegetable"];
    [sw openResultForTest:0];
    expect ([[[m projectWindowT] window] isVisible] && [[m projectWindowT] project] == garden, @"opening a project result opens the project");
    [[m projectWindowT] done:nil];
    [m showConversation:early];

    /* hide and show the sidebar */
    float lw = NSWidth ([[[[m splitT] subviews] objectAtIndex:0] frame]);
    [m toggleSidebar:nil];
    expect ([m sidebarHidden] && [[[m splitT] subviews] count] == 1 && [[NSUserDefaults standardUserDefaults] boolForKey:@"SidebarHidden"],
            @"Hide Sidebar: the chat takes the window");
    checkLayout (m, @"layout with the sidebar hidden");
    snap (w, @"13c-no-sidebar");
    resizeTo (w, [w contentMinSize].width, 460);
    checkLayout (m, @"layout hidden, narrow");
    [m toggleSidebar:nil];
    expect (![m sidebarHidden] && [[[m splitT] subviews] count] == 2 && fabs (NSWidth ([[[[m splitT] subviews] objectAtIndex:0] frame]) - lw) < 1 &&
            NSWidth ([[w contentView] frame]) >= 719.5, @"Show Sidebar: back at the same width, window widened to fit");
    checkLayout (m, @"layout after showing the sidebar");
    resizeTo (w, 900, 640);

    /* the project's file stays while the project exists, even with its chat gone */
    unsigned nfiles = [serverFiles () count];
    [m showConversation:early];
    [m reallyDelete];
    expect (WAIT ([serverFiles () count] == nfiles - 1, 10) && [garden files] != nil &&
            [[serverFiles () valueForKey:@"id"] containsObject:[[[garden files] objectAtIndex:0] objectForKey:@"file_id"]],
            @"deleting the project's chat: its own PDF goes, the project's file stays");
    PCLibrary *pl = [[[PCLibrary alloc] init] autorelease];
    expect ([[pl projects] count] == 1 && [[[[pl projects] objectAtIndex:0] name] isEqual:@"Garden"] &&
            [[[[pl projects] objectAtIndex:0] files] count] == 1, @"project saved to disk");
    [[m projectWindowT] editProject:garden];
    [[m projectWindowT] reallyDelete];
    spin (1.5);
    expect ([serverFiles () count] == nfiles - 1 && [[library projects] count] == 0 && ![[m rowItems] containsObject:@"Chats"],
            @"deleting the project removes it; its file stays (the chat moved out still has it)");

    /* --- layout again: a long title with a project, at the minimum size --- */
    resizeTo (w, 720, 460);
    checkLayout (m, @"layout at the minimum size with chats and projects");
    snap (w, @"14-layout-min-full");
    resizeTo (w, 900, 640);

    /* --- everything is on disk --- */
    PCLibrary *again = [[[PCLibrary alloc] init] autorelease];
    PCConversation *c1b = [again conversationWithID:[c1 ident]];
    expect ([[again conversations] count] == 2 && c1b != nil &&
            [[c1b requestBodyWithMaxTokens:100] isEqual:[c1 requestBodyWithMaxTokens:100]], @"reloaded library: same chat, identical request bytes");

    /* ===== shared folders: Claude reads, edits and runs commands in a folder ===== */
    NSFileManager *fsm = [NSFileManager defaultManager];
    NSString *fold = PCResolvePath ([dir stringByAppendingPathComponent:@"proj"], nil);
    [fsm createDirectoryAtPath:fold attributes:nil];
    [fsm createDirectoryAtPath:[fold stringByAppendingPathComponent:@"src"] attributes:nil];
    [@"# Proj\nA test.\n" writeToFile:[fold stringByAppendingPathComponent:@"README.md"] atomically:NO encoding:NSUTF8StringEncoding error:NULL];
    [m newChat:nil];
    PCConversation *fc = [[m currentSession] conversation];
    NSArray *ftitles = [[[m foldersPopT] itemArray] valueForKey:@"title"];
    expect ([[[m foldersPopT] toolTip] hasSuffix:@"none shared"] && [[[[m foldersPopT] itemAtIndex:0] title] isEqual:@"Folders"] && [ftitles containsObject:@"No folders shared in this chat"] && [ftitles containsObject:@"Share a Folder..."] &&
            [ftitles containsObject:@"Shared Folders..."] && ![ftitles containsObject:@"Stop Sharing"], @"the Folders menu: none shared yet");
    [m shareFolderPaths:[NSArray arrayWithObject:fold]];
    expect ([[m shareSheetT] isVisible] && [m shareDefaultsAreWriteAndAsk], @"sharing a folder the first time asks: read & write, commands ask each time (defaults)");
    snap ([m shareSheetT], @"15-share-sheet");
    [m answerShareWrite:YES commands:PCCommandsAsk share:YES];
    PCFolderGrant *fg = [[library folderAccess] grantForFolder:fold];
    expect (fg != nil && [fg canWrite] && [fg commands] == PCCommandsAsk && [[fc folderPaths] isEqual:[NSArray arrayWithObject:fold]] &&
            [[[m foldersPopT] toolTip] hasSuffix:fold] && [[[[m foldersPopT] itemAtIndex:0] title] isEqual:@"Folders (1)"] && [[m status] rangeOfString:@"Claude can use proj"].location != NSNotFound &&
            [fsm fileExistsAtPath:[[library supportDir] stringByAppendingPathComponent:@"Folders.plist"]],
            [NSString stringWithFormat:@"shared: saved, in this chat, the button names it (%@)", [m status]]);
    script ([NSArray arrayWithObject:D (@"tool_use", [NSArray arrayWithObject:[NSDictionary dictionaryWithObjectsAndKeys:@"str_replace_based_edit_tool", @"name",
             [NSDictionary dictionaryWithObjectsAndKeys:@"view", @"command", [fold stringByAppendingPathComponent:@"README.md"], @"path", nil], @"input", nil]])]);
    [m typeText:@"What's in the README?"];
    [m send:nil];
    WAIT ([self idle], 15);
    NSString *fh = [m html:@"msgs"];
    expect ([fh rangeOfString:@"Shared with Claude from here: proj (read &amp; write, asks before commands)"].location != NSNotFound &&
            [fh rangeOfString:@"Read proj/README.md"].location != NSNotFound && [fh rangeOfString:@"Output (3 lines)"].location != NSNotFound &&
            [fh rangeOfString:@"Results:"].location != NSNotFound && [fh rangeOfString:@"A test."].location != NSNotFound,
            @"Claude reads a file: the note, the call, its output (folded), the answer");
    expect ([[fc activeClientTools] count] == 2 && [[[lastMessagesReq () objectForKey:@"headers"] description] rangeOfString:@"inline-tools"].location != NSNotFound,
            @"Claude got the editor and bash; the beta is sent");
    snap (w, @"16-folder-read");

    /* a command: the user's OK */
    unsigned growlBefore = [growlEvents (@"post") count];
    script ([NSArray arrayWithObject:D (@"tool_use", [NSArray arrayWithObject:[NSDictionary dictionaryWithObjectsAndKeys:@"bash", @"name", D (@"command", @"ls"), @"input", nil]])]);
    [m typeText:@"List the files"];
    [m send:nil];
    expect (WAIT ([[m approvalSheetT] isVisible], 10) && [[m approvalCommandT] isEqual:@"ls"] &&
            [[m status] rangeOfString:@"Waiting for your OK"].location != NSNotFound, @"a command asks first: the sheet shows it");
    expect (WAIT ([growlEvents (@"post") count] == growlBefore + 1, 5) &&
            [[[growlEvents (@"post") lastObject] objectForKey:GROWL_NOTIFICATION_NAME] isEqual:@"Needs your OK"], @"...with a Growl notice while ppcCode is behind");
    snap ([m approvalSheetT], @"17-approval");
    [m answerApproval:YES always:NO];
    WAIT ([self idle], 15);
    fh = [m html:@"msgs"];
    expect ([fh rangeOfString:@"Ran: ls"].location != NSNotFound && [[[[fc messages] lastObject] text] rangeOfString:@"README.md"].location != NSNotFound &&
            [fg commands] == PCCommandsAsk, @"Run: it ran, Claude saw the output; still asks next time");
    script ([NSArray arrayWithObject:D (@"tool_use", [NSArray arrayWithObject:[NSDictionary dictionaryWithObjectsAndKeys:@"bash", @"name", D (@"command", @"pwd"), @"input", nil]])]);
    [m typeText:@"Where are you?"];
    [m send:nil];
    WAIT ([[m approvalSheetT] isVisible], 10);
    [m answerApproval:YES always:YES];
    WAIT ([self idle], 15);
    expect ([fg commands] == PCCommandsAlways && [[[[fc messages] lastObject] text] rangeOfString:@"/proj"].location != NSNotFound,
            @"Run + always allow: the folder now runs commands without asking");
    script ([NSArray arrayWithObject:D (@"tool_use", [NSArray arrayWithObject:[NSDictionary dictionaryWithObjectsAndKeys:@"bash", @"name", D (@"command", @"echo no-sheet"), @"input", nil]])]);
    [m typeText:@"Again"];
    [m send:nil];
    BOOL sheetShown = NO;
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:15];
    while (![self idle] && [until timeIntervalSinceNow] > 0) { if ([[m approvalSheetT] isVisible]) sheetShown = YES; spin (0.05); }
    expect (!sheetShown && [[[[fc messages] lastObject] text] rangeOfString:@"no-sheet"].location != NSNotFound, @"...and it does: no sheet");

    /* changed later in Shared Folders: read only, ask again */
    [m showSharedFolders:nil];
    PCFoldersWindow *fw = [m foldersWindowT];
    expect ([[fw window] isVisible] && [fw rowCount] == 1 && [[fw pathAtRow:0] isEqual:fold], @"Shared Folders lists the folder");
    [fw setWrite:NO row:0];
    [fw setCommands:PCCommandsAsk row:0];
    snap ([fw window], @"18-shared-folders");
    expect (![fg canWrite] && [fg commands] == PCCommandsAsk && [[[[m foldersPopT] itemAtIndex:1] title] rangeOfString:@"read only, asks before commands"].location != NSNotFound,
            @"changed: read only + ask; the Folders menu shows it");
    [[fw window] performClose:nil];
    script ([NSArray arrayWithObject:D (@"tool_use", [NSArray arrayWithObject:[NSDictionary dictionaryWithObjectsAndKeys:@"str_replace_based_edit_tool", @"name",
             [NSDictionary dictionaryWithObjectsAndKeys:@"create", @"command", [fold stringByAppendingPathComponent:@"new.txt"], @"path", @"x", @"file_text", nil], @"input", nil]])]);
    [m typeText:@"Make a file"];
    [m send:nil];
    WAIT ([self idle], 15);
    expect ([[[[fc toldFolders] objectAtIndex:0] objectForKey:@"write"] boolValue] == NO && ![fsm fileExistsAtPath:[fold stringByAppendingPathComponent:@"new.txt"]] &&
            [[[[fc messages] lastObject] text] rangeOfString:@"ERROR"].location != NSNotFound && [[m html:@"msgs"] rangeOfString:@"read-only"].location != NSNotFound,
            @"Claude is told (read only) with the next message; the edit is refused");

    /* Don't Run, and stopping while asked */
    script ([NSArray arrayWithObject:D (@"tool_use", [NSArray arrayWithObject:[NSDictionary dictionaryWithObjectsAndKeys:@"bash", @"name", D (@"command", @"echo nope"), @"input", nil]])]);
    [m typeText:@"Try a command"];
    [m send:nil];
    WAIT ([[m approvalSheetT] isVisible], 10);
    [m answerApproval:NO always:NO];
    WAIT ([self idle], 15);
    expect ([[[[fc messages] lastObject] text] rangeOfString:@"declined"].location != NSNotFound, @"Don't Run: Claude is told the user declined");
    script ([NSArray arrayWithObject:D (@"tool_use", [NSArray arrayWithObject:[NSDictionary dictionaryWithObjectsAndKeys:@"bash", @"name", D (@"command", @"echo later"), @"input", nil]])]);
    [m typeText:@"One more"];
    [m send:nil];
    WAIT ([[m approvalSheetT] isVisible], 10);
    [m stop:nil];
    expect (WAIT ([self idle] && ![[m approvalSheetT] isVisible], 10), @"Stop while asked: the sheet goes away, the reply stops");
    [m typeText:@"Carry on"];
    [m send:nil];
    WAIT ([self idle], 15);
    expect ([[[[fc messages] lastObject] text] isEqual:@"Echo: Carry on"] && [[lastMessagesReq () objectForKey:@"status"] intValue] == 200,
            @"...and the chat goes on (every tool call was answered)");

    /* stop sharing in this chat */
    NSMenu *stopMenu = [[[m foldersPopT] itemWithTitle:@"Stop Sharing"] submenu];
    NSMenuItem *si = [stopMenu itemAtIndex:0];
    [[si target] performSelector:[si action] withObject:si];
    [m typeText:@"Bye"];
    [m send:nil];
    WAIT ([self idle], 15);
    expect ([[fc folderPaths] count] == 0 && [[fc activeClientTools] count] == 0 &&
            [[m html:@"msgs"] rangeOfString:@"Folders are no longer shared with Claude in this chat."].location != NSNotFound &&
            [[library folderAccess] grantForFolder:fold] != nil, @"Stop Sharing: gone from this chat (Claude told), still in Shared Folders");
    [fw stopSharingRow:0];
    expect ([[[library folderAccess] grants] count] == 0 && [[[m foldersPopT] toolTip] hasSuffix:@"none shared"], @"Shared Folders > Stop Sharing: gone everywhere");
    expect ([[lastMessagesReq () objectForKey:@"input_transformations"] count] == 0, @"through all of it, nothing earlier was edited");

    /* ===== the sidebar: rename, pin, a chat in a window of its own ===== */
    [m showConversation:fc];
    [m renameChat:fc];
    expect ([[m renameSheetT] isVisible] && [[m renameFieldText] isEqual:[fc title]], @"Rename Chat: a sheet with the title in it");
    snap ([m renameSheetT], @"19-rename");
    [m answerRename:@"Folder work" ok:YES];
    PCLibrary *rl = [[[PCLibrary alloc] init] autorelease];
    expect ([[fc title] isEqual:@"Folder work"] && [[m headerText] isEqual:@"Folder work"] && [[[rl conversationWithID:[fc ident]] title] isEqual:@"Folder work"],
            @"renamed: the list, the header, on disk");
    [m newChat:nil];
    PCConversation *named = [[m currentSession] conversation];
    [m renameCurrentChat:nil];
    [m answerRename:@"Named first" ok:YES];
    [m typeText:@"hello there"];
    [m send:nil];
    WAIT ([self idle], 15);
    expect ([[named title] isEqual:@"Named first"], @"a new chat renamed before its first message keeps that name");

    PCProject *notesProj = [[[PCProject alloc] initWithName:@"Notes"] autorelease];
    [library addProject:notesProj];
    [library saveProjects];
    [m projectsChanged];
    [m setPinned:YES item:fc];
    [m setPinned:YES item:notesProj];
    NSArray *ri = [m rowItems];
    expect ([ri count] > 3 && [[ri objectAtIndex:0] isEqual:@"Pinned"] && [ri objectAtIndex:1] == notesProj && [ri objectAtIndex:2] == fc &&
            [[[[m menuForItem:fc] itemAtIndex:2] title] isEqual:@"Unpin Chat"] && [[[[m menuForItem:notesProj] itemAtIndex:1] title] isEqual:@"Unpin Project"],
            [NSString stringWithFormat:@"pinned: a Pinned section on top, the project then the chat; the menus say Unpin (%@)", [ri description]]);
    rl = [[[PCLibrary alloc] init] autorelease];
    expect ([[[rl conversationWithID:[fc ident]] extra] objectForKey:@"pinned"] != nil &&
            [[[NSUserDefaults standardUserDefaults] arrayForKey:@"PinnedProjects"] containsObject:[notesProj ident]], @"pins are saved");
    snap (w, @"20-pinned");
    [m setPinned:NO item:fc];
    [m setPinned:NO item:notesProj];
    expect (![[m rowItems] containsObject:@"Pinned"] && [[m rowItems] indexOfObjectIdenticalTo:fc] != NSNotFound, @"unpinned: back in their places, no Pinned section");
    [m clickRowItem:notesProj];
    expect ([[m outlineT] itemAtRow:[[m outlineT] selectedRow]] == notesProj, @"an empty project can be highlighted too");
    [m reloadList];
    expect ([[m outlineT] itemAtRow:[[m outlineT] selectedRow]] == notesProj, @"...and stays highlighted when the list is redrawn");

    [m showConversation:fc];
    [m openChatInNewWindow:fc];
    PCMainWindow *cw = [[PCMainWindow chatWindows] lastObject];
    expect ([[PCMainWindow chatWindows] count] == 1 && [[cw window] isVisible] && [[cw currentSession] conversation] == fc && [cw sidebarHidden] &&
            [[m currentSession] conversation] != fc && [PCMainWindow windowShowingChat:fc] == cw && [[[cw window] title] hasPrefix:@"Folder work"],
            [NSString stringWithFormat:@"Open in New Window: the chat in a window of its own (no sidebar); the main window moves on (%u %d %d %d %d %d '%@')",
             (unsigned) [[PCMainWindow chatWindows] count], [[cw window] isVisible], [[cw currentSession] conversation] == fc, [cw sidebarHidden],
             [[m currentSession] conversation] != fc, [PCMainWindow windowShowingChat:fc] == cw, [[cw window] title]]);
    checkLayout (cw, @"layout of a chat window");
    WAIT ([[cw html:@"msgs"] rangeOfString:@"Results:"].location != NSNotFound, 10);
    snap ([cw window], @"21-chat-window");
    [cw typeText:@"from its own window"];
    [cw send:nil];
    expect (WAIT (![[cw currentSession] isBusy] && [[[[fc messages] lastObject] text] isEqual:@"Echo: from its own window"], 15) &&
            [[cw html:@"msgs"] rangeOfString:@"from its own window"].location != NSNotFound, @"a chat window sends and shows the reply");
    PCConversation *mainBefore = [[m currentSession] conversation];
    [m showConversation:fc];
    expect ([[m currentSession] conversation] == mainBefore, @"picking that chat in the main window brings its window instead");
    script ([NSArray arrayWithObject:[NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithInt:2], @"chunk",
             [NSNumber numberWithDouble:0.05], @"delay", @"A reply that outlives its window.", @"text", nil]]);
    [cw typeText:@"slow one"];
    [cw send:nil];
    WAIT ([[cw currentSession] isBusy], 5);
    [[cw window] close];
    expect ([[PCMainWindow chatWindows] count] == 0 && [PCMainWindow windowShowingChat:fc] == nil, @"closing the chat window");
    expect (WAIT ([[[[fc messages] lastObject] text] isEqual:@"A reply that outlives its window."], 15), @"...its reply carries on and is saved");
    [m showConversation:fc];
    expect ([[m currentSession] conversation] == fc && [[m html:@"msgs"] rangeOfString:@"outlives its window"].location != NSNotFound,
            @"...and the chat opens in the main window again");

    /* ===== folders on another machine (an sshd started here), and project folders ===== */
    NSString *sshHome = [dir stringByAppendingPathComponent:@"sshhome"], *srv = [dir stringByAppendingPathComponent:@"sshsrv"];
    [fsm createDirectoryAtPath:sshHome attributes:nil];
    [fsm createDirectoryAtPath:[sshHome stringByAppendingPathComponent:@".ssh"] attributes:nil];
    [fsm createDirectoryAtPath:srv attributes:nil];
    chmod ([srv fileSystemRepresentation], 0700);
    system ([[NSString stringWithFormat:@"/opt/local/bin/ssh-keygen -q -N '' -t ed25519 -f '%@/host' -C h; /opt/local/bin/ssh-keygen -q -N '' -t ed25519 -f '%@/.ssh/id_ed25519' -C c; "
              "cp '%@/.ssh/id_ed25519.pub' '%@/authorized_keys'; chmod 600 '%@/authorized_keys'", srv, sshHome, sshHome, srv, srv] UTF8String]);
    [[NSString stringWithFormat:@"Host testbox\n    HostName 127.0.0.1\n    Port 2252\n    User %@\n    IdentityFile ~/.ssh/id_ed25519\n", NSUserName ()]
        writeToFile:[sshHome stringByAppendingPathComponent:@".ssh/config"] atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    [[NSString stringWithFormat:@"Port 2252\nListenAddress 127.0.0.1\nHostKey %@/host\nAuthorizedKeysFile %@/authorized_keys\nPasswordAuthentication no\n"
      "KbdInteractiveAuthentication no\nUsePAM no\nStrictModes no\nPidFile %@/sshd.pid\nSubsystem sftp /opt/local/libexec/sftp-server\n", srv, srv, srv]
        writeToFile:[srv stringByAppendingPathComponent:@"sshd.cfg"] atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    system ([[NSString stringWithFormat:@"/opt/local/sbin/sshd -f '%@/sshd.cfg' -E '%@/sshd.log'", srv, srv] UTF8String]);
    spin (0.8);
    setenv ("CODEKIT_SSH_HOME", [sshHome fileSystemRepresentation], 1);
    NSString *rdir = PCResolvePath ([dir stringByAppendingPathComponent:@"remote-proj"], nil);
    [fsm createDirectoryAtPath:rdir attributes:nil];
    [@"# Remote\nOn the other machine.\n" writeToFile:[rdir stringByAppendingPathComponent:@"README.md"] atomically:NO encoding:NSUTF8StringEncoding error:NULL];
    PCSSHDialogs *dlg = [self sshDialogs];
    [dlg setTestAnswers:[NSArray arrayWithObject:[NSNumber numberWithBool:YES]]];
    [m newChat:nil];
    PCConversation *rc = [[m currentSession] conversation];
    [m shareRemoteFolder:nil];
    PCRemotePicker *picker = [m remotePickerT];
    expect ([[picker sheetT] isVisible], @"Share a Remote Folder: the picker");
    [picker setMachineForTest:@"testbox"];
    [picker connect:nil];
    expect ([[picker statusT] hasPrefix:@"Connected to testbox"] && [[dlg asked] count] == 1 && [[[dlg asked] objectAtIndex:0] hasPrefix:@"trust 127.0.0.1 SHA256:"] &&
            [[picker pathT] length] > 1, [NSString stringWithFormat:@"connect: the new machine's key asked about, then its home folder (%@; %@)", [picker statusT], [dlg asked]]);
    [picker goTo:rdir];
    expect ([[picker pathT] isEqual:rdir], @"go to a folder there");
    snap ([picker sheetT], @"23-remote-picker");
    [picker share:nil];
    NSString *rurl = PCRemoteURL (@"testbox", rdir);
    expect ([[m shareSheetT] isVisible], @"Share This Folder: then the usual question (what Claude may do)");
    snap ([m shareSheetT], @"23a-remote-share");
    [m answerShareWrite:YES commands:PCCommandsAsk share:YES];
    PCFolderGrant *rg = [[library folderAccess] grantForFolder:rurl];
    expect (rg != nil && [rg isRemote] && [[rg system] rangeOfString:@"Darwin"].location != NSNotFound && [[rc folderPaths] containsObject:rurl] &&
            [[[[m foldersPopT] itemAtIndex:1] title] hasPrefix:@"remote-proj on testbox: read & write, asks before commands"],
            [NSString stringWithFormat:@"shared: a remote grant (with what the machine is), in this chat, in the Folders menu (%@)", [[[m foldersPopT] itemAtIndex:1] title]]);
    script ([NSArray arrayWithObject:D (@"tool_use", [NSArray arrayWithObject:[NSDictionary dictionaryWithObjectsAndKeys:@"str_replace_based_edit_tool", @"name",
             [NSDictionary dictionaryWithObjectsAndKeys:@"view", @"command", [NSString stringWithFormat:@"testbox:%@/README.md", rdir], @"path", nil], @"input", nil]])]);
    [m typeText:@"What's in the README over there?"];
    [m send:nil];
    WAIT ([self idle], 30);
    NSString *rh = [m html:@"msgs"];
    expect ([rh rangeOfString:@"Shared with Claude from here: remote-proj on testbox"].location != NSNotFound &&
            [rh rangeOfString:@"Read remote-proj/README.md"].location != NSNotFound && [[[[rc messages] lastObject] text] rangeOfString:@"On the other machine."].location != NSNotFound,
            @"Claude reads a file on the other machine (over SFTP)");
    snap (w, @"24-remote-read");
    script ([NSArray arrayWithObject:D (@"tool_use", [NSArray arrayWithObject:[NSDictionary dictionaryWithObjectsAndKeys:@"bash", @"name", D (@"command", @"uname -s; pwd"), @"input", nil]])]);
    [m typeText:@"What machine is it?"];
    [m send:nil];
    expect (WAIT ([[m approvalSheetT] isVisible], 15) && [[m approvalCommandT] isEqual:@"uname -s; pwd"], @"a command there asks first, as here");
    [m answerApproval:YES always:NO];
    WAIT ([self idle], 30);
    expect ([[[[rc messages] lastObject] text] rangeOfString:@"Darwin"].location != NSNotFound && [[[[rc messages] lastObject] text] rangeOfString:rdir].location != NSNotFound,
            @"...and runs on that machine, in the folder");

    PCProject *site = [[[PCProject alloc] initWithName:@"Site"] autorelease];
    [library addProject:site];
    [library saveProjects];
    [m projectsChanged];
    PCProjectWindow *pwin = [m projectWindow];
    [pwin editProject:site];
    [pwin addFolderPaths:[NSArray arrayWithObject:fold]];
    expect ([[m shareSheetT] isVisible] && [[pwin window] attachedSheet] == [m shareSheetT], @"a project folder not shared yet: asked first, on the project's window");
    [m answerShareWrite:YES commands:PCCommandsNever share:YES];
    expect ([[site folders] isEqual:[NSArray arrayWithObject:fold]] && [[pwin folderTableT] numberOfRows] == 1, @"added to the project");
    snap ([pwin window], @"25-project-folders");
    [pwin done:nil];
    [m newChatInProject:site];
    PCConversation *pc = [[m currentSession] conversation];
    expect ([[[[m foldersPopT] itemAtIndex:1] title] hasSuffix:@"(project)"], [NSString stringWithFormat:@"a new chat in the project: the folder, marked (project) (%@)", [[[m foldersPopT] itemAtIndex:1] title]]);
    [m typeText:@"Hello, project"];
    [m send:nil];
    WAIT ([self idle], 15);
    expect ([[[pc toldFolders] valueForKey:@"path"] isEqual:[NSArray arrayWithObject:fold]] && [[[pc extra] objectForKey:@"projectFolders"] isEqual:[NSArray arrayWithObject:fold]],
            @"...Claude is told with the first message");
    [pwin editProject:site];
    [pwin removeFolderAtRow:0];
    [pwin done:nil];
    [m typeText:@"Still there?"];
    [m send:nil];
    WAIT ([self idle], 15);
    expect ([[pc toldFolders] count] == 0 && [[m html:@"msgs"] rangeOfString:@"Folders are no longer shared with Claude in this chat."].location != NSNotFound,
            [NSString stringWithFormat:@"removed from the project: withdrawn from its chats (told %@; project %@; extra %@; pending? %@)",
             [pc toldFolders], [site folders], [pc extra], [pc folders]]);
    [[PCSSHPool sharedPool] closeAll];
    system ([[NSString stringWithFormat:@"kill $(cat '%@/sshd.pid') 2>/dev/null", srv] UTF8String]);

    /* ===== the command-line tool ===== */
    NSString *bundled = [[[NSBundle mainBundle] resourcePath] stringByAppendingPathComponent:@"bin/ppccode"];
    expect ([fsm isExecutableFileAtPath:bundled], @"the bundle has bin/ppccode");
    NSArray *r = runCLI (bundled, [NSArray arrayWithObject:@"--version"], nil, nil);
    expect ([[r objectAtIndex:0] intValue] == 0 && [[r objectAtIndex:1] hasPrefix:@"ppccode "], [NSString stringWithFormat:@"bin/ppccode runs the app as the tool (%@)", [r objectAtIndex:1]]);
    [self showPreferences:nil];
    PCPrefsWindow *pw2 = [self prefs];
    expect ([[pw2 cliStatusText] isEqual:@"Not installed."], [NSString stringWithFormat:@"Preferences: the tool isn't installed yet (%@)", [pw2 cliStatusText]]);
    [pw2 installCLI:nil];
    NSString *installed = [[[[NSProcessInfo processInfo] environment] objectForKey:@"PPCCODE_CLI_INSTALL_DIR"] stringByAppendingPathComponent:@"ppccode"];
    NSString *scr = [NSString stringWithContentsOfFile:installed encoding:NSUTF8StringEncoding error:NULL];
    expect ([fsm isExecutableFileAtPath:installed] && [scr rangeOfString:[[NSBundle mainBundle] executablePath]].location != NSNotFound &&
            [[pw2 cliStatusText] hasPrefix:@"Installed: "], [NSString stringWithFormat:@"Install: a ppccode that starts this copy (%@)", [pw2 cliStatusText]]);
    snap ([pw2 window], @"22-prefs-cli");
    [[pw2 window] performClose:nil];
    r = runCLI (installed, [NSArray arrayWithObject:@"--check-key"], nil, nil);
    expect ([[r objectAtIndex:0] intValue] == 0 && [[r objectAtIndex:1] isEqual:@"key: found in the keychain\n"],
            [NSString stringWithFormat:@"the installed tool reads the app's key from the keychain, no questions (%@%@)", [r objectAtIndex:1], [r objectAtIndex:2]]);
    NSDictionary *cenv = [NSDictionary dictionaryWithObjectsAndKeys:base, @"PPCCODE_API_BASE", nil];
    r = runCLI (installed, [NSArray arrayWithObjects:@"-p", @"From the terminal", @"--no-folder", nil], nil, cenv);
    expect ([[r objectAtIndex:0] intValue] == 0 && [[r objectAtIndex:1] isEqual:@"Echo: From the terminal\n"],
            [NSString stringWithFormat:@"ppccode -p answers (%@%@)", [r objectAtIndex:1], [r objectAtIndex:2]]);
    [m refreshFromDisk];
    PCConversation *fromCLI = nil;
    NSEnumerator *ce = [[library conversations] objectEnumerator];
    PCConversation *cc;
    while ((cc = [ce nextObject])) if ([[cc title] isEqual:@"From the terminal"]) fromCLI = cc;
    expect (fromCLI != nil && [[m rowItems] indexOfObjectIdenticalTo:fromCLI] != NSNotFound, @"a chat made in the tool shows up in the app (on coming back)");
    if (fromCLI == nil) { [self finish]; return; }   /* the rest needs it */
    [m showConversation:fromCLI];
    NSTask *holder = [NSTask launchedTaskWithLaunchPath:@"/bin/sleep" arguments:[NSArray arrayWithObject:@"60"]];
    [[NSString stringWithFormat:@"%d\nthe ppccode command-line tool\n", [holder processIdentifier]]
        writeToFile:[[library supportDir] stringByAppendingPathComponent:[NSString stringWithFormat:@"Conversations/%@.lock", [fromCLI ident]]]
         atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    unsigned nreq = [reqlog () count];
    [m typeText:@"From the app"];
    [m send:nil];
    spin (0.5);
    expect ([[m status] rangeOfString:@"in use in the ppccode command-line tool"].location != NSNotFound && [reqlog () count] == nreq &&
            [[[[fromCLI messages] lastObject] text] isEqual:@"Echo: From the terminal"], @"the app won't send in a chat the tool has open (and says why)");
    [holder terminate];
    [holder waitUntilExit];
    [m send:nil];
    expect (WAIT ([self idle] && [[[[fromCLI messages] lastObject] text] isEqual:@"Echo: From the app"], 15), @"...once the tool is gone, it sends");

    resizeTo (w, 720, 460);
    checkLayout (m, @"layout at the minimum size with the Folders menu");
    [m setSidebarHidden:YES];
    resizeTo (w, 640, 460);
    checkLayout (m, @"layout at the narrowest (sidebar hidden) with the Folders menu");
    [m setSidebarHidden:NO];
    resizeTo (w, 900, 640);
    [self finish];
}
@end
