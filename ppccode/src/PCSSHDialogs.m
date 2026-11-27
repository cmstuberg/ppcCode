#import "PCSSHDialogs.h"
#import "PCUI.h"

@implementation PCSSHDialogs

- (id)init {
    if ((self = [super init])) { mainThread = [[NSThread currentThread] retain]; asked = [[NSMutableArray alloc] init]; }
    return self;
}
- (void)dealloc { [mainThread release]; [panel release]; [testAnswers release]; [asked release]; [super dealloc]; }
- (void)setTestAnswers:(NSArray *)a { [testAnswers release]; testAnswers = [a mutableCopy]; }
- (NSArray *)asked { return asked; }

- (id)nextTestAnswer {
    if ([testAnswers count] == 0) return nil;
    id a = [[[testAnswers objectAtIndex:0] retain] autorelease];
    [(NSMutableArray *) testAnswers removeObjectAtIndex:0];
    return a;
}

/* --- on the main thread --- */

- (void)trustOnMain:(NSMutableDictionary *)q {
    [asked addObject:[NSString stringWithFormat:@"trust %@ %@", [q objectForKey:@"host"], [q objectForKey:@"fingerprint"]]];
    if (testAnswers != nil) { [q setObject:[self nextTestAnswer] ?: [NSNumber numberWithBool:NO] forKey:@"answer"]; return; }
    [NSApp activateIgnoringOtherApps:YES];
    NSAlert *a = [[[NSAlert alloc] init] autorelease];
    [a setMessageText:[NSString stringWithFormat:@"Connect to %@?", [q objectForKey:@"host"]]];
    [a setInformativeText:[NSString stringWithFormat:@"ppcCode hasn't connected to %@ before. Its %@ key's fingerprint is\n\n%@\n\n"
        "If you can, compare it with what the machine itself says (ssh-keygen -lf on its /etc/ssh/ssh_host_*_key.pub). "
        "Once you connect, ppcCode remembers this key, and refuses to connect if it ever changes.",
        [q objectForKey:@"host"], [q objectForKey:@"type"], [q objectForKey:@"fingerprint"]]];
    [a addButtonWithTitle:@"Connect"];
    [a addButtonWithTitle:@"Cancel"];
    [q setObject:[NSNumber numberWithBool:[a runModal] == NSAlertFirstButtonReturn] forKey:@"answer"];
}

- (void)panelDone:(NSButton *)b { [NSApp stopModalWithCode:[b tag]]; }

- (void)secretOnMain:(NSMutableDictionary *)q {
    [asked addObject:[q objectForKey:@"prompt"]];
    if (testAnswers != nil) { id a = [self nextTestAnswer]; if ([a isKindOfClass:[NSString class]]) [q setObject:a forKey:@"answer"]; return; }
    if (panel == nil) {
        panel = [[NSPanel alloc] initWithContentRect:NSMakeRect (0, 0, 400, 128) styleMask:NSTitledWindowMask backing:NSBackingStoreBuffered defer:YES];
        [panel setTitle:@"ppcCode"];
        NSView *v = [panel contentView];
        promptLabel = PCLabel (v, @"", NSMakeRect (20, 86, 360, 32), 12);
        [[promptLabel cell] setWraps:YES];
        field = [[[NSSecureTextField alloc] initWithFrame:NSMakeRect (20, 56, 360, 22)] autorelease];
        [v addSubview:field];
        NSButton *ok = PCButton (v, @"OK", NSMakeRect (294, 12, 92, 30), self, @selector(panelDone:));
        [ok setTag:1];
        [ok setKeyEquivalent:@"\r"];
        NSButton *no = PCButton (v, @"Cancel", NSMakeRect (202, 12, 92, 30), self, @selector(panelDone:));
        [no setTag:0];
        [no setKeyEquivalent:@"\033"];
    }
    [promptLabel setStringValue:[q objectForKey:@"prompt"]];
    [field setStringValue:@""];
    [panel center];
    [NSApp activateIgnoringOtherApps:YES];
    [panel makeFirstResponder:field];
    int code = [NSApp runModalForWindow:panel];
    [panel orderOut:nil];
    if (code == 1) [q setObject:[field stringValue] forKey:@"answer"];
    [field setStringValue:@""];   /* don't keep it around */
}

- (void)onMain:(SEL)sel with:(NSMutableDictionary *)q {
    if ([NSThread currentThread] == mainThread) [self performSelector:sel withObject:q];
    else [self performSelectorOnMainThread:sel withObject:q waitUntilDone:YES];
}

/* --- PCSSHPrompter (any thread) --- */

- (BOOL)sshTrustHost:(NSString *)host keyType:(NSString *)type fingerprint:(NSString *)fp {
    NSMutableDictionary *q = [NSMutableDictionary dictionaryWithObjectsAndKeys:host, @"host", type, @"type", fp, @"fingerprint", nil];
    [self onMain:@selector(trustOnMain:) with:q];
    return [[q objectForKey:@"answer"] boolValue];
}

- (NSString *)sshSecret:(NSString *)prompt forHost:(NSString *)host {
    NSMutableDictionary *q = [NSMutableDictionary dictionaryWithObjectsAndKeys:prompt, @"prompt", host, @"host", nil];
    [self onMain:@selector(secretOnMain:) with:q];
    return [q objectForKey:@"answer"];
}
@end
