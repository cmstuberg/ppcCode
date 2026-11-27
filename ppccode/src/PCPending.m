#import <Quartz/Quartz.h>   /* PDFKit: a PDF's text for search */
#import "PCPending.h"
#import "PCAttachPrep.h"

@implementation PCPending

- (id)initWithPath:(NSString *)p library:(PCLibrary *)l api:(PCAPI *)a delegate:(id)d {
    if ((self = [super init])) { path = [p copy]; library = [l retain]; api = [a retain]; delegate = d; }
    return self;
}

- (id)initWithRecord:(NSDictionary *)r delegate:(id)d {
    if ((self = [super init])) { record = [r copy]; state = PCPendingReady; delegate = d; reused = YES; }
    return self;
}

- (void)dealloc {
    [path release]; [error release]; [prepared release]; [record release]; [upload release]; [library release]; [api release];
    [super dealloc];
}

- (PCPendingState)state { return state; }
- (double)progress { return progress; }
- (NSString *)error { return error; }
- (NSDictionary *)record { return record; }
- (BOOL)reused { return reused; }
- (NSString *)name {
    if (record != nil) return [record objectForKey:@"originalName"] ?: [record objectForKey:@"name"];
    return [path lastPathComponent];
}
- (NSString *)note { return [(record ?: prepared) objectForKey:@"note"]; }

- (NSString *)label {
    switch (state) {
    case PCPendingPreparing: return [NSString stringWithFormat:@"%@ (preparing)", [self name]];
    case PCPendingUploading: return [NSString stringWithFormat:@"%@ (uploading %d%%)", [self name], (int) (progress * 100)];
    case PCPendingFailed: return [NSString stringWithFormat:@"%@ (failed)", [self name]];
    default: return [self name];
    }
}

- (void)changed { if ([delegate respondsToSelector:@selector(pendingChanged:)]) [delegate pendingChanged:self]; }

- (void)fail:(NSString *)e {
    [error release]; error = [e copy];
    state = PCPendingFailed;
    [self changed];
}

- (void)start {
    if (state != PCPendingPreparing || path == nil) return;
    [self retain];
    [NSThread detachNewThreadSelector:@selector(prep:) toTarget:self withObject:[library preparedDir]];
}

/* Save the attachment's text for search (text files as sent, PDFs via PDFKit),
 * by content hash, once. Images have none. At most 2 MB of text. */
static void saveSearchText (NSDictionary *p, NSString *dir) {
    NSString *sha = [p objectForKey:@"sha256"], *mime = [p objectForKey:@"mime"], *file = [p objectForKey:@"path"];
    if ([sha length] == 0 || file == nil) return;
    NSString *out = [dir stringByAppendingPathComponent:[sha stringByAppendingPathExtension:@"txt"]];
    if ([[NSFileManager defaultManager] fileExistsAtPath:out]) return;
    NSString *text = nil;
    if ([mime isEqual:@"text/plain"]) {
        NSData *d = [NSData dataWithContentsOfFile:file];
        if ([d length] > 2 * 1024 * 1024) d = [d subdataWithRange:NSMakeRange (0, 2 * 1024 * 1024)];
        text = d != nil ? [[[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] autorelease] : nil;
    } else if ([mime isEqual:@"application/pdf"]) {
        @try {
            PDFDocument *doc = [[[PDFDocument alloc] initWithURL:[NSURL fileURLWithPath:file]] autorelease];
            text = [doc string];
        } @catch (id x) { text = nil; }
        if ([text length] > 2 * 1024 * 1024) text = [text substringToIndex:2 * 1024 * 1024];
    }
    if ([text length] == 0) return;
    [[NSFileManager defaultManager] createDirectoryAtPath:dir attributes:nil];
    [[text dataUsingEncoding:NSUTF8StringEncoding] writeToFile:out atomically:YES];
}

- (void)prep:(NSString *)dir {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSString *err = nil;
    NSDictionary *p = PCPrepareAttachment (path, dir, &err);
    if (p != nil) saveSearchText (p, [library searchTextDir]);
    [self performSelectorOnMainThread:@selector(prepared:) withObject:[NSArray arrayWithObjects:p ?: (id) [NSNull null], err ?: @"", nil]
                        waitUntilDone:NO];
    [pool release];
}

- (void)prepared:(NSArray *)a {
    [self autorelease];
    if (state != PCPendingPreparing) return;   /* cancelled */
    id p = [a objectAtIndex:0];
    if (p == [NSNull null]) { [self fail:[a objectAtIndex:1]]; return; }
    prepared = [p retain];
    NSDictionary *have = nil;
    @synchronized ([library files]) { have = [[library files] recordForSHA:[p objectForKey:@"sha256"]]; }
    if (have != nil) {
        NSMutableDictionary *r = [NSMutableDictionary dictionaryWithDictionary:have];
        [r setObject:[p objectForKey:@"originalName"] forKey:@"originalName"];
        record = [r copy];
        reused = YES;
        state = PCPendingReady;
        [self changed];
        return;
    }
    if (api == nil) { [self fail:@"No API key yet."]; return; }
    state = PCPendingUploading;
    upload = [[PCUpload alloc] initWithAPI:api path:[p objectForKey:@"path"] name:[p objectForKey:@"name"]
                                      mime:[p objectForKey:@"mime"] local:p delegate:self];
    [upload start];
    [self changed];
}

- (void)upload:(PCUpload *)u event:(NSString *)kind info:(NSDictionary *)info {
    if ([kind isEqual:@"progress"]) {
        double total = [[info objectForKey:@"total"] doubleValue];
        progress = total > 0 ? [[info objectForKey:@"sent"] doubleValue] / total : 0;
        [self changed];
        return;
    }
    [upload release]; upload = nil;
    if ([prepared objectForKey:@"converted"] != nil)   /* our temporary copy */
        [[NSFileManager defaultManager] removeFileAtPath:[prepared objectForKey:@"path"] handler:nil];
    NSDictionary *r = [info objectForKey:@"record"];
    if (r == nil) { if (state != PCPendingFailed) [self fail:[info objectForKey:@"error"]]; return; }
    NSMutableDictionary *m = [NSMutableDictionary dictionaryWithDictionary:r];
    [m removeObjectForKey:@"path"];
    record = [m copy];
    @synchronized ([library files]) { [[library files] addRecord:record]; [[library files] save]; }
    state = PCPendingReady;
    [self changed];
}

- (void)cancel {
    [upload cancel];
    if (state == PCPendingPreparing || state == PCPendingUploading) { state = PCPendingFailed; [error release]; error = [@"Cancelled" retain]; }
    delegate = nil;
}
@end
