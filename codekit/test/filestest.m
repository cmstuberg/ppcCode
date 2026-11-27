/* filestest: attachments + the Files API + projects, against test/fake-anthropic.py.
 *
 *   filestest <python> <fake-anthropic.py> <scratch dir>
 *
 * Makes its own fixtures (PNG/TIFF/BMP/JPEG with ImageIO, PDF with CoreGraphics,
 * RTF/.doc/.docx/HTML with AppKit). Prints one line per check; exits 1 on failure. */
#import <Foundation/Foundation.h>
#import <AppKit/AppKit.h>
#import "PCJSON.h"
#import "PCFiles.h"
#import "PCAttachPrep.h"
#import "PCProject.h"
#import "PCTurn.h"
#include "ppctls.h"
#include <ApplicationServices/ApplicationServices.h>
#include <stdarg.h>
#include <unistd.h>

static int failures = 0, checks = 0;
static void CHECK (BOOL cond, const char *fmt, ...) {
    va_list ap;
    checks++;
    if (cond) printf ("ok   "); else { printf ("FAIL "); failures++; }
    va_start (ap, fmt); vprintf (fmt, ap); va_end (ap);
    printf ("\n"); fflush (stdout);
}

static NSString *base, *dir, *fix, *tmp;
static PCAPI *api;

static size_t appendCb (char *p, size_t s, size_t n, void *ctx) { [(NSMutableData *) ctx appendBytes:p length:s * n]; return s * n; }
static id ctl (NSString *method, NSString *path, id body) {
    NSMutableData *d = [NSMutableData data];
    CURL *h = curl_easy_init ();
    curl_easy_setopt (h, CURLOPT_URL, [[base stringByAppendingString:path] UTF8String]);
    curl_easy_setopt (h, CURLOPT_WRITEFUNCTION, appendCb);
    curl_easy_setopt (h, CURLOPT_WRITEDATA, d);
    curl_easy_setopt (h, CURLOPT_TIMEOUT, 10L);
    curl_easy_setopt (h, CURLOPT_NOSIGNAL, 1L);
    NSData *b = nil;
    if ([method isEqualToString:@"POST"]) {
        b = [(body != nil ? PCJSONFromObject (body) : @"") dataUsingEncoding:NSUTF8StringEncoding];
        curl_easy_setopt (h, CURLOPT_POSTFIELDS, [b bytes]);
        curl_easy_setopt (h, CURLOPT_POSTFIELDSIZE, (long) [b length]);
    }
    curl_easy_perform (h);
    curl_easy_cleanup (h);
    return PCObjectFromJSONString ([[[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] autorelease]);
}
static void script (NSArray *a) { ctl (@"POST", @"/_ctl/script", a); }
static NSArray *reqlog (void) { return ctl (@"GET", @"/_ctl/log", nil); }
static NSArray *serverFiles (void) { return [ctl (@"POST", @"/_ctl/files", nil) objectForKey:@"files"]; }
static void spin (double s) { [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:s]]; }

/* --- fixtures --- */
static NSString *F (NSString *name) { return [fix stringByAppendingPathComponent:name]; }

static CGImageRef makeImage (int w, int h, float r, float g, float b) {
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB ();
    CGContextRef c = CGBitmapContextCreate (NULL, w, h, 8, w * 4, cs, kCGImageAlphaPremultipliedLast);
    CGContextSetRGBFillColor (c, r, g, b, 1);
    CGContextFillRect (c, CGRectMake (0, 0, w, h));
    CGContextSetRGBFillColor (c, 1 - r, 1 - g, 1 - b, 1);
    CGContextFillRect (c, CGRectMake (w / 4, h / 4, w / 2, h / 2));
    CGImageRef img = CGBitmapContextCreateImage (c);
    CGContextRelease (c);
    CGColorSpaceRelease (cs);
    return img;
}

static void writeImg (CGImageRef img, NSString *path, CFStringRef type) {
    CFURLRef u = CFURLCreateFromFileSystemRepresentation (NULL, (const UInt8 *) [path fileSystemRepresentation], strlen ([path fileSystemRepresentation]), false);
    CGImageDestinationRef d = CGImageDestinationCreateWithURL (u, type, 1, NULL);
    CGImageDestinationAddImage (d, img, NULL);
    CGImageDestinationFinalize (d);
    CFRelease (d); CFRelease (u);
}

static void imageSize (NSString *path, int *w, int *h) {
    CFURLRef u = CFURLCreateFromFileSystemRepresentation (NULL, (const UInt8 *) [path fileSystemRepresentation], strlen ([path fileSystemRepresentation]), false);
    CGImageSourceRef s = CGImageSourceCreateWithURL (u, NULL);
    CFRelease (u);
    *w = *h = 0;
    if (s == NULL) return;
    NSDictionary *p = [(NSDictionary *) CGImageSourceCopyPropertiesAtIndex (s, 0, NULL) autorelease];
    *w = [[p objectForKey:(NSString *) kCGImagePropertyPixelWidth] intValue];
    *h = [[p objectForKey:(NSString *) kCGImagePropertyPixelHeight] intValue];
    CFRelease (s);
}

static void makePDF (NSString *path, NSArray *pages) {
    CFURLRef u = CFURLCreateFromFileSystemRepresentation (NULL, (const UInt8 *) [path fileSystemRepresentation], strlen ([path fileSystemRepresentation]), false);
    CGRect box = CGRectMake (0, 0, 612, 792);
    CGContextRef c = CGPDFContextCreateWithURL (u, &box, NULL);
    CFRelease (u);
    NSEnumerator *e = [pages objectEnumerator];
    NSString *text;
    while ((text = [e nextObject])) {
        CGContextBeginPage (c, &box);
        CGContextSelectFont (c, "Helvetica", 28, kCGEncodingMacRoman);
        CGContextSetTextDrawingMode (c, kCGTextFill);
        CGContextSetRGBFillColor (c, 0, 0, 0, 1);
        CGContextShowTextAtPoint (c, 72, 600, [text UTF8String], strlen ([text UTF8String]));
        CGContextEndPage (c);
    }
    CGContextRelease (c);
}

static void writeAttributed (NSString *text, NSString *path, NSString *docType) {
    NSAttributedString *as = [[[NSAttributedString alloc] initWithString:text] autorelease];
    NSData *d = [as dataFromRange:NSMakeRange (0, [as length])
               documentAttributes:[NSDictionary dictionaryWithObject:docType forKey:NSDocumentTypeDocumentAttribute] error:nil];
    [d writeToFile:path atomically:YES];
}

static void makeFixtures (void) {
    [[NSFileManager defaultManager] createDirectoryAtPath:fix attributes:nil];
    CGImageRef small = makeImage (64, 48, 1, 0, 0), big = makeImage (3000, 2000, 0, 0, 1);
    writeImg (small, F (@"small.png"), CFSTR ("public.png"));
    writeImg (big, F (@"big.png"), CFSTR ("public.png"));
    writeImg (big, F (@"big.jpg"), CFSTR ("public.jpeg"));
    writeImg (small, F (@"scan.tiff"), CFSTR ("public.tiff"));
    writeImg (small, F (@"paint.bmp"), CFSTR ("com.microsoft.bmp"));
    writeImg (small, F (@"anim.gif"), CFSTR ("com.compuserve.gif"));
    CGImageRelease (small); CGImageRelease (big);
    makePDF (F (@"report.pdf"), [NSArray arrayWithObjects:@"Page one: blue banana", @"Page two", nil]);
    [@"# Notes\n\nThe secret word is periwinkle.\n" writeToFile:F (@"notes.md") atomically:YES encoding:NSUTF8StringEncoding error:nil];
    [@"a,b\n1,2\n" writeToFile:F (@"data.csv") atomically:YES encoding:NSUTF8StringEncoding error:nil];
    NSString *roman = [NSString stringWithUTF8String:"Caf\xc3\xa9 cr\xc3\xa8me \xe2\x80\x94 an old Mac file\n"];
    [[roman dataUsingEncoding:NSMacOSRomanStringEncoding] writeToFile:F (@"old.txt") atomically:YES];
    [[@"utf-16 text here\n" dataUsingEncoding:NSUnicodeStringEncoding] writeToFile:F (@"wide.txt") atomically:YES];
    writeAttributed (@"Rich text says hello.", F (@"letter.rtf"), NSRTFTextDocumentType);
    writeAttributed (@"Word 97 says hello.", F (@"memo.doc"), NSDocFormatTextDocumentType);
    writeAttributed (@"Word 2007 says hello.", F (@"memo.docx"), @"NSOfficeOpenXML");   /* 10.5+ */
    [@"<html><body><h1>Title</h1><p>HTML says hello.</p></body></html>" writeToFile:F (@"page.html") atomically:YES encoding:NSUTF8StringEncoding error:nil];
    unsigned char zip[] = { 'P', 'K', 3, 4, 20, 0, 0, 0, 0, 0 };
    [[NSData dataWithBytes:zip length:sizeof zip] writeToFile:F (@"stuff.zip") atomically:YES];
    unsigned char junk[256]; int i;
    for (i = 0; i < 256; i++) junk[i] = (unsigned char) ((i * 37) & 0xff);
    [[NSData dataWithBytes:junk length:sizeof junk] writeToFile:F (@"blob.bin") atomically:YES];
    NSMutableData *two = [NSMutableData dataWithLength:2 * 1024 * 1024];
    memset ([two mutableBytes], 'x', [two length]);
    [two writeToFile:F (@"two-mb.txt") atomically:YES];
    NSMutableData *four = [NSMutableData dataWithLength:4 * 1024 * 1024];
    memset ([four mutableBytes], 'y', [four length]);
    [four writeToFile:F (@"four-mb.txt") atomically:YES];
}

/* --- upload helper --- */
@interface URec : NSObject { @public NSDictionary *done; int progress; double lastSent, total; }
@end
@implementation URec
- (void)upload:(PCUpload *)u event:(NSString *)kind info:(NSDictionary *)info {
    if ([kind isEqual:@"progress"]) { progress++; lastSent = [[info objectForKey:@"sent"] doubleValue]; total = [[info objectForKey:@"total"] doubleValue]; }
    if ([kind isEqual:@"finished"]) done = [info retain];
}
@end

static URec *upload (NSDictionary *prep, PCAPI *a, BOOL cancelSoon) {
    URec *r = [[[URec alloc] init] autorelease];
    PCUpload *u = [[[PCUpload alloc] initWithAPI:a path:[prep objectForKey:@"path"] name:[prep objectForKey:@"name"]
                                            mime:[prep objectForKey:@"mime"] local:prep delegate:r] autorelease];
    [u setMaxRetries:3 retryBase:0.2];
    [u start];
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:30];
    BOOL c = NO;
    while (r->done == nil && [end timeIntervalSinceNow] > 0) {
        spin (0.02);
        if (cancelSoon && !c && r->progress > 0) { [u cancel]; c = YES; }
    }
    return r;
}

static NSDictionary *prep (NSString *name) {
    NSString *err = nil;
    NSDictionary *p = PCPrepareAttachment (F (name), tmp, &err);
    if (p == nil) printf ("     prep %s: %s\n", [name UTF8String], [err UTF8String]);
    return p;
}

static NSDictionary *uploaded (NSString *name) {
    NSDictionary *p = prep (name);
    return p != nil ? [upload (p, api, NO)->done objectForKey:@"record"] : nil;
}

@interface TRec : NSObject { @public NSDictionary *done; NSMutableArray *missing; }
@end
@implementation TRec
- (void)turn:(PCTurn *)t event:(NSString *)kind info:(NSDictionary *)info {
    if ([kind isEqual:@"fileMissing"]) { if (!missing) missing = [[NSMutableArray alloc] init]; [missing addObject:[info objectForKey:@"file_id"]]; }
    if ([kind isEqual:@"done"]) done = [info retain];
}
@end
static TRec *runTurn (PCConversation *c) {
    TRec *r = [[[TRec alloc] init] autorelease];
    PCTurn *t = [[[PCTurn alloc] initWithAPI:api conversation:c delegate:r] autorelease];
    [t setMaxTokens:4000];
    [t setStallSeconds:5 maxRetries:2 retryBase:0.2];
    [t start];
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:20];
    while (r->done == nil && [end timeIntervalSinceNow] > 0) spin (0.02);
    return r;
}
static NSDictionary *lastMessagesReq (void) {
    NSEnumerator *e = [reqlog () reverseObjectEnumerator];
    NSDictionary *q;
    while ((q = [e nextObject])) if ([[q objectForKey:@"path"] isEqual:@"/v1/messages"]) return q;
    return nil;
}

static void testClassify (void) {
    struct { NSString *file, *kind, *mime; } cases[] = {
        { @"small.png", @"image", @"image/png" }, { @"big.jpg", @"image", @"image/jpeg" }, { @"anim.gif", @"image", @"image/gif" },
        { @"report.pdf", @"document", @"application/pdf" }, { @"notes.md", @"document", @"text/plain" },
        { @"data.csv", @"document", @"text/plain" }, { @"scan.tiff", @"convert", @"image" }, { @"paint.bmp", @"convert", @"image" },
        { @"letter.rtf", @"convert", @"text" }, { @"memo.doc", @"convert", @"text" }, { @"memo.docx", @"convert", @"text" },
        { @"page.html", @"convert", @"text" }, { @"old.txt", @"convert", @"macroman-text" }, { @"wide.txt", @"convert", @"utf16-text" },
        { @"stuff.zip", @"unsupported", nil }, { @"blob.bin", @"unsupported", nil } };
    unsigned i;
    for (i = 0; i < sizeof cases / sizeof cases[0]; i++) {
        NSDictionary *c = PCClassifyFile (F (cases[i].file));
        CHECK ([[c objectForKey:@"kind"] isEqual:cases[i].kind] && (cases[i].mime == nil || [[c objectForKey:@"mime"] isEqual:cases[i].mime]),
               "classify: %s -> %s %s", [cases[i].file UTF8String], [[c objectForKey:@"kind"] UTF8String], [[c objectForKey:@"mime"] UTF8String] ?: "");
    }
    CHECK ([[PCClassifyFile (F (@"report.pdf")) objectForKey:@"pages"] intValue] == 2, "classify: PDF page count");
    CHECK ([[PCClassifyFile (F (@"stuff.zip")) objectForKey:@"reason"] length] > 0, "classify: unsupported says why");
    CHECK ([PCSafeFileName (@"a/b:c?.txt") isEqual:@"a_b_c_.txt"] && [PCSafeFileName (@"  ") isEqual:@"attachment"], "names: bad characters replaced, empty -> attachment");
    NSString *longName = [[@"" stringByPaddingToLength:300 withString:@"n" startingAtIndex:0] stringByAppendingString:@".pdf"];
    CHECK ([PCSafeFileName (longName) length] == 255 && [[PCSafeFileName (longName) pathExtension] isEqual:@"pdf"], "names: long name cut to 255, extension kept");
    [@"abc" writeToFile:F (@"abc.txt") atomically:YES encoding:NSUTF8StringEncoding error:nil];
    CHECK ([PCSHA256File (F (@"abc.txt")) isEqual:@"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"], "sha256 of \"abc\"");
}

static void testPrep (void) {
    NSDictionary *p = prep (@"small.png");
    CHECK ([[p objectForKey:@"path"] isEqual:F (@"small.png")] && [p objectForKey:@"converted"] == nil, "prep: small PNG sent as it is");
    int w, h;
    p = prep (@"big.png");
    imageSize ([p objectForKey:@"path"], &w, &h);
    CHECK ([[p objectForKey:@"mime"] isEqual:@"image/png"] && w == 2048 && h == 1365, "prep: 3000x2000 PNG scaled to %dx%d (%s)", w, h, [[p objectForKey:@"note"] UTF8String]);
    p = prep (@"big.jpg");
    imageSize ([p objectForKey:@"path"], &w, &h);
    CHECK ([[p objectForKey:@"mime"] isEqual:@"image/jpeg"] && w == 2048, "prep: big JPEG scaled, stays JPEG");
    p = prep (@"scan.tiff");
    imageSize ([p objectForKey:@"path"], &w, &h);
    CHECK ([[p objectForKey:@"mime"] isEqual:@"image/png"] && w == 64 && h == 48 && [[PCClassifyFile ([p objectForKey:@"path"]) objectForKey:@"mime"] isEqual:@"image/png"],
           "prep: TIFF -> PNG, same size");
    p = prep (@"paint.bmp");
    CHECK ([[p objectForKey:@"mime"] isEqual:@"image/png"] && [[p objectForKey:@"name"] isEqual:@"paint.png"], "prep: BMP -> PNG (%s)", [[p objectForKey:@"name"] UTF8String]);
    NSString *files[] = { @"letter.rtf", @"memo.doc", @"memo.docx", @"page.html" };
    NSString *want[] = { @"Rich text says hello.", @"Word 97 says hello.", @"Word 2007 says hello.", @"HTML says hello." };
    int i;
    for (i = 0; i < 4; i++) {
        p = prep (files[i]);
        NSString *t = p ? [NSString stringWithContentsOfFile:[p objectForKey:@"path"] encoding:NSUTF8StringEncoding error:nil] : nil;
        CHECK ([[p objectForKey:@"mime"] isEqual:@"text/plain"] && [t rangeOfString:want[i]].location != NSNotFound && [[[p objectForKey:@"name"] pathExtension] isEqual:@"txt"],
               "prep: %s -> plain text", [files[i] UTF8String]);
    }
    p = prep (@"old.txt");
    NSString *t = [NSString stringWithContentsOfFile:[p objectForKey:@"path"] encoding:NSUTF8StringEncoding error:nil];
    CHECK ([t isEqual:[NSString stringWithUTF8String:"Caf\xc3\xa9 cr\xc3\xa8me \xe2\x80\x94 an old Mac file\n"]], "prep: Mac Roman text -> UTF-8");
    p = prep (@"wide.txt");
    t = [NSString stringWithContentsOfFile:[p objectForKey:@"path"] encoding:NSUTF8StringEncoding error:nil];
    CHECK ([t isEqual:@"utf-16 text here\n"], "prep: UTF-16 text -> UTF-8");
    p = prep (@"report.pdf");
    CHECK ([[p objectForKey:@"pages"] intValue] == 2 && [[p objectForKey:@"tokens"] doubleValue] == 5000 && [[p objectForKey:@"sha256"] length] == 64,
           "prep: PDF as it is, pages + token estimate + sha256");
    NSString *err = nil;
    CHECK (PCPrepareAttachment (F (@"stuff.zip"), tmp, &err) == nil && [err length] > 0, "prep: zip refused with a reason");
}

static void testUpload (void) {
    ctl (@"POST", @"/_ctl/reset", nil);
    NSDictionary *p = prep (@"notes.md");
    URec *r = upload (p, api, NO);
    NSDictionary *rec = [r->done objectForKey:@"record"];
    CHECK ([[rec objectForKey:@"file_id"] hasPrefix:@"file_"] && [[rec objectForKey:@"mime"] isEqual:@"text/plain"] &&
           [[rec objectForKey:@"sha256"] isEqual:[p objectForKey:@"sha256"]] && [[rec objectForKey:@"kind"] isEqual:@"document"], "upload: text file -> record");
    NSDictionary *q = [reqlog () lastObject];
    CHECK ([[q objectForKey:@"part_type"] isEqual:@"text/plain"] && [[q objectForKey:@"filename"] isEqual:@"notes.md"] &&
           [[q objectForKey:@"headers"] objectForKey:@"anthropic-beta"] == [NSNull null] &&
           [[[q objectForKey:@"headers"] objectForKey:@"anthropic-version"] isEqual:@"2026-10-21"], "upload: multipart part type + name, no beta header");
    NSDictionary *sf = [serverFiles () lastObject];
    CHECK ([[sf objectForKey:@"data"] hasPrefix:@"# Notes"], "upload: the server got the bytes");
    r = upload (prep (@"two-mb.txt"), api, NO);
    CHECK ([r->done objectForKey:@"record"] != nil && r->progress >= 1 && r->lastSent == r->total && r->total >= 2 * 1024 * 1024,
           "upload: 2 MB with progress (%d updates, %.0f of %.0f)", r->progress, r->lastSent, r->total);
    script ([NSArray arrayWithObject:[NSDictionary dictionaryWithObjectsAndKeys:@"status", @"upload", [NSNumber numberWithInt:529], @"status", @"overloaded_error", @"type", nil]]);
    r = upload (prep (@"data.csv"), api, NO);
    CHECK ([r->done objectForKey:@"record"] != nil, "upload: 529 retried");
    r = upload (prep (@"four-mb.txt"), api, NO);
    CHECK ([[r->done objectForKey:@"error"] rangeOfString:@"file is too large"].location != NSNotFound && [[r->done objectForKey:@"httpStatus"] intValue] == 413,
           "upload: over the size limit -> 413 (%s)", [[r->done objectForKey:@"error"] UTF8String]);
    r = upload (prep (@"notes.md"), [PCAPI apiWithBaseURL:base key:@"bad"], NO);
    CHECK ([[r->done objectForKey:@"error"] rangeOfString:@"API key"].location != NSNotFound, "upload: bad key");
    script ([NSArray arrayWithObject:[NSDictionary dictionaryWithObject:@"slow" forKey:@"upload"]]);
    r = upload (prep (@"two-mb.txt"), api, YES);
    CHECK ([[r->done objectForKey:@"cancelled"] boolValue], "upload: cancel mid-upload");
    ctl (@"POST", @"/_ctl/reset", nil);   /* the slow one's script entry */
}

static void testStoreAndList (void) {
    NSString *sp = [dir stringByAppendingPathComponent:@"files.plist"];
    [[NSFileManager defaultManager] removeFileAtPath:sp handler:nil];   /* a fresh store each run */
    PCFileStore *st = [[[PCFileStore alloc] initWithPath:sp] autorelease];
    NSDictionary *a = uploaded (@"small.png"), *b = uploaded (@"report.pdf"), *c = uploaded (@"data.csv");
    [st addRecord:a]; [st addRecord:b]; [st addRecord:c];
    CHECK ([st save], "store: saved");
    PCFileStore *st2 = [[[PCFileStore alloc] initWithPath:sp] autorelease];
    CHECK ([[[st2 recordForSHA:[prep (@"small.png") objectForKey:@"sha256"]] objectForKey:@"file_id"] isEqual:[a objectForKey:@"file_id"]],
           "store: reloaded; same file found by SHA-256 (no second upload)");
    CHECK ([[[st2 recordForFileID:[b objectForKey:@"file_id"]] objectForKey:@"pages"] intValue] == 2, "store: record keeps PDF pages");
    NSString *err = nil;
    NSArray *all = PCFilesListAll (api, 2, &err);
    CHECK (err == nil && [all count] == [serverFiles () count] && [all count] >= 3, "list: all %u files across pages of 2", (unsigned) [all count]);
    ctl (@"POST", @"/_ctl/delete-file", [NSDictionary dictionaryWithObject:[c objectForKey:@"file_id"] forKey:@"id"]);   /* gone already */
    NSArray *bad = nil;
    NSArray *gone = [st2 deleteUnusedExcept:[NSSet setWithObject:[a objectForKey:@"file_id"]] api:api errors:&bad];
    CHECK ([gone count] == 2 && [bad count] == 0 && [[st2 records] count] == 1, "store: cleanup deleted 2 unused (one already gone = fine), kept the one in use");
    CHECK ([[PCFilesGet (api, [b objectForKey:@"file_id"]) objectForKey:@"status"] intValue] == 404 &&
           [[PCFilesGet (api, [a objectForKey:@"file_id"]) objectForKey:@"status"] intValue] == 200, "store: deleted on the server, the kept one still there");
}

static NSArray *types (NSArray *blocks) {
    NSMutableArray *t = [NSMutableArray array];
    NSEnumerator *e = [blocks objectEnumerator];
    NSDictionary *b;
    while ((b = [e nextObject])) [t addObject:[b objectForKey:@"type"]];
    return t;
}

static void testMessages (void) {
    NSDictionary *img = uploaded (@"small.png"), *pdf = uploaded (@"report.pdf"), *txt = uploaded (@"notes.md");
    PCConversation *c = [[[PCConversation alloc] init] autorelease];
    [c setPrefixMismatch:@"error"];
    [c appendUserContent:PCUserContent (@"What's in these?", [NSArray arrayWithObjects:img, pdf, txt, nil])];
    TRec *r = runTurn (c);
    CHECK ([r->done objectForKey:@"error"] == nil, "messages: image + PDF + text by file_id accepted (%s)", [[r->done objectForKey:@"error"] UTF8String] ?: "");
    NSArray *content = [[[[lastMessagesReq () objectForKey:@"body"] objectForKey:@"messages"] objectAtIndex:0] objectForKey:@"content"];
    CHECK ([[types (content) componentsJoinedByString:@","] isEqual:@"image,document,document,text"] &&
           [[[content objectAtIndex:1] objectForKey:@"title"] isEqual:@"report.pdf"] &&
           [[[[content objectAtIndex:0] objectForKey:@"source"] objectForKey:@"file_id"] isEqual:[img objectForKey:@"file_id"]],
           "messages: blocks image, document (titled), document, then the text");
    CHECK ([[[lastMessagesReq () objectForKey:@"body"] description] rangeOfString:@"base64"].location == NSNotFound, "messages: nothing sent inline (no base64)");
    [c appendUserText:@"and?"];
    r = runTurn (c);
    CHECK ([r->done objectForKey:@"error"] == nil, "messages: replay with attachments accepted");
    CHECK ([[c fileIDsInUse] isEqual:[NSSet setWithObjects:[img objectForKey:@"file_id"], [pdf objectForKey:@"file_id"], [txt objectForKey:@"file_id"], nil]],
           "messages: file ids in use");

    PCConversation *w = [[[PCConversation alloc] init] autorelease];
    NSMutableDictionary *wrong = [[img mutableCopy] autorelease];
    [wrong setObject:@"document" forKey:@"kind"];
    [w appendUserContent:PCUserContent (@"x", [NSArray arrayWithObject:wrong])];
    r = runTurn (w);
    CHECK ([[r->done objectForKey:@"error"] rangeOfString:@"Invalid file type"].location != NSNotFound, "messages: an image as a document is refused (the fake checks)");

    /* the API lost a file: strict mode can't go on (documents why the app uses drop_block) */
    ctl (@"POST", @"/_ctl/delete-file", [NSDictionary dictionaryWithObject:[pdf objectForKey:@"file_id"] forKey:@"id"]);
    PCConversation *strict = [PCConversation conversationWithPlist:[c plist]];
    [strict appendUserText:@"strict"];
    r = runTurn (strict);
    CHECK ([[r->done objectForKey:@"error"] rangeOfString:@"different conversation"].location != NSNotFound && [r->missing count] == 1,
           "missing: with prefix check 'error' the note breaks the thinking binding (as the real API would)");
    [c setPrefixMismatch:@"drop_block"];
    [c appendUserText:@"after the PDF was deleted"];
    r = runTurn (c);
    CHECK ([r->done objectForKey:@"error"] == nil && [r->missing isEqual:[NSArray arrayWithObject:[pdf objectForKey:@"file_id"]]] &&
           [[r->done objectForKey:@"missingFiles"] count] == 1, "missing: deleted attachment replaced by a note, turn goes on (drop_block)");
    NSArray *m0 = [[[[lastMessagesReq () objectForKey:@"body"] objectForKey:@"messages"] objectAtIndex:0] objectForKey:@"content"];
    CHECK ([[[m0 objectAtIndex:1] objectForKey:@"text"] hasPrefix:@"[The user attached report.pdf here. It has since been deleted"], "missing: note names the file and says it was there");
    PCConversation *reloaded = [PCConversation conversationWithPlist:[c plist]];
    CHECK ([[reloaded missingFiles] containsObject:[pdf objectForKey:@"file_id"]] &&
           [[reloaded requestBodyWithMaxTokens:10] isEqual:[c requestBodyWithMaxTokens:10]], "missing: remembered across save/load");
}

static void testProjects (void) {
    NSDictionary *a = uploaded (@"notes.md"), *b = uploaded (@"small.png"), *c3 = uploaded (@"data.csv");
    PCProject *p = [[[PCProject alloc] initWithName:@"Garden"] autorelease];
    [p setInstructions:@"You help plan a garden."];
    [p addFile:a]; [p addFile:b]; [p addFile:a];
    CHECK ([[p files] count] == 2 && [p estimatedTokens] > 1600, "project: files (same one once), token estimate");
    PCConversation *c = [p newConversationWithGlobalInstructions:@"Be brief."];
    CHECK ([[c system] isEqual:@"Be brief.\n\nYou help plan a garden."] && [[[c extra] objectForKey:@"project"] isEqual:[p ident]], "project: system = global + project instructions");
    PCConversation *saved = [PCConversation conversationWithPlist:[c plist]];
    CHECK ([[saved preambleFiles] count] == 2, "project: unsent conversation keeps its project files across save/load");
    [c setPrefixMismatch:@"error"];
    [c appendUserText:@"What should I plant?"];
    TRec *r = runTurn (c);
    NSArray *content = [[[[lastMessagesReq () objectForKey:@"body"] objectForKey:@"messages"] objectAtIndex:0] objectForKey:@"content"];
    CHECK ([r->done objectForKey:@"error"] == nil && [[types (content) componentsJoinedByString:@","] isEqual:@"document,image,text"],
           "project: files placed before the first message's text");
    NSData *before = [c requestBodyWithMaxTokens:10];
    [p addFile:c3];
    [p setInstructions:@"Changed."];
    CHECK ([[c requestBodyWithMaxTokens:10] isEqual:before], "project: changing the project doesn't touch a started conversation");
    [c appendUserText:@"More?"];
    r = runTurn (c);
    NSArray *ms = [[lastMessagesReq () objectForKey:@"body"] objectForKey:@"messages"];
    CHECK ([r->done objectForKey:@"error"] == nil && [[types ([[ms lastObject] objectForKey:@"content"]) componentsJoinedByString:@","] isEqual:@"text"],
           "project: later messages carry no files");
    PCProject *p2 = [PCProject projectWithPlist:[p plist]];
    CHECK ([[p2 ident] isEqual:[p ident]] && [[p2 files] count] == 3 && [[p2 instructions] isEqual:@"Changed."], "project: plist round trip");
    PCConversation *c2 = [p2 newConversationWithGlobalInstructions:@""];
    [c2 appendUserText:@"hi"];
    CHECK ([[[[c2 messages] objectAtIndex:0] content] count] == 4 && [[c2 system] isEqual:@"Changed."], "project: a new conversation gets the current files + instructions");
}

int main (int argc, char **argv) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    if (argc < 4) { fprintf (stderr, "usage: filestest python fake-anthropic.py scratchdir\n"); return 2; }
    ppctls_global_init ();
    dir = [[NSString stringWithUTF8String:argv[3]] retain];
    fix = [[dir stringByAppendingPathComponent:@"fixtures"] retain];
    tmp = [[dir stringByAppendingPathComponent:@"prepared"] retain];
    [[NSFileManager defaultManager] removeFileAtPath:fix handler:nil];
    [[NSFileManager defaultManager] removeFileAtPath:tmp handler:nil];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir attributes:nil];
    makeFixtures ();
    NSString *portFile = [dir stringByAppendingPathComponent:@"port"];
    unlink ([portFile fileSystemRepresentation]);
    NSTask *fake = [[NSTask alloc] init];
    [fake setLaunchPath:[NSString stringWithUTF8String:argv[1]]];
    [fake setArguments:[NSArray arrayWithObjects:[NSString stringWithUTF8String:argv[2]], portFile, @"--key", @"sk-test-key",
                        @"--max-file", @"3000000", nil]];
    [fake launch];
    NSString *port = nil;
    int i;
    for (i = 0; i < 100 && port == nil; i++) { usleep (100000); port = [NSString stringWithContentsOfFile:portFile]; }
    if (port == nil) { fprintf (stderr, "fake API didn't start\n"); [fake terminate]; return 1; }
    base = [[NSString alloc] initWithFormat:@"http://127.0.0.1:%@", port];
    api = [[PCAPI apiWithBaseURL:base key:@"sk-test-key"] retain];
    printf ("[%s] fake API at %s\n", PPC_SLICE, [base UTF8String]);
    testClassify ();
    testPrep ();
    testUpload ();
    testStoreAndList ();
    testMessages ();
    testProjects ();
    ctl (@"POST", @"/_ctl/quit", nil);
    [fake waitUntilExit];
    printf ("%d checks, %d failed\n", checks, failures);
    [pool release];
    return failures > 0;
}
