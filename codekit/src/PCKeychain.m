#import "PCKeychain.h"
#include <Security/Security.h>

static NSString *serviceName = nil;

static const char *service (void) { return [[PCKeychain service] UTF8String]; }

@implementation PCKeychain

+ (void)setService:(NSString *)s { if (s != serviceName) { [serviceName release]; serviceName = [s copy]; } }
+ (NSString *)service {
    if (serviceName != nil) return serviceName;
    return [[NSBundle mainBundle] bundleIdentifier] ?: @"CodeKit";
}

/* caller releases the item */
+ (SecKeychainItemRef)itemForAccount:(NSString *)account secret:(NSString **)secret {
    const char *svc = service (), *acc = [account UTF8String];
    UInt32 len = 0;
    void *data = NULL;
    SecKeychainItemRef item = NULL;
    OSStatus st = SecKeychainFindGenericPassword (NULL, strlen (svc), svc, strlen (acc), acc,
                                                  secret ? &len : NULL, secret ? &data : NULL, &item);
    if (st != noErr) return NULL;
    if (secret) {
        *secret = [[[NSString alloc] initWithBytes:data length:len encoding:NSUTF8StringEncoding] autorelease];
        SecKeychainItemFreeContent (NULL, data);
    }
    return item;
}

+ (NSString *)secretForAccount:(NSString *)account {
    if ([account length] == 0) return nil;
    NSString *s = nil;
    SecKeychainItemRef item = [self itemForAccount:account secret:&s];
    if (item) CFRelease (item);
    return s;
}

+ (BOOL)setSecret:(NSString *)secret forAccount:(NSString *)account {
    if ([account length] == 0) return NO;
    if ([secret length] == 0) { [self removeSecretForAccount:account]; return YES; }
    const char *svc = service (), *acc = [account UTF8String], *pw = [secret UTF8String];
    SecKeychainItemRef item = [self itemForAccount:account secret:NULL];
    OSStatus st;
    if (item) {
        st = SecKeychainItemModifyAttributesAndData (item, NULL, strlen (pw), pw);
        CFRelease (item);
    } else {
        st = SecKeychainAddGenericPassword (NULL, strlen (svc), svc, strlen (acc), acc, strlen (pw), pw, NULL);
    }
    return st == noErr;
}

static OSStatus lastStatus = 0;
+ (int)lastStatus { return (int) lastStatus; }

+ (NSString *)secretForAccount:(NSString *)account result:(PCKeychainResult *)result {
    *result = PCKeychainOtherError;
    if ([account length] == 0) return nil;
    /* Locked: say so before looking (a lookup would put up an unlock dialog). Then an
     * ordinary lookup: the program that saved the item reads it without a dialog. (With
     * dialogs switched off, Leopard refuses even a trusted program: errSecAuthFailed.)
     * Over SSH there's no dialog to show, so an untrusted lookup fails at once. */
    SecKeychainRef kc = NULL;
    SecKeychainStatus ks = kSecUnlockStateStatus;
    if (SecKeychainCopyDefault (&kc) == noErr) { SecKeychainGetStatus (kc, &ks); CFRelease (kc); }
    if (!(ks & kSecUnlockStateStatus)) { *result = PCKeychainLocked; lastStatus = errSecInteractionNotAllowed; return nil; }
    const char *svc = service (), *acc = [account UTF8String];
    UInt32 len = 0;
    void *data = NULL;
    OSStatus st = SecKeychainFindGenericPassword (NULL, strlen (svc), svc, strlen (acc), acc, &len, &data, NULL);
    lastStatus = st;
    if (st == noErr) {
        NSString *s = [[[NSString alloc] initWithBytes:data length:len encoding:NSUTF8StringEncoding] autorelease];
        SecKeychainItemFreeContent (NULL, data);
        *result = PCKeychainOK;
        return s;
    }
    if (st == errSecItemNotFound) *result = PCKeychainNotFound;
    else if (st == errSecInteractionNotAllowed || st == errSecAuthFailed || st == userCanceledErr) *result = PCKeychainNotAllowed;
    return nil;
}

+ (BOOL)unlockWithPassword:(NSString *)password {
    const char *pw = [password UTF8String];
    return SecKeychainUnlock (NULL, strlen (pw), pw, TRUE) == noErr;
}

+ (BOOL)setSecret:(NSString *)secret forAccount:(NSString *)account alsoTrusting:(NSArray *)paths {
    if ([account length] == 0 || [secret length] == 0) return NO;
    NSMutableArray *apps = [NSMutableArray array];
    SecTrustedApplicationRef me = NULL;
    if (SecTrustedApplicationCreateFromPath (NULL, &me) == noErr) { [apps addObject:(id) me]; CFRelease (me); }
    NSEnumerator *e = [paths objectEnumerator];
    NSString *p;
    while ((p = [e nextObject])) {
        SecTrustedApplicationRef t = NULL;
        if ([[NSFileManager defaultManager] fileExistsAtPath:p] && SecTrustedApplicationCreateFromPath ([p fileSystemRepresentation], &t) == noErr) {
            [apps addObject:(id) t];
            CFRelease (t);
        }
    }
    const char *svc = service (), *acc = [account UTF8String], *pw = [secret UTF8String];
    SecAccessRef access = NULL;
    if (SecAccessCreate ((CFStringRef) [NSString stringWithUTF8String:svc], (CFArrayRef) apps, &access) != noErr) return NO;
    [self removeSecretForAccount:account];
    SecKeychainAttribute attrs[3];
    attrs[0].tag = kSecLabelItemAttr;   attrs[0].length = strlen (svc); attrs[0].data = (void *) svc;
    attrs[1].tag = kSecAccountItemAttr; attrs[1].length = strlen (acc); attrs[1].data = (void *) acc;
    attrs[2].tag = kSecServiceItemAttr; attrs[2].length = strlen (svc); attrs[2].data = (void *) svc;
    SecKeychainAttributeList list = { 3, attrs };
    SecKeychainItemRef item = NULL;
    OSStatus st = SecKeychainItemCreateFromContent (kSecGenericPasswordItemClass, &list, strlen (pw), pw, NULL, access, &item);
    CFRelease (access);
    if (item) CFRelease (item);
    return st == noErr;
}

+ (void)removeSecretForAccount:(NSString *)account {
    if ([account length] == 0) return;
    SecKeychainItemRef item = [self itemForAccount:account secret:NULL];
    if (item) { SecKeychainItemDelete (item); CFRelease (item); }
}
@end
