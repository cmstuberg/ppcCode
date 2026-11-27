/* iconart OUT.png: draws ppcCode's 512 px app icon (our own art): a cream chat
 * bubble holding an orange ">_" prompt, on a dark slate rounded tile. Run in a GUI
 * session (tools/gui-run); then tools/make-icns.sh OUT.png ppcCode.icns. */
#import <Cocoa/Cocoa.h>

static NSBezierPath *rounded (NSRect r, float rad) {
    NSBezierPath *p = [NSBezierPath bezierPath];
    [p moveToPoint:NSMakePoint (NSMinX (r) + rad, NSMinY (r))];
    [p appendBezierPathWithArcFromPoint:NSMakePoint (NSMaxX (r), NSMinY (r)) toPoint:NSMakePoint (NSMaxX (r), NSMaxY (r)) radius:rad];
    [p appendBezierPathWithArcFromPoint:NSMakePoint (NSMaxX (r), NSMaxY (r)) toPoint:NSMakePoint (NSMinX (r), NSMaxY (r)) radius:rad];
    [p appendBezierPathWithArcFromPoint:NSMakePoint (NSMinX (r), NSMaxY (r)) toPoint:NSMakePoint (NSMinX (r), NSMinY (r)) radius:rad];
    [p appendBezierPathWithArcFromPoint:NSMakePoint (NSMinX (r), NSMinY (r)) toPoint:NSMakePoint (NSMaxX (r), NSMinY (r)) radius:rad];
    [p closePath];
    return p;
}

static NSColor *rgb (float r, float g, float b) { return [NSColor colorWithCalibratedRed:r green:g blue:b alpha:1]; }

int main (int argc, char **argv) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    [NSApplication sharedApplication];
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:512 pixelsHigh:512
        bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSCalibratedRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    [NSGraphicsContext saveGraphicsState];
    [NSGraphicsContext setCurrentContext:[NSGraphicsContext graphicsContextWithBitmapImageRep:rep]];
    [[NSColor clearColor] set];
    NSRectFill (NSMakeRect (0, 0, 512, 512));

    /* tile: dark slate, lighter towards the top, soft shadow */
    NSShadow *sh = [[[NSShadow alloc] init] autorelease];
    [sh setShadowOffset:NSMakeSize (0, -8)];
    [sh setShadowBlurRadius:14];
    [sh setShadowColor:[[NSColor blackColor] colorWithAlphaComponent:0.45]];
    [NSGraphicsContext saveGraphicsState];
    [sh set];
    NSBezierPath *tile = rounded (NSMakeRect (36, 44, 440, 440), 96);
    [rgb (0.15, 0.17, 0.21) set];
    [tile fill];
    [NSGraphicsContext restoreGraphicsState];
    int i;
    for (i = 0; i < 60; i++) {
        [NSGraphicsContext saveGraphicsState];
        [tile addClip];
        [[NSColor colorWithCalibratedRed:0.55 green:0.62 blue:0.75 alpha:0.012] set];
        NSRectFillUsingOperation (NSMakeRect (36, 484 - i * 7, 440, i * 7), NSCompositeSourceOver);
        [NSGraphicsContext restoreGraphicsState];
    }
    /* a thin light rim */
    [[NSColor colorWithCalibratedWhite:1 alpha:0.10] set];
    NSBezierPath *rim = rounded (NSMakeRect (39, 47, 434, 434), 93);
    [rim setLineWidth:3];
    [rim stroke];

    /* bubble, tail at the lower left */
    NSBezierPath *b = rounded (NSMakeRect (86, 160, 340, 240), 64);
    NSBezierPath *tail = [NSBezierPath bezierPath];
    [tail moveToPoint:NSMakePoint (140, 180)];
    [tail lineToPoint:NSMakePoint (106, 96)];
    [tail lineToPoint:NSMakePoint (226, 170)];
    [tail closePath];
    [b appendBezierPath:tail];
    [b setWindingRule:NSNonZeroWindingRule];
    [NSGraphicsContext saveGraphicsState];
    NSShadow *bs = [[[NSShadow alloc] init] autorelease];
    [bs setShadowOffset:NSMakeSize (0, -5)];
    [bs setShadowBlurRadius:10];
    [bs setShadowColor:[[NSColor blackColor] colorWithAlphaComponent:0.5]];
    [bs set];
    [rgb (0.98, 0.95, 0.89) set];
    [b fill];
    [NSGraphicsContext restoreGraphicsState];

    /* the prompt: ">" and "_" as thick round strokes */
    NSColor *orange = rgb (0.90, 0.45, 0.18);
    [orange set];
    NSBezierPath *chev = [NSBezierPath bezierPath];
    [chev moveToPoint:NSMakePoint (162, 340)];
    [chev lineToPoint:NSMakePoint (238, 280)];
    [chev lineToPoint:NSMakePoint (162, 220)];
    [chev setLineWidth:34];
    [chev setLineCapStyle:NSRoundLineCapStyle];
    [chev setLineJoinStyle:NSRoundLineJoinStyle];
    [chev stroke];
    NSBezierPath *under = [NSBezierPath bezierPath];
    [under moveToPoint:NSMakePoint (272, 220)];
    [under lineToPoint:NSMakePoint (352, 220)];
    [under setLineWidth:34];
    [under setLineCapStyle:NSRoundLineCapStyle];
    [under stroke];

    [NSGraphicsContext restoreGraphicsState];
    [[rep representationUsingType:NSPNGFileType properties:[NSDictionary dictionary]]
        writeToFile:[NSString stringWithUTF8String:argv[1]] atomically:YES];
    [pool release];
    return 0;
}
