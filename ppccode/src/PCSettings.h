/* PCSettings: the user's choices (NSUserDefaults) and the API key (keychain). */
#import <Foundation/Foundation.h>
#import "PCAPI.h"

@interface PCSettings : NSObject
+ (NSString *)apiKey;
+ (BOOL)setAPIKey:(NSString *)key;
/* PC_API_BASE unless the hidden default "APIBaseURL" says otherwise (tests). */
+ (NSString *)baseURL;
+ (PCAPI *)api;                       /* nil without a key */
+ (NSString *)defaultModel;
+ (NSString *)defaultEffort;
+ (BOOL)showThinking;
+ (BOOL)webTools;
+ (NSString *)instructions;           /* global custom instructions */
+ (BOOL)growlNotices;                  /* Growl notice when a reply ends elsewhere (default on) */
+ (void)setDefaultModel:(NSString *)m;
+ (void)setDefaultEffort:(NSString *)e;
+ (void)setShowThinking:(BOOL)b;
+ (void)setWebTools:(BOOL)b;
+ (void)setInstructions:(NSString *)s;
+ (void)setGrowlNotices:(BOOL)b;
+ (void)removeAPIKey;
@end
