/* linktest: a program the way a later app uses CodeKit: one header, the fat library.
 * Every class and function links and answers; the keychain's service can be set (a
 * command-line tool sharing an app's key). No network, no keychain items touched. */
#import "CodeKit.h"
#include <stdio.h>

static int checks, failed;
static void kcheck (BOOL ok, const char *what) { checks++; if (!ok) failed++; printf ("%s  %s\n", ok ? "ok  " : "FAIL", what); }

int main (void) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    kcheck (strlen (CODEKIT_VERSION) > 0, "CODEKIT_VERSION");
    PCAPI *api = [PCAPI apiWithBaseURL:@"http://127.0.0.1:1/" key:@"k"];
    kcheck ([[api urlForPath:@"/v1/messages"] isEqual:@"http://127.0.0.1:1/v1/messages"], "PCAPI: base URL + path");
    kcheck ([PCJSONFromObject ([NSDictionary dictionaryWithObjectsAndKeys:@"b", @"z", @"a", @"y", nil]) isEqual:@"{\"y\":\"a\",\"z\":\"b\"}"],
           "PCJSON: keys sorted");
    kcheck (PCModelInfo (PC_DEFAULT_MODEL) != nil && [PCEffortLevels () count] == 5, "PCModels: default model known, effort levels");
    kcheck ([PCFormatCost (0.01234) hasPrefix:@"$0.01"], "PCModels: cost formatting");
    PCConversation *c = [[[PCConversation alloc] init] autorelease];
    kcheck (c != nil && [[c messages] count] == 0, "PCConversation: a new one is empty");
    PCProject *p = [[[PCProject alloc] initWithName:@"P"] autorelease];
    kcheck ([[p name] isEqual:@"P"] && [[p files] count] == 0, "PCProject");
    NSString *me = [NSString stringWithUTF8String:__FILE__];
    kcheck ([[PCClassifyFile (me) objectForKey:@"kind"] isEqual:@"document"], "PCFiles: a source file is a text document");
    kcheck ([PCStream class] != nil && [PCTurn class] != nil && [PCFileStore class] != nil, "PCStream, PCTurn, PCFileStore link");
    kcheck ((void *) PCPrepareAttachment != NULL && (void *) PCHTTPRequest != NULL, "PCAttachPrep, PCHTTP link");
    kcheck ([[PCKeychain service] isEqual:@"CodeKit"], "PCKeychain: no bundle -> service CodeKit");
    [PCKeychain setService:@"io.example.app"];
    kcheck ([[PCKeychain service] isEqual:@"io.example.app"], "PCKeychain: service set (share an app's key)");
    [PCKeychain setService:nil];
    kcheck ([[PCKeychain service] isEqual:@"CodeKit"], "PCKeychain: unset again");
    printf ("%d checks, %d failed\n", checks, failed);
    [pool release];
    return failed > 0;
}
