/* PCSSHDialogs: the app's answers to SSH questions (PCSSHPrompter): a machine seen
 * for the first time (its key fingerprint, Connect / Cancel) and passphrases or
 * passwords (a small panel; Tiger's NSAlert has no room for a text field). Called on
 * any thread: a connection made inside a tool call asks from a worker thread, and the
 * question is put to the user on the main thread while that thread waits. */
#import <Cocoa/Cocoa.h>
#import "PCSSH.h"

@interface PCSSHDialogs : NSObject <PCSSHPrompter> {
    NSThread *mainThread;
    NSPanel *panel;
    NSTextField *promptLabel;
    NSSecureTextField *field;
    NSArray *testAnswers;   /* uitest: answers instead of dialogs (NSNumber for trust, NSString/NSNull for secrets) */
    NSMutableArray *asked;
}
- (void)setTestAnswers:(NSArray *)a;   /* uitest */
- (NSArray *)asked;                    /* uitest: the questions asked */
@end
