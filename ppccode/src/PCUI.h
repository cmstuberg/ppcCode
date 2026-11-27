/* PCUI: small helpers for nib-less windows. */
#import <Cocoa/Cocoa.h>

NSTextField *PCLabel (NSView *parent, NSString *text, NSRect frame, float size);
NSTextField *PCBold (NSView *parent, NSString *text, NSRect frame);
NSButton *PCButton (NSView *parent, NSString *title, NSRect frame, id target, SEL action);
NSButton *PCCheckbox (NSView *parent, NSString *title, NSRect frame, id target, SEL action);
/* titles / represented objects; the first item selected */
NSPopUpButton *PCPopUp (NSView *parent, NSRect frame, NSArray *titles, NSArray *values, id target, SEL action);
void PCSelectValue (NSPopUpButton *p, id value);
id PCSelectedValue (NSPopUpButton *p);
/* a plain-text NSTextView in a bezelled scroll view */
NSTextView *PCTextArea (NSView *parent, NSRect frame);
/* model popup items: names with prices */
NSPopUpButton *PCModelPopUp (NSView *parent, NSRect frame, id target, SEL action);
NSPopUpButton *PCEffortPopUp (NSView *parent, NSRect frame, id target, SEL action);
