#import "PCStream.h"
#import "PCJSON.h"
#include <unistd.h>

#define MAX_EVENT (32 * 1024 * 1024)   /* a web fetch result can be big */
#define FLUSH_SECONDS 0.08

@interface PCStream (Private)
- (void)run:(id)unused;
- (void)gotLine:(const char *)p length:(size_t)n;
- (void)post:(NSString *)kind info:(NSDictionary *)info;
@end

static size_t headerCb (char *ptr, size_t size, size_t nmemb, void *ctx) {
    PCStream *s = ctx;
    size_t n = size * nmemb;
    if (n > 5 && strncmp (ptr, "HTTP/", 5) == 0) {
        const char *sp = memchr (ptr, ' ', n);
        if (sp != NULL) s->status = strtol (sp + 1, NULL, 10);
    } else if (n > 12 && strncasecmp (ptr, "retry-after:", 12) == 0) {
        s->retryAfter = strtod (ptr + 12, NULL);
    }
    return n;
}

static size_t writeCb (char *ptr, size_t size, size_t nmemb, void *ctx) {
    PCStream *s = ctx;
    size_t n = size * nmemb, start = 0, i;
    s->lastData = CFAbsoluteTimeGetCurrent ();
    if (s->status != 200) {
        if ([s->errBody length] < 65536) [s->errBody appendBytes:ptr length:MIN (n, 65536 - [s->errBody length])];
        return n;
    }
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    for (i = 0; i < n; i++) {
        if (ptr[i] != '\n') continue;
        if ([s->line length] > 0) {
            [s->line appendBytes:ptr + start length:i - start];
            [s gotLine:[s->line bytes] length:[s->line length]];
            [s->line setLength:0];
        } else {
            [s gotLine:ptr + start length:i - start];
        }
        start = i + 1;
    }
    if (start < n) {
        if ([s->line length] + (n - start) > MAX_EVENT) { [pool release]; return 0; }   /* absurd: abort */
        [s->line appendBytes:ptr + start length:n - start];
    }
    [pool release];
    return n;
}

static int progressCb (void *ctx, curl_off_t a, curl_off_t b, curl_off_t c, curl_off_t d) {
    PCStream *s = ctx;
    if (s->cancelFlag) return 1;
    if (CFAbsoluteTimeGetCurrent () - s->lastData > s->stallSeconds) { s->stalled = YES; return 1; }
    return 0;
}

static NSString *str (json_object *o, const char *k) {
    json_object *v;
    if (o == NULL || !json_object_object_get_ex (o, k, &v) || !json_object_is_type (v, json_type_string)) return nil;
    return [[[NSString alloc] initWithBytes:json_object_get_string (v) length:json_object_get_string_len (v)
                                   encoding:NSUTF8StringEncoding] autorelease];
}

static json_object *member (json_object *o, const char *k) {
    json_object *v;
    return o != NULL && json_object_object_get_ex (o, k, &v) ? v : NULL;
}

@implementation PCStream

- (id)initWithAPI:(PCAPI *)a body:(NSData *)b betas:(NSArray *)bt delegate:(id)d {
    if ((self = [super init])) {
        api = [a retain];
        body = [b copy];
        betas = [bt copy];
        delegate = d;
        stallSeconds = 120;
        maxRetries = 4;
        retryBase = 2;
        errBody = [[NSMutableData alloc] init];
        line = [[NSMutableData alloc] init];
        data = [[NSMutableData alloc] init];
        bufs = [[NSMutableDictionary alloc] init];
        pending = [[NSMutableData alloc] init];
    }
    return self;
}

- (void)dealloc {
    [api release]; [body release]; [betas release]; [errBody release]; [line release]; [data release];
    [bufs release]; [pending release]; [eventName release]; [streamErrType release]; [streamErrMsg release];
    [pendingKind release];
    if (msg != NULL) json_object_put (msg);
    [super dealloc];
}

- (void)setStallSeconds:(int)s { stallSeconds = s; }
- (void)setMaxRetries:(int)n { maxRetries = n; }
- (void)setRetryBase:(double)secs { retryBase = secs; }

- (void)start {
    [self retain];   /* released after "finished" is delivered */
    [NSThread detachNewThreadSelector:@selector(run:) toTarget:self withObject:nil];
}

- (void)cancel { cancelFlag = 1; }

/* --- main thread --- */

- (void)deliver:(NSArray *)a {
    NSString *kind = [a objectAtIndex:0];
    if ([delegate respondsToSelector:@selector(stream:event:info:)])
        [delegate stream:self event:kind info:[a objectAtIndex:1]];
    if ([kind isEqualToString:@"finished"]) { delegate = nil; [self release]; }
}

- (void)post:(NSString *)kind info:(NSDictionary *)info {
    [self performSelectorOnMainThread:@selector(deliver:)
                           withObject:[NSArray arrayWithObjects:kind, info != nil ? info : [NSDictionary dictionary], nil]
                        waitUntilDone:NO];
}

/* --- worker thread --- */

/* Length of the longest prefix of p that doesn't end inside a UTF-8 sequence. */
static size_t completeUTF8 (const unsigned char *p, size_t n) {
    size_t i = n, back = 0;
    while (i > 0 && back < 4 && (p[i - 1] & 0xC0) == 0x80) { i--; back++; }
    if (i == 0) return n;
    unsigned char lead = p[i - 1];
    size_t need = lead >= 0xF0 ? 4 : lead >= 0xE0 ? 3 : lead >= 0xC0 ? 2 : 1;
    return (back + 1 >= need) ? n : i - 1;
}

- (void)flushAll:(BOOL)all {
    if ([pending length] == 0) return;
    size_t n = all ? [pending length] : completeUTF8 ([pending bytes], [pending length]);
    if (n == 0) return;
    NSString *t = [[[NSString alloc] initWithBytes:[pending bytes] length:n encoding:NSUTF8StringEncoding] autorelease];
    if (t == nil) t = [[[NSString alloc] initWithBytes:[pending bytes] length:n encoding:NSISOLatin1StringEncoding] autorelease];
    if ([t length] > 0)
        [self post:@"delta" info:[NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithInt:pendingIndex], @"index",
                                  pendingKind, @"kind", t, @"text", nil]];
    [pending replaceBytesInRange:NSMakeRange (0, n) withBytes:NULL length:0];
    lastFlush = CFAbsoluteTimeGetCurrent ();
}

- (void)flush { [self flushAll:YES]; }

- (void)queueDelta:(const char *)p length:(size_t)n index:(int)i kind:(NSString *)kind {
    if ([pending length] > 0 && (i != pendingIndex || ![kind isEqualToString:pendingKind])) [self flush];
    pendingIndex = i;
    if (kind != pendingKind) { [pendingKind release]; pendingKind = [kind retain]; }
    [pending appendBytes:p length:n];
    if (CFAbsoluteTimeGetCurrent () - lastFlush >= FLUSH_SECONDS) [self flushAll:NO];
}

- (json_object *)content {
    json_object *c = member (msg, "content");
    if (c == NULL || !json_object_is_type (c, json_type_array)) {
        c = json_object_new_array ();
        json_object_object_add (msg, "content", c);
    }
    return c;
}

- (NSMutableData *)bufFor:(int)i { return [bufs objectForKey:[NSNumber numberWithInt:i]]; }

/* Write a block's buffered text / thinking / input JSON into it. */
- (void)finalizeBlock:(int)i {
    json_object *c = [self content];
    json_object *b = i < (int) json_object_array_length (c) ? json_object_array_get_idx (c, i) : NULL;
    NSMutableData *buf = [self bufFor:i];
    if (b == NULL || buf == nil) return;
    NSString *t = str (b, "type");
    if ([t isEqualToString:@"text"])
        json_object_object_add (b, "text", json_object_new_string_len ([buf bytes], (int) [buf length]));
    else if ([t isEqualToString:@"thinking"])
        json_object_object_add (b, "thinking", json_object_new_string_len ([buf bytes], (int) [buf length]));
    else if ([buf length] > 0) {
        json_object *in = PCParseJSON ([buf bytes], [buf length]);
        if (in != NULL) json_object_object_add (b, "input", in);
    }
    [bufs removeObjectForKey:[NSNumber numberWithInt:i]];
}

- (void)handleEvent:(json_object *)o {
    NSString *type = str (o, "type");
    if ([type isEqualToString:@"message_start"]) {
        if (msg != NULL) json_object_put (msg);
        msg = json_object_get (member (o, "message"));
        if (msg == NULL || !json_object_is_type (msg, json_type_object)) {
            if (msg != NULL) json_object_put (msg);
            msg = json_object_new_object ();
        }
        json_object_object_add (msg, "content", json_object_new_array ());
        [bufs removeAllObjects];
        NSString *m = str (msg, "model");
        [self post:@"started" info:m != nil ? [NSDictionary dictionaryWithObject:m forKey:@"model"] : nil];
        return;
    }
    if (msg == NULL) return;   /* nothing before message_start counts */
    int idx = member (o, "index") != NULL ? json_object_get_int (member (o, "index")) : 0;
    if ([type isEqualToString:@"content_block_start"]) {
        json_object *b = member (o, "content_block");
        if (b == NULL || idx < 0 || idx > 10000) return;
        [self flush];
        json_object_array_put_idx ([self content], idx, json_object_get (b));
        NSString *t = str (b, "type");
        /* output = something the user saw: an empty text / thinking block isn't */
        if (![t isEqualToString:@"thinking"] && ![t isEqualToString:@"redacted_thinking"] &&
            !([t isEqualToString:@"text"] && [str (b, "text") length] == 0)) gotOutput = YES;
        NSMutableData *buf = [NSMutableData data];
        if ([t isEqualToString:@"text"] && str (b, "text") != nil) [buf appendData:[str (b, "text") dataUsingEncoding:NSUTF8StringEncoding]];
        if ([t isEqualToString:@"thinking"] && str (b, "thinking") != nil) [buf appendData:[str (b, "thinking") dataUsingEncoding:NSUTF8StringEncoding]];
        [bufs setObject:buf forKey:[NSNumber numberWithInt:idx]];
        [self post:@"block" info:[NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithInt:idx], @"index", PCFromJSON (b), @"block", nil]];
    } else if ([type isEqualToString:@"content_block_delta"]) {
        json_object *d = member (o, "delta"), *c = [self content];
        json_object *b = idx >= 0 && idx < (int) json_object_array_length (c) ? json_object_array_get_idx (c, idx) : NULL;
        NSMutableData *buf = [self bufFor:idx];
        NSString *dt = str (d, "type");
        if (b == NULL || d == NULL) return;
        if ([dt isEqualToString:@"text_delta"] || [dt isEqualToString:@"thinking_delta"]) {
            BOOL think = [dt isEqualToString:@"thinking_delta"];
            json_object *v = member (d, think ? "thinking" : "text");
            if (v == NULL || buf == nil) return;
            const char *p = json_object_get_string (v);
            size_t n = json_object_get_string_len (v);
            [buf appendBytes:p length:n];
            if (n > 0) gotOutput = YES;
            [self queueDelta:p length:n index:idx kind:think ? @"thinking" : @"text"];
        } else if ([dt isEqualToString:@"signature_delta"]) {
            json_object *v = member (d, "signature");
            if (v != NULL) json_object_object_add (b, "signature", json_object_get (v));
        } else if ([dt isEqualToString:@"input_json_delta"]) {
            json_object *v = member (d, "partial_json");
            if (v != NULL && buf != nil) [buf appendBytes:json_object_get_string (v) length:json_object_get_string_len (v)];
        } else if ([dt isEqualToString:@"citations_delta"]) {
            json_object *cit = member (d, "citation"), *arr = member (b, "citations");
            if (cit == NULL) return;
            if (arr == NULL || !json_object_is_type (arr, json_type_array)) {
                arr = json_object_new_array ();
                json_object_object_add (b, "citations", arr);
            }
            json_object_array_add (arr, json_object_get (cit));
        }
    } else if ([type isEqualToString:@"content_block_stop"]) {
        [self flush];
        [self finalizeBlock:idx];
        json_object *c = [self content];
        json_object *b = idx >= 0 && idx < (int) json_object_array_length (c) ? json_object_array_get_idx (c, idx) : NULL;
        if (b != NULL)
            [self post:@"blockDone" info:[NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithInt:idx], @"index", PCFromJSON (b), @"block", nil]];
    } else if ([type isEqualToString:@"message_delta"]) {
        json_object *d = member (o, "delta"), *u = member (o, "usage");
        if (d != NULL && json_object_is_type (d, json_type_object)) {
            json_object_object_foreach (d, k, v) json_object_object_add (msg, k, json_object_get (v));
        }
        if (u != NULL && json_object_is_type (u, json_type_object)) {
            json_object *mu = member (msg, "usage");
            if (mu == NULL || !json_object_is_type (mu, json_type_object)) {
                mu = json_object_new_object ();
                json_object_object_add (msg, "usage", mu);
            }
            json_object_object_foreach (u, k, v) json_object_object_add (mu, k, json_object_get (v));
        }
        json_object_object_foreach (o, k2, v2) {
            if (strcmp (k2, "type") && strcmp (k2, "delta") && strcmp (k2, "usage"))
                json_object_object_add (msg, k2, json_object_get (v2));
        }
    } else if ([type isEqualToString:@"message_stop"]) {
        [self flush];
        gotStop = YES;
    }
}

- (void)gotLine:(const char *)p length:(size_t)n {
    if (n > 0 && p[n - 1] == '\r') n--;
    if (n == 0) {                                   /* end of an event */
        if ([data length] > 0) {
            json_object *o = PCParseJSON ([data bytes], [data length]);
            if (o != NULL) {
                NSString *t = str (o, "type");
                if ([t isEqualToString:@"error"] || [eventName isEqualToString:@"error"]) {
                    json_object *e = member (o, "error");
                    [streamErrType release]; streamErrType = [str (e, "type") retain];
                    [streamErrMsg release]; streamErrMsg = [str (e, "message") retain];
                } else {
                    [self handleEvent:o];
                }
                json_object_put (o);
            }
        }
        [data setLength:0];
        [eventName release]; eventName = nil;
        return;
    }
    if (p[0] == ':') return;                        /* comment */
    if (n >= 5 && strncmp (p, "data:", 5) == 0) {
        size_t s = (n > 5 && p[5] == ' ') ? 6 : 5;
        if ([data length] > 0) [data appendBytes:"\n" length:1];
        if ([data length] + (n - s) <= MAX_EVENT) [data appendBytes:p + s length:n - s];
    } else if (n >= 6 && strncmp (p, "event:", 6) == 0) {
        size_t s = (n > 6 && p[6] == ' ') ? 7 : 6;
        [eventName release];
        eventName = [[NSString alloc] initWithBytes:p + s length:n - s encoding:NSUTF8StringEncoding];
    }
}

- (void)waitSeconds:(double)secs {
    double end = CFAbsoluteTimeGetCurrent () + secs;
    while (!cancelFlag && CFAbsoluteTimeGetCurrent () < end) usleep (50000);
}

/* Everything we have of the message, for "finished". */
- (NSMutableDictionary *)resultInfo {
    NSMutableDictionary *r = [NSMutableDictionary dictionary];
    if (msg == NULL) return r;
    NSArray *open = [bufs allKeys];   /* interrupted blocks keep what they got */
    NSEnumerator *e = [open objectEnumerator];
    NSNumber *i;
    while ((i = [e nextObject])) [self finalizeBlock:[i intValue]];
    /* drop holes (indexes that never started) */
    json_object *c = [self content], *clean = json_object_new_array ();
    size_t k, n = json_object_array_length (c);
    for (k = 0; k < n; k++) {
        json_object *b = json_object_array_get_idx (c, k);
        if (b != NULL) json_object_array_add (clean, json_object_get (b));
    }
    json_object_object_add (msg, "content", clean);
    NSDictionary *m = PCFromJSON (msg);
    [r setObject:m forKey:@"message"];
    if (json_object_array_length (clean) > 0) {
        json_object *am = json_object_new_object ();
        json_object_object_add (am, "role", json_object_new_string ("assistant"));
        json_object_object_add (am, "content", json_object_get (clean));
        [r setObject:PCJSONString (am) forKey:@"messageJSON"];
        json_object_put (am);
    }
    NSString *keys[] = { @"model", @"stop_reason", @"stop_details", @"usage", @"input_transformations" };
    NSString *names[] = { @"model", @"stopReason", @"stopDetails", @"usage", @"inputTransformations" };
    int j;
    for (j = 0; j < 5; j++) {
        id v = [m objectForKey:keys[j]];
        if (v != nil && v != [NSNull null]) [r setObject:v forKey:names[j]];
    }
    return r;
}

- (void)run:(id)unused {
    NSAutoreleasePool *outer = [[NSAutoreleasePool alloc] init];
    NSMutableDictionary *result = nil;
    int attempt;
    for (attempt = 0; ; attempt++) {
        NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
        status = 0; retryAfter = 0; gotOutput = NO; gotStop = NO; stalled = NO;
        lastData = CFAbsoluteTimeGetCurrent ();
        [errBody setLength:0]; [line setLength:0]; [data setLength:0]; [pending setLength:0];
        [bufs removeAllObjects];
        [eventName release]; eventName = nil;
        [streamErrType release]; streamErrType = nil;
        [streamErrMsg release]; streamErrMsg = nil;
        if (msg != NULL) { json_object_put (msg); msg = NULL; }

        CURL *h = curl_easy_init ();
        struct curl_slist *hd = [api setupCurl:h betas:betas];
        hd = curl_slist_append (hd, "content-type: application/json");
        hd = curl_slist_append (hd, "accept: text/event-stream");
        curl_easy_setopt (h, CURLOPT_HTTPHEADER, hd);
        curl_easy_setopt (h, CURLOPT_URL, [[api urlForPath:@"/v1/messages"] UTF8String]);
        curl_easy_setopt (h, CURLOPT_POST, 1L);
        curl_easy_setopt (h, CURLOPT_POSTFIELDS, [body bytes]);
        curl_easy_setopt (h, CURLOPT_POSTFIELDSIZE_LARGE, (curl_off_t) [body length]);
        curl_easy_setopt (h, CURLOPT_HEADERFUNCTION, headerCb);
        curl_easy_setopt (h, CURLOPT_HEADERDATA, self);
        curl_easy_setopt (h, CURLOPT_WRITEFUNCTION, writeCb);
        curl_easy_setopt (h, CURLOPT_WRITEDATA, self);
        curl_easy_setopt (h, CURLOPT_NOPROGRESS, 0L);
        curl_easy_setopt (h, CURLOPT_XFERINFOFUNCTION, progressCb);
        curl_easy_setopt (h, CURLOPT_XFERINFODATA, self);
        curl_easy_setopt (h, CURLOPT_ACCEPT_ENCODING, NULL);   /* compression would buffer the stream */
        CURLcode rc = curl_easy_perform (h);
        curl_slist_free_all (hd);
        curl_easy_cleanup (h);
        if ([line length] > 0) { [self gotLine:[line bytes] length:[line length]]; [line setLength:0]; }
        [self gotLine:"" length:0];   /* a last event without its blank line */
        [self flush];

        NSString *err = nil, *errType = nil, *errMsg = nil;
        BOOL retry = NO;
        if (stalled) rc = CURLE_OPERATION_TIMEDOUT;
        if (cancelFlag) {
            result = [[self resultInfo] retain];
            [result setObject:[NSNumber numberWithBool:YES] forKey:@"cancelled"];
        } else if (status != 0 && status != 200) {
            NSDictionary *e = PCAPIErrorFromBody (errBody);
            errType = [e objectForKey:@"type"];
            errMsg = [e objectForKey:@"message"];
            err = PCAPIErrorText (status, errType, errMsg);
            retry = PCAPIRetryable (status, errType);
        } else if (streamErrType != nil || streamErrMsg != nil) {
            errType = streamErrType;
            errMsg = streamErrMsg;
            err = PCAPIErrorText (0, streamErrType, streamErrMsg);
            retry = PCAPIRetryable (0, streamErrType);
        } else if (rc != CURLE_OK) {
            err = rc == CURLE_OPERATION_TIMEDOUT ? @"The connection went quiet." :
                  [NSString stringWithFormat:@"Network error: %s.", curl_easy_strerror (rc)];
            retry = YES;
        } else if (!gotStop) {
            err = @"The connection ended before the reply was complete.";
            retry = YES;
        } else {
            result = [[self resultInfo] retain];
        }
        if (result == nil) {
            if (retry && !gotOutput && attempt < maxRetries) {
                double wait = retryAfter > 0 ? MIN (retryAfter, 60) : MIN (retryBase * (1 << attempt), 30);
                [self post:@"retrying" info:[NSDictionary dictionaryWithObjectsAndKeys:err, @"reason",
                    [NSNumber numberWithDouble:wait], @"seconds", [NSNumber numberWithInt:attempt + 1], @"attempt", nil]];
                [self waitSeconds:wait];
                if (!cancelFlag) { [pool release]; continue; }
                result = [[self resultInfo] retain];
                [result setObject:[NSNumber numberWithBool:YES] forKey:@"cancelled"];
            } else {
                result = [[self resultInfo] retain];
                [result setObject:err forKey:@"error"];
                if (errType != nil) [result setObject:errType forKey:@"errorType"];
                if (errMsg != nil) [result setObject:errMsg forKey:@"errorMessage"];
                if (status != 0) [result setObject:[NSNumber numberWithLong:status] forKey:@"httpStatus"];
            }
        }
        if (([result objectForKey:@"error"] != nil || [result objectForKey:@"cancelled"] != nil) &&
            [result objectForKey:@"messageJSON"] != nil)
            [result setObject:[NSNumber numberWithBool:YES] forKey:@"partial"];
        [pool release];
        break;
    }
    [self post:@"finished" info:result];
    [result release];
    [outer release];
}
@end
