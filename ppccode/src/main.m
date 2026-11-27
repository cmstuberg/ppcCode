#import <Cocoa/Cocoa.h>
#import "PCAppController.h"

int PCCommandLineMain (int argc, char **argv);   /* cli/main.m */

int main (int argc, char **argv) {
    if (argc > 1 && strcmp (argv[1], "--cli") == 0) return PCCommandLineMain (argc, argv);   /* no window server needed */
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSString *uitest = nil;
    int i;
    for (i = 1; i + 1 < argc; i++) if (strcmp (argv[i], "--uitest") == 0) uitest = [NSString stringWithUTF8String:argv[i + 1]];
    [NSApplication sharedApplication];
    PCAppController *c = [[PCAppController alloc] initWithUITestDir:uitest];
    [NSApp setDelegate:c];
    [NSApp run];
    [c release];
    [pool release];
    return 0;
}
