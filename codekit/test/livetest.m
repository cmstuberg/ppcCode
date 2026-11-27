/* livetest: the engine against the real Claude API, on claude-haiku-5-5 only.
 *
 *   livetest <keyfile>
 *
 * Three short turns at effort "low" (well under a cent in all), plus two free
 * calls. prefix_mismatch_behavior "error": the real preserved-thinking check
 * must accept our replayed history. The key is read from the file and only ever
 * sent in the x-api-key header. */
#import <Foundation/Foundation.h>
#import "PCJSON.h"
#import "PCModels.h"
#import "PCConversation.h"
#import "PCTurn.h"
#import "PCFiles.h"
#include <ApplicationServices/ApplicationServices.h>
#include <unistd.h>
#include "ppctls.h"
#include <stdarg.h>

static int failures = 0, checks = 0;
static void CHECK (BOOL cond, const char *fmt, ...) {
    va_list ap;
    checks++;
    if (cond) printf ("ok   "); else { printf ("FAIL "); failures++; }
    va_start (ap, fmt); vprintf (fmt, ap); va_end (ap);
    printf ("\n"); fflush (stdout);
}

@interface LRec : NSObject { @public NSDictionary *done; NSMutableString *text; int retries; }
@end
@implementation LRec
- (id)init { if ((self = [super init])) text = [[NSMutableString alloc] init]; return self; }
- (void)turn:(PCTurn *)t event:(NSString *)kind info:(NSDictionary *)info {
    if ([kind isEqualToString:@"fileMissing"]) printf ("     file missing: %s (replaced by a note)\n", [[info objectForKey:@"file_id"] UTF8String]);
    if ([kind isEqualToString:@"delta"] && [[info objectForKey:@"kind"] isEqual:@"text"]) [text appendString:[info objectForKey:@"text"]];
    if ([kind isEqualToString:@"retrying"]) { retries++; printf ("     retrying: %s\n", [[info objectForKey:@"reason"] UTF8String]); }
    if ([kind isEqualToString:@"done"]) done = [info retain];
}
@end

static size_t sink (char *p, size_t s, size_t n, void *ctx) { [(NSMutableData *) ctx appendBytes:p length:s * n]; return s * n; }

static long getModel (PCAPI *api, NSString *ident, NSDictionary **out) {
    NSMutableData *d = [NSMutableData data];
    CURL *h = curl_easy_init ();
    struct curl_slist *hd = [api setupCurl:h betas:nil];
    curl_easy_setopt (h, CURLOPT_HTTPHEADER, hd);
    curl_easy_setopt (h, CURLOPT_URL, [[api urlForPath:[@"/v1/models/" stringByAppendingString:ident]] UTF8String]);
    curl_easy_setopt (h, CURLOPT_WRITEFUNCTION, sink);
    curl_easy_setopt (h, CURLOPT_WRITEDATA, d);
    curl_easy_setopt (h, CURLOPT_TIMEOUT, 30L);
    long code = 0;
    if (curl_easy_perform (h) == CURLE_OK) curl_easy_getinfo (h, CURLINFO_RESPONSE_CODE, &code);
    curl_slist_free_all (hd);
    curl_easy_cleanup (h);
    if (out) *out = PCObjectFromJSONString ([[[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] autorelease]);
    return code;
}

@interface LTurnFiles : NSObject { @public NSMutableArray *missing; }
@end
@implementation LTurnFiles
@end

static LRec *turn (PCAPI *api, PCConversation *c) {
    LRec *r = [[[LRec alloc] init] autorelease];
    PCTurn *t = [[[PCTurn alloc] initWithAPI:api conversation:c delegate:r] autorelease];
    [t setMaxTokens:2000];
    [t start];
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:120];
    while (r->done == nil && [end timeIntervalSinceNow] > 0)
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    return r;
}

int main (int argc, char **argv) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    if (argc < 2) { fprintf (stderr, "usage: livetest keyfile\n"); return 2; }
    ppctls_global_init ();
    NSString *key = [[NSString stringWithContentsOfFile:[NSString stringWithUTF8String:argv[1]]]
                     stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([key length] == 0) { fprintf (stderr, "no key in %s\n", argv[1]); return 2; }
    PCAPI *api = [PCAPI apiWithBaseURL:PC_API_BASE key:key];
    printf ("[%s] %s\n", PPC_SLICE, ppctls_version ());

    NSDictionary *info = nil;
    long code = getModel (api, @"claude-haiku-5-5", &info);
    CHECK (code == 200 && [[info objectForKey:@"id"] isEqual:@"claude-haiku-5-5"], "models: haiku 5.5 info (HTTP %ld, free)", code);

    PCConversation *c = [[[PCConversation alloc] init] autorelease];
    [c setModel:@"claude-haiku-5-5"];
    [c setEffort:@"high"];   /* so it thinks: the replay of a signed thinking block is the point */
    [c setShowThinking:YES];
    [c setPrefixMismatch:@"error"];
    [c setInstructions:@"Answer in one short line."];
    [c appendUserText:@"What is 37 * 43 - 19? Work it out, then reply with just the number."];
    LRec *r = turn (api, c);
    PCMessage *m = [r->done objectForKey:@"message"];
    double total = [[r->done objectForKey:@"cost"] doubleValue];
    CHECK ([r->done objectForKey:@"error"] == nil && [[r->done objectForKey:@"stopReason"] isEqual:@"end_turn"], "turn 1: end_turn (%s)",
           [[r->done objectForKey:@"error"] UTF8String] ?: "");
    CHECK ([r->text rangeOfString:@"1572"].location != NSNotFound, "turn 1: streamed reply is 1572 (%s)", [r->text UTF8String]);
    NSDictionary *usage = [[m meta] objectForKey:@"usage"];
    CHECK ([[usage objectForKey:@"input_tokens"] intValue] > 0 && [[usage objectForKey:@"output_tokens"] intValue] > 0, "turn 1: usage (%s in, %s out)",
           [[[usage objectForKey:@"input_tokens"] description] UTF8String], [[[usage objectForKey:@"output_tokens"] description] UTF8String]);
    NSArray *tr = [[m meta] objectForKey:@"inputTransformations"];
    CHECK (tr != nil && [tr count] == 0, "turn 1: input_transformations present and empty (beta header honoured)");
    NSEnumerator *e = [[m content] objectEnumerator];
    NSDictionary *b;
    NSMutableArray *ty = [NSMutableArray array];
    while ((b = [e nextObject])) [ty addObject:[b objectForKey:@"type"]];
    printf ("     blocks: %s\n", [[ty componentsJoinedByString:@","] UTF8String]);
    CHECK ([ty containsObject:@"thinking"] && [[m replayJSON] rangeOfString:@"\"signature\""].location != NSNotFound,
           "turn 1: a signed thinking block to replay");
    [c setEffort:@"low"];   /* outside system/tools/messages: doesn't touch the binding */

    [c appendUserText:@"Now reply with just the word: ping"];
    r = turn (api, c);
    m = [r->done objectForKey:@"message"];
    total += [[r->done objectForKey:@"cost"] doubleValue];
    CHECK ([r->done objectForKey:@"error"] == nil && [[r->text lowercaseString] rangeOfString:@"ping"].location != NSNotFound,
           "turn 2: replayed history accepted by the real API (%s)", [r->done objectForKey:@"error"] ? [[r->done objectForKey:@"error"] UTF8String] : [r->text UTF8String]);
    CHECK ([[[m meta] objectForKey:@"inputTransformations"] count] == 0, "turn 2: no thinking block dropped (append-only history intact)");

    [c setInstructions:@"Answer in one short line, in UPPERCASE letters only."];
    [c appendUserText:@"Reply with the word: done"];
    r = turn (api, c);
    m = [r->done objectForKey:@"message"];
    total += [[r->done objectForKey:@"cost"] doubleValue];
    CHECK ([r->done objectForKey:@"error"] == nil && [[[m meta] objectForKey:@"inputTransformations"] count] == 0,
           "turn 3: mid-conversation system message accepted, nothing dropped (%s)", [r->done objectForKey:@"error"] ? [[r->done objectForKey:@"error"] UTF8String] : [r->text UTF8String]);
    CHECK ([r->text rangeOfString:@"DONE"].location != NSNotFound, "turn 3: new instructions followed (%s)", [r->text UTF8String]);

    /* --- Files API --- */
    NSString *dir = [NSString stringWithFormat:@"/tmp/ppccode-live-%d", getpid ()];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir attributes:nil];
    NSString *txtPath = [dir stringByAppendingPathComponent:@"secret.txt"], *pngPath = [dir stringByAppendingPathComponent:@"swatch.png"],
             *pdfPath = [dir stringByAppendingPathComponent:@"codes.pdf"];
    [@"The secret word is periwinkle.\n" writeToFile:txtPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
    {   /* a solid red square */
        CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB ();
        CGContextRef g = CGBitmapContextCreate (NULL, 96, 96, 8, 96 * 4, cs, kCGImageAlphaPremultipliedLast);
        CGContextSetRGBFillColor (g, 0.9, 0, 0, 1);
        CGContextFillRect (g, CGRectMake (0, 0, 96, 96));
        CGImageRef img = CGBitmapContextCreateImage (g);
        CFURLRef u = CFURLCreateFromFileSystemRepresentation (NULL, (const UInt8 *) [pngPath fileSystemRepresentation], strlen ([pngPath fileSystemRepresentation]), false);
        CGImageDestinationRef d = CGImageDestinationCreateWithURL (u, CFSTR ("public.png"), 1, NULL);
        CGImageDestinationAddImage (d, img, NULL);
        CGImageDestinationFinalize (d);
        CFRelease (d); CFRelease (u); CGImageRelease (img); CGContextRelease (g); CGColorSpaceRelease (cs);
    }
    {   /* a one-page PDF */
        CFURLRef u = CFURLCreateFromFileSystemRepresentation (NULL, (const UInt8 *) [pdfPath fileSystemRepresentation], strlen ([pdfPath fileSystemRepresentation]), false);
        CGRect box = CGRectMake (0, 0, 612, 792);
        CGContextRef g = CGPDFContextCreateWithURL (u, &box, NULL);
        CGContextBeginPage (g, &box);
        CGContextSelectFont (g, "Helvetica", 32, kCGEncodingMacRoman);
        CGContextSetRGBFillColor (g, 0, 0, 0, 1);
        CGContextShowTextAtPoint (g, 72, 600, "The door code is ZEBRA-42.", 26);
        CGContextEndPage (g);
        CGContextRelease (g); CFRelease (u);
    }
    NSString *paths[] = { txtPath, pngPath, pdfPath }, *mimes[] = { @"text/plain", @"image/png", @"application/pdf" };
    NSMutableArray *recs = [NSMutableArray array];
    int k;
    for (k = 0; k < 3; k++) {
        NSDictionary *res = PCFilesUpload (api, paths[k], [paths[k] lastPathComponent], mimes[k], NULL);
        NSDictionary *j = [res objectForKey:@"json"];
        CHECK ([res objectForKey:@"error"] == nil && [[j objectForKey:@"id"] hasPrefix:@"file_"] && [[j objectForKey:@"mime_type"] isEqual:mimes[k]] &&
               [j objectForKey:@"expires_at"] != nil, "files: uploaded %s (%s, %s bytes, expires_at present)", [[paths[k] lastPathComponent] UTF8String],
               [[j objectForKey:@"mime_type"] UTF8String] ?: "?", [[[j objectForKey:@"size_bytes"] description] UTF8String]);
        if ([j objectForKey:@"id"] == nil) { printf ("     %s\n", [[res objectForKey:@"error"] UTF8String]); continue; }
        [recs addObject:[NSDictionary dictionaryWithObjectsAndKeys:[j objectForKey:@"id"], @"file_id", [paths[k] lastPathComponent], @"name",
                         k == 1 ? @"image" : @"document", @"kind", nil]];
    }
    NSString *lerr = nil;
    NSArray *listed = PCFilesListAll (api, 2, &lerr);
    NSMutableSet *ids = [NSMutableSet set];
    NSEnumerator *le = [listed objectEnumerator];
    NSDictionary *lf;
    while ((lf = [le nextObject])) [ids addObject:[lf objectForKey:@"id"]];
    CHECK (lerr == nil && [ids containsObject:[[recs lastObject] objectForKey:@"file_id"]], "files: list (pages of 2, next_page) finds them (%u files)", (unsigned) [listed count]);
    if ([recs count] == 3) {
        PCConversation *fc = [[[PCConversation alloc] init] autorelease];
        [fc setModel:@"claude-haiku-5-5"];
        [fc setEffort:@"low"];
        [fc setPrefixMismatch:@"drop_block"];   /* as the app: needed for the missing-file note */
        [fc appendUserContent:PCUserContent (@"From the attachments: what is the secret word, what is the door code, and what colour is the image? Reply exactly as: word, code, colour", recs)];
        r = turn (api, fc);
        total += [[r->done objectForKey:@"cost"] doubleValue];
        NSString *low = [r->text lowercaseString];
        CHECK ([r->done objectForKey:@"error"] == nil && [low rangeOfString:@"periwinkle"].location != NSNotFound &&
               [low rangeOfString:@"zebra-42"].location != NSNotFound && [low rangeOfString:@"red"].location != NSNotFound,
               "files: text + PDF + image read by file_id (%s)", [r->done objectForKey:@"error"] ? [[r->done objectForKey:@"error"] UTF8String] : [r->text UTF8String]);
        /* delete one, then use the conversation again */
        NSString *gone = [[recs objectAtIndex:2] objectForKey:@"file_id"];
        NSDictionary *del = PCFilesDelete (api, gone);
        CHECK ([del objectForKey:@"error"] == nil, "files: delete -> HTTP %d %s", [[del objectForKey:@"status"] intValue],
               [[[[NSString alloc] initWithData:[del objectForKey:@"data"] encoding:NSUTF8StringEncoding] autorelease] UTF8String]);
        int tries;
        long st = 0;
        for (tries = 0; tries < 20 && st != 404; tries++) { st = [[PCFilesGet (api, gone) objectForKey:@"status"] longValue]; if (st != 404) sleep (1); }
        CHECK (st == 404, "files: deleted file's metadata -> 404 (after %d s)", tries);
        [fc appendUserText:@"Thanks. What was the secret word again?"];
        r = turn (api, fc);
        total += [[r->done objectForKey:@"cost"] doubleValue];
        CHECK ([r->done objectForKey:@"error"] == nil && [[r->text lowercaseString] rangeOfString:@"periwinkle"].location != NSNotFound,
               "files: conversation goes on after a file was deleted (%s; missing: %u)", [r->done objectForKey:@"error"] ? [[r->done objectForKey:@"error"] UTF8String] : [r->text UTF8String],
               (unsigned) [[r->done objectForKey:@"missingFiles"] count]);
        for (k = 0; k < 2; k++) PCFilesDelete (api, [[recs objectAtIndex:k] objectForKey:@"file_id"]);
    }
    [[NSFileManager defaultManager] removeFileAtPath:dir handler:nil];

    PCAPI *bad = [PCAPI apiWithBaseURL:PC_API_BASE key:@"sk-ant-not-a-real-key"];
    CHECK (getModel (bad, @"claude-haiku-5-5", NULL) == 401, "bad key: 401 (free)");
    printf ("     cost of this run (list prices): %s\n", [PCFormatCost (total) UTF8String]);
    printf ("%d checks, %d failed\n", checks, failures);
    [pool release];
    return failures > 0;
}
