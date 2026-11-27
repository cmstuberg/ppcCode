#import "PCUI.h"
#import "PCModels.h"

NSTextField *PCLabel (NSView *parent, NSString *text, NSRect f, float size) {
    NSTextField *t = [[[NSTextField alloc] initWithFrame:f] autorelease];
    [t setStringValue:text ?: @""]; [t setBezeled:NO]; [t setDrawsBackground:NO]; [t setEditable:NO]; [t setSelectable:NO];
    [t setFont:[NSFont systemFontOfSize:size]];
    [[t cell] setWraps:YES];
    [parent addSubview:t];
    return t;
}

NSTextField *PCBold (NSView *parent, NSString *text, NSRect f) {
    NSTextField *t = PCLabel (parent, text, f, 13);
    [t setFont:[NSFont boldSystemFontOfSize:13]];
    return t;
}

NSButton *PCButton (NSView *parent, NSString *title, NSRect f, id target, SEL action) {
    NSButton *b = [[[NSButton alloc] initWithFrame:f] autorelease];
    [b setBezelStyle:NSRoundedBezelStyle]; [b setTitle:title]; [b setTarget:target]; [b setAction:action];
    [parent addSubview:b];
    return b;
}

NSButton *PCCheckbox (NSView *parent, NSString *title, NSRect f, id target, SEL action) {
    NSButton *b = [[[NSButton alloc] initWithFrame:f] autorelease];
    [b setButtonType:NSSwitchButton]; [b setTitle:title]; [b setTarget:target]; [b setAction:action];
    [parent addSubview:b];
    return b;
}

NSPopUpButton *PCPopUp (NSView *parent, NSRect f, NSArray *titles, NSArray *values, id target, SEL action) {
    NSPopUpButton *p = [[[NSPopUpButton alloc] initWithFrame:f pullsDown:NO] autorelease];
    unsigned i;
    for (i = 0; i < [titles count]; i++) {
        [p addItemWithTitle:[titles objectAtIndex:i]];
        [[p lastItem] setRepresentedObject:[values objectAtIndex:i]];
    }
    [p setTarget:target]; [p setAction:action];
    [parent addSubview:p];
    return p;
}

void PCSelectValue (NSPopUpButton *p, id value) {
    int i;
    for (i = 0; i < [p numberOfItems]; i++)
        if ([[[p itemAtIndex:i] representedObject] isEqual:value]) { [p selectItemAtIndex:i]; return; }
}

id PCSelectedValue (NSPopUpButton *p) { return [[p selectedItem] representedObject]; }

NSTextView *PCTextArea (NSView *parent, NSRect f) {
    NSScrollView *sv = [[[NSScrollView alloc] initWithFrame:f] autorelease];
    [sv setHasVerticalScroller:YES];
    [sv setBorderType:NSBezelBorder];
    NSTextView *t = [[[NSTextView alloc] initWithFrame:[[sv contentView] bounds]] autorelease];
    [t setRichText:NO];
    [t setImportsGraphics:NO];
    [t setFont:[NSFont systemFontOfSize:12]];
    [t setAutoresizingMask:NSViewWidthSizable];
    [[t textContainer] setWidthTracksTextView:YES];
    [sv setDocumentView:t];
    [parent addSubview:sv];
    return t;
}

NSPopUpButton *PCModelPopUp (NSView *parent, NSRect f, id target, SEL action) {
    NSMutableArray *t = [NSMutableArray array], *v = [NSMutableArray array];
    NSEnumerator *e = [PCModelList () objectEnumerator];
    NSDictionary *m;
    while ((m = [e nextObject])) { [t addObject:[m objectForKey:@"name"]]; [v addObject:[m objectForKey:@"id"]]; }
    NSPopUpButton *p = PCPopUp (parent, f, t, v, target, action);
    int i;
    for (i = 0; i < [p numberOfItems]; i++) {
        NSDictionary *mi = PCModelInfo ([[p itemAtIndex:i] representedObject]);
        [[p itemAtIndex:i] setToolTip:[NSString stringWithFormat:@"$%.2f in / $%.2f out per million tokens",
                                       [[mi objectForKey:@"input"] doubleValue], [[mi objectForKey:@"output"] doubleValue]]];
    }
    return p;
}

NSPopUpButton *PCEffortPopUp (NSView *parent, NSRect f, id target, SEL action) {
    NSArray *v = PCEffortLevels ();
    NSArray *t = [NSArray arrayWithObjects:@"Low effort", @"Medium effort", @"High effort", @"Extra-high effort", @"Max effort", nil];
    return PCPopUp (parent, f, t, v, target, action);
}
