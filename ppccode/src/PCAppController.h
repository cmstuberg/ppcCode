/* PCAppController: menus, the API key sheet, the main window. */
#import <Cocoa/Cocoa.h>
#import "PCLibrary.h"
#import "PCMainWindow.h"
#import "PCPrefsWindow.h"

@interface PCAppController : NSObject {
    id sshDialogs;               /* PCSSHDialogs: SSH questions as dialogs */
    PCLibrary *library;
    PCMainWindow *main;
    PCPrefsWindow *prefs;
    NSString *uiTestDir;
    /* key sheet */
    NSWindow *keySheet;
    NSSecureTextField *keyField;
    NSTextField *keyMessage;
    NSButton *keySave, *keyAnyway;
    SEL afterKey;
    id afterKeyTarget;
    volatile BOOL checking;
}
- (id)initWithUITestDir:(NSString *)dir;
- (void)showMain:(id)sender;
- (void)setAPIKey:(id)sender;
- (void)showPreferences:(id)sender;
- (void)askForKeyThen:(SEL)sel target:(id)t;
- (PCMainWindow *)mainWindow;
- (PCLibrary *)library;
- (id)sshDialogs;
@end
