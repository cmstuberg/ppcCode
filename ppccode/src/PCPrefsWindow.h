/* PCPrefsWindow: API key, defaults for new chats, custom instructions, Growl notices, spending. */
#import <Cocoa/Cocoa.h>
#import "PCLibrary.h"

@interface PCPrefsWindow : NSWindowController {
    PCLibrary *library;
    id keyOwner;   /* the app controller: -setAPIKey: */
    NSTextField *keyStatus, *spent;
    NSButton *removeKey, *thinking, *web, *growl;
    NSTextField *growlState, *cliStatus;
    NSButton *cliButton;
    NSPopUpButton *model, *effort;
    NSTextView *instructions;
}
- (id)initWithLibrary:(PCLibrary *)l keyOwner:(id)k;
- (void)refresh;
- (void)saveInstructions;
@end
