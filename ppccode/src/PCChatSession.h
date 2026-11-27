/* PCChatSession: a conversation's reply in progress, kept apart from the window,
 * so a reply keeps streaming (and gets saved) while another chat is shown.
 * Delegate (the window): -sessionChanged:(PCChatSession *) full:(BOOL), main thread;
 * full = the stored messages changed (re-render all), else only the live part. */
#import <Foundation/Foundation.h>
#import "PCConversation.h"
#import "PCTurn.h"
#import "PCLibrary.h"
#import "PCToolSession.h"

@interface PCChatSession : NSObject {
    PCConversation *conv;
    PCLibrary *library;
    PCTurn *turn;
    NSMutableArray *live;        /* blocks being streamed */
    NSMutableDictionary *liveText;   /* index -> NSMutableString (text / thinking) */
    NSString *status, *error;
    NSMutableSet *open;          /* thinking blocks shown open */
    id delegate;
    double turnCost;
    NSMutableArray *testEvents;  /* uitest: every turn event kind */
    PCToolSession *tools;        /* the chat's tools (shell keeps its folder between replies) */
    NSArray *toolFolders;        /* the folders `tools` was made for */
}
- (id)initWithConversation:(PCConversation *)c library:(PCLibrary *)l;
- (PCConversation *)conversation;
- (void)setDelegate:(id)d;
- (id)delegate;
- (BOOL)isBusy;
- (NSArray *)liveBlocks;
- (NSString *)status;
- (NSString *)error;             /* the last turn's error when nothing was saved for it */
- (void)clearError;
- (NSMutableSet *)openThinking;
/* Send what's in the conversation (the last message must be the user's). */
- (BOOL)startWithAPI:(PCAPI *)api;
- (void)cancel;
- (NSMutableArray *)testEvents;
/* shared folders: a command waiting for the user's OK, and the answer */
- (PCToolCall *)pendingApproval;
- (void)answer:(PCToolCall *)c allow:(BOOL)allow;
@end
@interface NSObject (PCChatSessionDelegate)
- (void)sessionChanged:(PCChatSession *)s full:(BOOL)full;
/* the reply ended (saved; -error says if it failed), before the last sessionChanged */
- (void)sessionEnded:(PCChatSession *)s cancelled:(BOOL)cancelled;
/* Claude wants to run a command that needs the user's OK: ask, then -answer:allow: */
- (void)session:(PCChatSession *)s needsApproval:(PCToolCall *)c;
- (void)session:(PCChatSession *)s stoppedAsking:(PCToolCall *)c;
@end
