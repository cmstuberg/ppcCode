#import "PCNotifier.h"
#import "PCSettings.h"
#import <Growl/Growl.h>

NSString *const PCNoteFinished = @"Reply finished";
NSString *const PCNoteFailed = @"Reply failed";
NSString *const PCNoteApproval = @"Needs your OK";

#define MAX_TEXT 200

@interface PCNotifier (Growl) <GrowlApplicationBridgeDelegate>
@end

@implementation PCNotifier

- (id)initWithDelegate:(id)d {
    if ((self = [super init])) {
        delegate = d;
        /* register again whenever Growl (re)starts, or it drops our notices */
        [GrowlApplicationBridge setWillRegisterWhenGrowlIsReady:YES];
        [GrowlApplicationBridge setGrowlDelegate:self];
    }
    return self;
}

+ (BOOL)isGrowlInstalled { return [GrowlApplicationBridge isGrowlInstalled]; }
+ (BOOL)isGrowlRunning { return [GrowlApplicationBridge isGrowlRunning]; }

+ (NSString *)growlState {
    if ([self isGrowlRunning]) return @"Growl is running.";
    if ([self isGrowlInstalled]) return @"Growl is installed but not running; start it in System Preferences > Growl.";
    return @"Growl isn't installed, so no notices appear; everything else works the same. "
           "(Growl 1.2 for Leopard, 1.1 for Tiger.)";
}

/* the start of a reply, on one line, cut at a word */
static NSString *gist (NSString *t) {
    NSMutableString *s = [NSMutableString stringWithString:t ?: @""];
    [s replaceOccurrencesOfString:@"\n" withString:@" " options:0 range:NSMakeRange (0, [s length])];
    NSString *x = [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    if ([x length] <= MAX_TEXT) return x;
    x = [x substringToIndex:MAX_TEXT];
    NSRange sp = [x rangeOfString:@" " options:NSBackwardsSearch];
    if (sp.location != NSNotFound && sp.location > MAX_TEXT / 2) x = [x substringToIndex:sp.location];
    return [x stringByAppendingString:@"..."];
}

- (BOOL)replyEndedIn:(PCConversation *)c error:(NSString *)err {
    if (![PCSettings growlNotices] || c == nil) return NO;
    NSString *desc;
    if (err != nil) desc = [@"Reply failed: " stringByAppendingString:err];
    else {
        PCMessage *last = [[c messages] lastObject];
        desc = gist ([[last role] isEqual:@"assistant"] ? [last text] : nil);
        if ([desc length] == 0) desc = @"Claude has replied.";
    }
    [GrowlApplicationBridge notifyWithTitle:[c title] ?: @"ppcCode" description:desc
                           notificationName:err != nil ? PCNoteFailed : PCNoteFinished
                                   iconData:nil priority:0 isSticky:NO
                               clickContext:[c ident] identifier:[c ident]];
    return YES;
}

- (BOOL)approvalNeededIn:(PCConversation *)c command:(NSString *)command {
    if (![PCSettings growlNotices] || c == nil) return NO;
    [GrowlApplicationBridge notifyWithTitle:[c title] ?: @"ppcCode"
                                description:[@"Claude wants to run a command: " stringByAppendingString:gist (command)]
                           notificationName:PCNoteApproval iconData:nil priority:1 isSticky:YES
                               clickContext:[c ident] identifier:[@"ask-" stringByAppendingString:[c ident]]];
    return YES;
}

/* --- GrowlApplicationBridgeDelegate --- */

- (NSDictionary *)registrationDictionaryForGrowl {
    NSArray *all = [NSArray arrayWithObjects:PCNoteFinished, PCNoteFailed, PCNoteApproval, nil];
    NSDictionary *descs = [NSDictionary dictionaryWithObjectsAndKeys:
        @"Claude finished a reply while you were elsewhere", PCNoteFinished,
        @"A reply stopped with an error while you were elsewhere", PCNoteFailed,
        @"Claude is waiting for your OK to run a command in a shared folder", PCNoteApproval, nil];
    return [NSDictionary dictionaryWithObjectsAndKeys:all, GROWL_NOTIFICATIONS_ALL, all, GROWL_NOTIFICATIONS_DEFAULT,
            descs, GROWL_NOTIFICATIONS_DESCRIPTIONS, nil];
}

- (NSString *)applicationNameForGrowl { return @"ppcCode"; }

- (void)growlNotificationWasClicked:(id)context {
    if (![context isKindOfClass:[NSString class]] || [context length] == 0) return;
    if ([delegate respondsToSelector:@selector(notifierClickedChat:)]) [delegate notifierClickedChat:context];
}
@end
