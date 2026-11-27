/* PCNotifier: optional Growl notices when a reply finishes (or fails) while you
 * aren't looking at it: ppcCode in the background, or another chat on screen.
 * Turned on and off in Preferences (PCSettings growlNotices); without Growl
 * installed nothing is shown and nothing else changes. Clicking a notice calls
 * the delegate with the chat's id. Growl 1.2.x (Leopard) or 1.1.x (Tiger), via
 * our fat Growl.framework. Main thread only; 10.4+, manual retain/release. */
#import <Cocoa/Cocoa.h>
#import "PCConversation.h"

extern NSString *const PCNoteFinished;
extern NSString *const PCNoteFailed;
extern NSString *const PCNoteApproval;

@interface PCNotifier : NSObject {
    id delegate;   /* not retained */
}
- (id)initWithDelegate:(id)d;
/* the reply in c ended; err: why it failed (nil: it finished). Shown only when
 * notices are on. Returns YES if a notice was sent. */
- (BOOL)replyEndedIn:(PCConversation *)c error:(NSString *)err;
/* Claude is waiting for the user's OK to run a command (when notices are on). */
- (BOOL)approvalNeededIn:(PCConversation *)c command:(NSString *)command;
+ (BOOL)isGrowlInstalled;
+ (BOOL)isGrowlRunning;
/* for Preferences: whether Growl is there and running, in a sentence */
+ (NSString *)growlState;
@end

@interface NSObject (PCNotifierDelegate)
- (void)notifierClickedChat:(NSString *)ident;
@end
