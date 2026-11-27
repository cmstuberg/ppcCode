/* PCKeychain: generic passwords in the login keychain. The service is the bundle id
 * unless set (a command-line tool sharing an app's key sets the app's id). */
#import <Foundation/Foundation.h>
@interface PCKeychain : NSObject
+ (void)setService:(NSString *)s;        /* nil: the bundle id again */
+ (NSString *)service;
+ (NSString *)secretForAccount:(NSString *)account;
+ (BOOL)setSecret:(NSString *)secret forAccount:(NSString *)account;   /* empty = remove */
+ (void)removeSecretForAccount:(NSString *)account;

/* For programs without a window (a command-line tool, maybe over SSH):
 * the secret, or nil and why: PCKeychainNotFound, PCKeychainLocked (unlock it first),
 * PCKeychainNotAllowed (the item doesn't trust this program), PCKeychainOtherError.
 * Doesn't ask to unlock (it says Locked); a program the item doesn't trust may get a
 * dialog in a GUI session (over SSH there's none: NotAllowed). */
typedef enum { PCKeychainOK = 0, PCKeychainNotFound, PCKeychainLocked, PCKeychainNotAllowed, PCKeychainOtherError } PCKeychainResult;
+ (NSString *)secretForAccount:(NSString *)account result:(PCKeychainResult *)result;
+ (int)lastStatus;   /* the OSStatus behind the last result (for messages) */
/* Unlock the default (login) keychain with its password. */
+ (BOOL)unlockWithPassword:(NSString *)password;
/* Save a secret that these other programs (paths to executables) may read too, without
 * asking; the program saving it is always trusted. Replaces any item there was. */
+ (BOOL)setSecret:(NSString *)secret forAccount:(NSString *)account alsoTrusting:(NSArray *)paths;
@end
