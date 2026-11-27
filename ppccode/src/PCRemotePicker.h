/* PCRemotePicker: choose a folder on another machine (a sheet). Pick the machine from
 * your ~/.ssh/config hosts and the machines used before, or type user@host[:port];
 * Connect (questions about the machine's key or a passphrase come up as dialogs); then
 * browse its folders, starting in your home folder there, or type a path. "Share This
 * Folder" hands the folder (resolved on that machine) to the delegate. */
#import <Cocoa/Cocoa.h>
#import "PCSSH.h"

@interface PCRemotePicker : NSObject {
    id delegate;              /* -remotePicker:picked:system: (not retained) */
    NSWindow *sheet, *parent;
    NSComboBox *machine;
    NSTextField *status, *path;
    NSTableView *table;
    NSButton *shareButton, *upButton;
    NSArray *entries;         /* folder names in `path` */
    PCSSHConnection *conn;
    NSString *spec;
}
- (void)pickForWindow:(NSWindow *)w delegate:(id)d;
/* uitest */
- (NSWindow *)sheetT;
- (void)setMachineForTest:(NSString *)m;
- (void)connect:(id)sender;
- (void)goTo:(NSString *)p;
- (NSArray *)entriesT;
- (NSString *)pathT;
- (NSString *)statusT;
- (void)share:(id)sender;
@end

@interface NSObject (PCRemotePickerDelegate)
- (void)remotePicker:(PCRemotePicker *)p picked:(NSString *)url system:(NSString *)system;
@end
