#import "PCFiles.h"
#import "PCJSON.h"
#include <openssl/evp.h>
#include <ApplicationServices/ApplicationServices.h>

static NSDictionary *kindInfo (NSString *kind, NSString *mime, NSString *reason) {
    NSMutableDictionary *d = [NSMutableDictionary dictionaryWithObject:kind forKey:@"kind"];
    if (mime != nil) [d setObject:mime forKey:@"mime"];
    if (reason != nil) [d setObject:reason forKey:@"reason"];
    return d;
}

static BOOL looksLikeText (NSData *d) {
    const unsigned char *p = [d bytes];
    size_t n = [d length], i = 0;
    if (n == 0) return YES;
    if (n >= 3 && p[0] == 0xEF && p[1] == 0xBB && p[2] == 0xBF) i = 3;   /* UTF-8 BOM */
    while (i < n) {
        unsigned char c = p[i];
        if (c == 0) return NO;
        if (c < 0x80) { if (c < 0x09 || (c > 0x0D && c < 0x20 && c != 0x1B)) return NO; i++; continue; }
        size_t need = c >= 0xF0 ? 3 : c >= 0xE0 ? 2 : c >= 0xC2 ? 1 : 99;
        if (need == 99) return NO;
        if (i + need >= n) return YES;   /* cut off at the sample's end: fine */
        size_t k;
        for (k = 1; k <= need; k++) if ((p[i + k] & 0xC0) != 0x80) return NO;
        i += need + 1;
    }
    return YES;
}

/* Not UTF-8, but no NULs or odd control characters: old MacRoman / Latin-1 text. */
static BOOL looksLikeLegacyText (NSData *d) {
    const unsigned char *p = [d bytes];
    size_t n = [d length], i, high = 0;
    for (i = 0; i < n; i++) {
        unsigned char c = p[i];
        if (c == 0 || (c < 0x20 && c != '\t' && c != '\n' && c != '\r' && c != '\f')) return NO;
        if (c >= 0x80) high++;
    }
    return n > 0 && high * 4 < n;   /* mostly ASCII */
}

NSDictionary *PCClassifyFile (NSString *path) {
    NSDictionary *attrs = [[NSFileManager defaultManager] fileAttributesAtPath:path traverseLink:YES];
    if (attrs == nil) return kindInfo (@"unsupported", nil, @"The file can't be read.");
    if (![[attrs fileType] isEqualToString:NSFileTypeRegular]) return kindInfo (@"unsupported", nil, @"That isn't a file.");
    unsigned long long size = [attrs fileSize];
    NSFileHandle *fh = [NSFileHandle fileHandleForReadingAtPath:path];
    NSData *head = [fh readDataOfLength:8192];
    [fh closeFile];
    if (head == nil) return kindInfo (@"unsupported", nil, @"The file can't be read.");
    const unsigned char *p = [head bytes];
    size_t n = [head length];
    NSString *ext = [[path pathExtension] lowercaseString];
    NSMutableDictionary *r;
#define MAGIC(off, s) (n >= (off) + sizeof (s) - 1 && memcmp (p + (off), s, sizeof (s) - 1) == 0)
    if (MAGIC (0, "\x89PNG\r\n\x1a\n")) r = (id) kindInfo (@"image", @"image/png", nil);
    else if (MAGIC (0, "\xff\xd8\xff")) r = (id) kindInfo (@"image", @"image/jpeg", nil);
    else if (MAGIC (0, "GIF87a") || MAGIC (0, "GIF89a")) r = (id) kindInfo (@"image", @"image/gif", nil);
    else if (MAGIC (0, "RIFF") && MAGIC (8, "WEBP")) r = (id) kindInfo (@"image", @"image/webp", nil);
    else if (MAGIC (0, "%PDF-")) r = (id) kindInfo (@"document", @"application/pdf", nil);
    else if (MAGIC (0, "MM\0*") || MAGIC (0, "II*\0") || MAGIC (0, "BM") || MAGIC (0, "\0\0\0\x0cjP") ||
             [ext isEqual:@"pict"] || [ext isEqual:@"pct"] || [ext isEqual:@"psd"] || [ext isEqual:@"tga"] ||
             [ext isEqual:@"jp2"] || [ext isEqual:@"ico"] || [ext isEqual:@"icns"])
        r = (id) kindInfo (@"convert", @"image", nil);
    else if ([ext isEqual:@"rtf"] || [ext isEqual:@"rtfd"] || [ext isEqual:@"doc"] || [ext isEqual:@"docx"] ||
             [ext isEqual:@"odt"] || [ext isEqual:@"html"] || [ext isEqual:@"htm"] || [ext isEqual:@"webarchive"] ||
             [ext isEqual:@"wordml"])
        r = (id) kindInfo (@"convert", @"text", nil);
    else if (MAGIC (0, "PK\x03\x04") || MAGIC (0, "\xd0\xcf\x11\xe0"))
        r = (id) kindInfo (@"unsupported", nil, @"This kind of file (an archive or Office file) can't be sent. Save it as PDF or text first.");
    else if (looksLikeText (head)) r = (id) kindInfo (@"document", @"text/plain", nil);
    else if (MAGIC (0, "\xff\xfe") || MAGIC (0, "\xfe\xff")) r = (id) kindInfo (@"convert", @"utf16-text", nil);
    else if (looksLikeLegacyText (head)) r = (id) kindInfo (@"convert", @"macroman-text", nil);
    else r = (id) kindInfo (@"unsupported", nil, @"Only images, PDFs and text files can be sent (RTF and Word files are converted to text).");
    r = [[r mutableCopy] autorelease];
    [r setObject:[NSNumber numberWithUnsignedLongLong:size] forKey:@"size"];
    [r setObject:[path lastPathComponent] forKey:@"name"];
    if (size > PC_MAX_FILE_BYTES && ![[r objectForKey:@"kind"] isEqual:@"unsupported"]) {
        [r setObject:@"unsupported" forKey:@"kind"];
        [r setObject:@"The file is bigger than the 500 MB the Files API takes." forKey:@"reason"];
    }
    if ([[r objectForKey:@"mime"] isEqual:@"application/pdf"]) {
        CFURLRef u = CFURLCreateFromFileSystemRepresentation (NULL, (const UInt8 *) [path fileSystemRepresentation],
                                                             strlen ([path fileSystemRepresentation]), false);
        CGPDFDocumentRef doc = u != NULL ? CGPDFDocumentCreateWithURL (u) : NULL;
        if (doc != NULL) {
            [r setObject:[NSNumber numberWithInt:(int) CGPDFDocumentGetNumberOfPages (doc)] forKey:@"pages"];
            CGPDFDocumentRelease (doc);
        }
        if (u != NULL) CFRelease (u);
    }
    return r;
}

NSString *PCSafeFileName (NSString *name) {
    NSMutableString *s = [NSMutableString string];
    unsigned i, n = [name length];
    for (i = 0; i < n; i++) {
        unichar c = [name characterAtIndex:i];
        if (c < 32 || c == 127 || c == '<' || c == '>' || c == ':' || c == '"' || c == '|' || c == '?' ||
            c == '*' || c == '\\' || c == '/')
            [s appendString:@"_"];
        else
            [s appendString:[NSString stringWithCharacters:&c length:1]];
    }
    NSString *t = [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    if ([t length] == 0) t = @"attachment";
    if ([t length] > 255) {   /* keep the extension */
        NSString *ext = [t pathExtension];
        unsigned keep = 255 - ([ext length] > 0 && [ext length] < 20 ? [ext length] + 1 : 0);
        NSRange r = [t rangeOfComposedCharacterSequenceAtIndex:keep - 1];
        t = [t substringToIndex:NSMaxRange (r) <= keep ? NSMaxRange (r) : r.location];
        if ([ext length] > 0 && [ext length] < 20) t = [t stringByAppendingFormat:@".%@", ext];
    }
    return t;
}

NSString *PCSHA256File (NSString *path) {
    FILE *f = fopen ([path fileSystemRepresentation], "rb");
    if (f == NULL) return nil;
    EVP_MD_CTX *ctx = EVP_MD_CTX_new ();
    EVP_DigestInit_ex (ctx, EVP_sha256 (), NULL);
    unsigned char buf[65536];
    size_t n;
    while ((n = fread (buf, 1, sizeof buf, f)) > 0) EVP_DigestUpdate (ctx, buf, n);
    BOOL bad = ferror (f) != 0;
    fclose (f);
    unsigned char md[32];
    unsigned int len = 0;
    EVP_DigestFinal_ex (ctx, md, &len);
    EVP_MD_CTX_free (ctx);
    if (bad) return nil;
    NSMutableString *s = [NSMutableString stringWithCapacity:64];
    unsigned i;
    for (i = 0; i < len; i++) [s appendFormat:@"%02x", md[i]];
    return s;
}

double PCEstimateTokens (NSDictionary *r) {
    NSString *mime = [r objectForKey:@"mime"];
    double size = [[r objectForKey:@"size"] doubleValue];
    if ([mime isEqual:@"text/plain"]) return size / 3.5;
    if ([mime isEqual:@"application/pdf"]) {
        int pages = [[r objectForKey:@"pages"] intValue];
        return (pages > 0 ? pages : MAX (1, size / 100000)) * 2500;   /* text + page image */
    }
    if ([mime hasPrefix:@"image/"]) return 1600;
    return 0;
}

/* --- Files API --- */

NSDictionary *PCFilesUpload (PCAPI *api, NSString *path, NSString *name, NSString *mime, PCHTTPOptions *opt) {
    return PCHTTPUpload (api, @"/v1/files", path, PCSafeFileName (name), mime, nil, opt);
}

NSArray *PCFilesListAll (PCAPI *api, int pageSize, NSString **error) {
    NSMutableArray *all = [NSMutableArray array];
    NSString *page = nil;
    int guard;
    for (guard = 0; guard < 10000; guard++) {
        NSString *q = [NSString stringWithFormat:@"/v1/files?limit=%d", pageSize > 0 ? pageSize : 1000];
        if (page != nil) {
            NSString *esc = [(NSString *) CFURLCreateStringByAddingPercentEscapes (NULL, (CFStringRef) page, NULL,
                              CFSTR ("!*'();:@&=+$,/?%#[]"), kCFStringEncodingUTF8) autorelease];
            q = [q stringByAppendingFormat:@"&page=%@", esc];
        }
        NSDictionary *r = PCHTTPRequest (api, @"GET", q, nil, nil, NULL);
        if ([r objectForKey:@"error"] != nil) { if (error) *error = [r objectForKey:@"error"]; return nil; }
        NSDictionary *j = [r objectForKey:@"json"];
        NSArray *data = [j isKindOfClass:[NSDictionary class]] ? [j objectForKey:@"data"] : nil;
        if ([data isKindOfClass:[NSArray class]]) [all addObjectsFromArray:data];
        id next = [j objectForKey:@"next_page"];
        if (![next isKindOfClass:[NSString class]] || [next length] == 0) break;
        page = next;
    }
    return all;
}

NSDictionary *PCFilesGet (PCAPI *api, NSString *fid) {
    return PCHTTPRequest (api, @"GET", [@"/v1/files/" stringByAppendingString:fid], nil, nil, NULL);
}

NSDictionary *PCFilesDelete (PCAPI *api, NSString *fid) {
    return PCHTTPRequest (api, @"DELETE", [@"/v1/files/" stringByAppendingString:fid], nil, nil, NULL);
}

/* --- PCUpload --- */

@implementation PCUpload

- (id)initWithAPI:(PCAPI *)a path:(NSString *)p name:(NSString *)n mime:(NSString *)m
            local:(NSDictionary *)extra delegate:(id)d {
    if ((self = [super init])) {
        api = [a retain]; path = [p copy]; name = [n copy]; mime = [m copy];
        local = [extra copy]; delegate = d;
        maxRetries = 3; retryBase = 2;
    }
    return self;
}

- (void)dealloc { [api release]; [path release]; [name release]; [mime release]; [local release]; [super dealloc]; }
- (void)setMaxRetries:(int)n retryBase:(double)b { maxRetries = n; retryBase = b; }
- (void)cancel { cancelFlag = 1; }

- (void)start {
    [self retain];
    [NSThread detachNewThreadSelector:@selector(run:) toTarget:self withObject:nil];
}

- (void)deliver:(NSArray *)a {
    NSString *kind = [a objectAtIndex:0];
    if ([delegate respondsToSelector:@selector(upload:event:info:)]) [delegate upload:self event:kind info:[a objectAtIndex:1]];
    if ([kind isEqualToString:@"finished"]) { delegate = nil; [self release]; }
}

static void progressFn (void *ctx, double sent, double total) {
    PCUpload *u = ctx;
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    [u performSelectorOnMainThread:@selector(deliver:) withObject:[NSArray arrayWithObjects:@"progress",
        [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithDouble:sent], @"sent",
         [NSNumber numberWithDouble:total], @"total", nil], nil] waitUntilDone:NO];
    [pool release];
}

- (void)run:(id)unused {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    PCHTTPOptions opt = { &cancelFlag, progressFn, self, maxRetries > 0 ? maxRetries : -1, retryBase };
    NSDictionary *r = PCFilesUpload (api, path, name, mime, &opt);
    NSMutableDictionary *info = [NSMutableDictionary dictionary];
    NSDictionary *j = [r objectForKey:@"json"];
    if ([r objectForKey:@"error"] == nil && [[j objectForKey:@"id"] isKindOfClass:[NSString class]]) {
        NSMutableDictionary *rec = [NSMutableDictionary dictionaryWithDictionary:local != nil ? local : [NSDictionary dictionary]];
        [rec setObject:[j objectForKey:@"id"] forKey:@"file_id"];
        [rec setObject:PCSafeFileName (name) forKey:@"name"];
        [rec setObject:[j objectForKey:@"mime_type"] != nil ? [j objectForKey:@"mime_type"] : mime forKey:@"mime"];
        if ([j objectForKey:@"size_bytes"] != nil) [rec setObject:[j objectForKey:@"size_bytes"] forKey:@"size"];
        if ([rec objectForKey:@"kind"] == nil)
            [rec setObject:[[rec objectForKey:@"mime"] hasPrefix:@"image/"] ? @"image" : @"document" forKey:@"kind"];
        [rec setObject:[NSDate date] forKey:@"uploaded"];
        [rec setObject:[NSNumber numberWithDouble:PCEstimateTokens (rec)] forKey:@"tokens"];
        [info setObject:PCPlistSafe (rec) forKey:@"record"];
    } else {
        NSString *e = [r objectForKey:@"error"] != nil ? [r objectForKey:@"error"] : @"The upload didn't return a file.";
        if ([[r objectForKey:@"status"] intValue] == 413) e = @"The file is too large for the Files API (500 MB at most).";
        [info setObject:e forKey:@"error"];
        if ([r objectForKey:@"cancelled"] != nil) [info setObject:[r objectForKey:@"cancelled"] forKey:@"cancelled"];
        if ([r objectForKey:@"status"] != nil) [info setObject:[r objectForKey:@"status"] forKey:@"httpStatus"];
    }
    [self performSelectorOnMainThread:@selector(deliver:) withObject:[NSArray arrayWithObjects:@"finished", info, nil] waitUntilDone:NO];
    [pool release];
}
@end

/* --- PCFileStore --- */

@implementation PCFileStore

- (id)initWithPath:(NSString *)p {
    if ((self = [super init])) {
        path = [p copy];
        bySHA = [[NSMutableDictionary alloc] init];
        NSDictionary *d = p != nil ? [NSDictionary dictionaryWithContentsOfFile:p] : nil;
        NSArray *recs = [d objectForKey:@"files"];
        NSEnumerator *e = [recs isKindOfClass:[NSArray class]] ? [recs objectEnumerator] : nil;
        NSDictionary *r;
        while ((r = [e nextObject]))
            if ([r isKindOfClass:[NSDictionary class]] && [r objectForKey:@"sha256"] != nil && [r objectForKey:@"file_id"] != nil)
                [bySHA setObject:r forKey:[r objectForKey:@"sha256"]];
    }
    return self;
}

- (void)dealloc { [path release]; [bySHA release]; [super dealloc]; }
- (NSDictionary *)recordForSHA:(NSString *)sha { return sha != nil ? [bySHA objectForKey:sha] : nil; }

- (NSDictionary *)recordForFileID:(NSString *)fid {
    NSEnumerator *e = [bySHA objectEnumerator];
    NSDictionary *r;
    while ((r = [e nextObject])) if ([[r objectForKey:@"file_id"] isEqual:fid]) return r;
    return nil;
}

- (void)addRecord:(NSDictionary *)r {
    if ([r objectForKey:@"sha256"] != nil && [r objectForKey:@"file_id"] != nil)
        [bySHA setObject:PCPlistSafe (r) forKey:[r objectForKey:@"sha256"]];
}

- (void)removeFileID:(NSString *)fid {
    NSEnumerator *e = [[bySHA allKeys] objectEnumerator];
    NSString *k;
    while ((k = [e nextObject])) if ([[[bySHA objectForKey:k] objectForKey:@"file_id"] isEqual:fid]) [bySHA removeObjectForKey:k];
}

- (NSArray *)records { return [bySHA allValues]; }

- (BOOL)save {
    if (path == nil) return YES;
    [[NSFileManager defaultManager] createDirectoryAtPath:[path stringByDeletingLastPathComponent] attributes:nil];
    return [[NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithInt:1], @"version", [bySHA allValues], @"files", nil]
            writeToFile:path atomically:YES];
}

- (NSArray *)deleteUnusedExcept:(NSSet *)inUse api:(PCAPI *)api errors:(NSArray **)errors {
    NSMutableArray *gone = [NSMutableArray array], *bad = [NSMutableArray array];
    NSEnumerator *e = [[bySHA allValues] objectEnumerator];
    NSDictionary *r;
    while ((r = [e nextObject])) {
        NSString *fid = [r objectForKey:@"file_id"];
        if ([inUse containsObject:fid]) continue;
        NSDictionary *res = PCFilesDelete (api, fid);
        long st = [[res objectForKey:@"status"] longValue];
        if ((st >= 200 && st < 300) || st == 404) { [gone addObject:fid]; [self removeFileID:fid]; }
        else [bad addObject:fid];
    }
    if (errors) *errors = bad;
    return gone;
}
@end
