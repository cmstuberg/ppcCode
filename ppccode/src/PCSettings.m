#import "PCSettings.h"
#import "PCKeychain.h"
#import "PCModels.h"
#include "ppctls.h"

#define KEY_ACCOUNT @"api-key"

@implementation PCSettings
static NSUserDefaults *ud (void) { return [NSUserDefaults standardUserDefaults]; }
+ (NSString *)apiKey { return [PCKeychain secretForAccount:KEY_ACCOUNT]; }
+ (BOOL)setAPIKey:(NSString *)key {
    return [PCKeychain setSecret:[key stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] forAccount:KEY_ACCOUNT];
}
+ (NSString *)baseURL {
    const char *env = getenv ("PPCCODE_API_BASE");   /* tests of the command-line tool */
    if (env != NULL && *env) return [NSString stringWithUTF8String:env];
    NSString *b = [ud () stringForKey:@"APIBaseURL"];
    return [b length] > 0 ? b : PC_API_BASE;
}
+ (PCAPI *)api {
    NSString *k = [self apiKey];
    if ([k length] == 0) return nil;
    PCAPI *a = [PCAPI apiWithBaseURL:[self baseURL] key:k];
    NSString *v = [[[NSBundle mainBundle] infoDictionary] objectForKey:@"CFBundleShortVersionString"];
    [a setUserAgent:[NSString stringWithFormat:@"ppcCode/%@ (%s)", v ?: @"0", ppctls_version ()]];
    return a;
}
+ (NSString *)defaultModel {
    NSString *m = [ud () stringForKey:@"DefaultModel"];
    return PCModelInfo (m) != nil ? m : PC_DEFAULT_MODEL;
}
+ (NSString *)defaultEffort {
    NSString *e = [ud () stringForKey:@"DefaultEffort"];
    return [PCEffortLevels () containsObject:e] ? e : @"medium";
}
+ (BOOL)showThinking { return [ud () boolForKey:@"ShowThinking"]; }
+ (BOOL)webTools { return [ud () objectForKey:@"WebTools"] == nil ? YES : [ud () boolForKey:@"WebTools"]; }
+ (NSString *)instructions { return [ud () stringForKey:@"Instructions"] ?: @""; }
+ (BOOL)growlNotices { return [ud () objectForKey:@"GrowlNotices"] == nil ? YES : [ud () boolForKey:@"GrowlNotices"]; }
+ (void)setDefaultModel:(NSString *)m { [ud () setObject:m forKey:@"DefaultModel"]; }
+ (void)setDefaultEffort:(NSString *)e { [ud () setObject:e forKey:@"DefaultEffort"]; }
+ (void)setShowThinking:(BOOL)b { [ud () setBool:b forKey:@"ShowThinking"]; }
+ (void)setWebTools:(BOOL)b { [ud () setBool:b forKey:@"WebTools"]; }
+ (void)setInstructions:(NSString *)s { [ud () setObject:s ?: @"" forKey:@"Instructions"]; }
+ (void)setGrowlNotices:(BOOL)b { [ud () setBool:b forKey:@"GrowlNotices"]; }
+ (void)removeAPIKey { [PCKeychain removeSecretForAccount:KEY_ACCOUNT]; }
@end
