/* enginetest: CodeKit's engine (PCJSON, PCModels, PCConversation, PCStream, PCTurn)
 * against test/fake-anthropic.py, which enforces the preserved-thinking check.
 *
 *   enginetest <python> <fake-anthropic.py> <scratch dir>
 *
 * Prints one line per check; exits 1 if any fails. */
#import <Foundation/Foundation.h>
#import "PCJSON.h"
#import "PCModels.h"
#import "PCConversation.h"
#import "PCTurn.h"
#include "ppctls.h"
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

static NSString *base;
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
static void reset (void) { ctl (@"POST", @"/_ctl/reset", nil); }
static NSArray *reqlog (void) { return ctl (@"GET", @"/_ctl/log", nil); }
static NSDictionary *D (id first, ...) {   /* D(key, value, ..., nil) */
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    va_list ap; va_start (ap, first);
    id k = first;
    while (k != nil) { id v = va_arg (ap, id); [d setObject:v forKey:k]; k = va_arg (ap, id); }
    va_end (ap);
    return d;
}
#define YESNUM [NSNumber numberWithBool:YES]
#define INT(n) [NSNumber numberWithInt:(n)]
#define DBL(n) [NSNumber numberWithDouble:(n)]

static void spin (double secs) {
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:secs]];
}

/* --- a recording turn delegate --- */
@interface Rec : NSObject {
@public
    NSMutableArray *events;
    NSMutableString *text, *thinking;
    NSDictionary *doneInfo;
    int retries, continuing, deltas;
}
@end
@implementation Rec
- (id)init { if ((self = [super init])) { events = [[NSMutableArray alloc] init]; text = [[NSMutableString alloc] init]; thinking = [[NSMutableString alloc] init]; } return self; }
- (void)dealloc { [events release]; [text release]; [thinking release]; [doneInfo release]; [super dealloc]; }
- (void)turn:(PCTurn *)t event:(NSString *)kind info:(NSDictionary *)info {
    [events addObject:kind];
    if ([kind isEqualToString:@"delta"]) {
        deltas++;
        if ([[info objectForKey:@"kind"] isEqualToString:@"text"]) [text appendString:[info objectForKey:@"text"]];
        else [thinking appendString:[info objectForKey:@"text"]];
    } else if ([kind isEqualToString:@"retrying"]) retries++;
    else if ([kind isEqualToString:@"continuing"]) continuing++;
    else if ([kind isEqualToString:@"done"]) doneInfo = [info retain];
}
@end

/* Run one turn to completion. */
static Rec *runTurn (PCConversation *c, double timeout, BOOL cancelSoon) {
    Rec *r = [[[Rec alloc] init] autorelease];
    PCTurn *t = [[[PCTurn alloc] initWithAPI:api conversation:c delegate:r] autorelease];
    [t setMaxTokens:4000];
    [t setStallSeconds:3 maxRetries:3 retryBase:0.2];
    [t start];
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:timeout];
    BOOL cancelled = NO;
    while (r->doneInfo == nil && [end timeIntervalSinceNow] > 0) {
        spin (0.02);
        if (cancelSoon && !cancelled && r->deltas > 0) { [t cancel]; cancelled = YES; }
    }
    return r;
}

static PCConversation *newConv (NSString *model) {
    PCConversation *c = [[[PCConversation alloc] init] autorelease];
    [c setModel:model];
    [c setPrefixMismatch:@"error"];   /* any history edit fails the turn */
    return c;
}

static NSDictionary *lastReq (void) { return [reqlog () lastObject]; }

static NSArray *types (NSArray *blocks) {
    NSMutableArray *a = [NSMutableArray array];
    NSEnumerator *e = [blocks objectEnumerator];
    NSDictionary *b;
    while ((b = [e nextObject])) [a addObject:[b objectForKey:@"type"]];
    return a;
}

static void testJSON (void) {
    NSString *uni = [NSString stringWithUTF8String:"caf\xc3\xa9 \xf0\x9f\x8d\x95 \"q\" back\\slash /path\nline"];
    NSDictionary *d = D (@"b", YESNUM, @"a", INT (42), @"c", [NSArray arrayWithObjects:uni, DBL (1.5), [NSNull null], nil], nil);
    NSString *s = PCJSONFromObject (d);
    CHECK ([s hasPrefix:@"{\"a\":42,\"b\":true,\"c\":["], "json: sorted keys, bool stays bool (%s)", [[s substringToIndex:MIN (24u, [s length])] UTF8String]);
    CHECK ([s rangeOfString:@"/path"].location != NSNotFound, "json: slash not escaped");
    id back = PCObjectFromJSONString (s);
    CHECK ([back isEqual:d], "json: round trip (unicode, escapes, null, double)");
    CHECK ([PCJSONFromObject (back) isEqualToString:s], "json: same bytes every time");
    CHECK (PCObjectFromJSONString (@"{\"a\":1} x") == nil && PCObjectFromJSONString (@"{\"a\":") == nil, "json: garbage and truncation rejected");
    NSDictionary *ps = PCPlistSafe (D (@"a", [NSNull null], @"b", [NSArray arrayWithObject:[NSNull null]], @"c", @"x", nil));
    CHECK ([ps objectForKey:@"a"] == nil && [[ps objectForKey:@"b"] count] == 0 && [[ps objectForKey:@"c"] isEqual:@"x"], "plist-safe drops nulls");
}

static void testModels (void) {
    NSDictionary *u = D (@"input_tokens", INT (1000000), @"output_tokens", INT (100000), nil);
    CHECK (fabs (PCCostForUsage (@"claude-opus-5-5", u) - 6.0) < 1e-9, "cost: opus 1M in + 100K out = $6.00 (%.4f)", PCCostForUsage (@"claude-opus-5-5", u));
    NSDictionary *u2 = D (@"input_tokens", INT (1000), @"output_tokens", INT (500), @"cache_read_input_tokens", INT (200000),
                          @"cache_creation_input_tokens", INT (10000), @"server_tool_use", D (@"web_search_requests", INT (2), nil), nil);
    double want = (1000 * 2.0 + 500 * 10.0 + 200000 * 0.10 + 10000 * 2.5) / 1e6 + 0.02;
    CHECK (fabs (PCCostForUsage (@"claude-sonnet-5-5", u2) - want) < 1e-9, "cost: sonnet with cache + 2 searches (%.5f)", PCCostForUsage (@"claude-sonnet-5-5", u2));
    CHECK (PCCostForUsage (@"nope", u) == 0 && [PCFormatCost (0.00001) isEqual:@"<$0.0001"] && [PCFormatCost (0.0123) isEqual:@"$0.0123"], "cost: unknown model 0, formatting");
}

static void testBasic (void) {
    reset ();
    PCConversation *c = newConv (@"claude-opus-5-5");
    [c setInstructions:@"Be brief."];
    [c appendUserText:@"Hello"];
    script ([NSArray arrayWithObject:D (@"chunk", INT (2), @"delay", DBL (0.01), nil)]);
    Rec *r = runTurn (c, 15, NO);
    NSDictionary *done = r->doneInfo;
    CHECK (done != nil && [done objectForKey:@"error"] == nil, "basic: turn done (%s)", [[done description] UTF8String]);
    CHECK ([r->text isEqualToString:@"Echo: Hello"], "basic: streamed text (%s)", [r->text UTF8String]);
    CHECK (r->deltas >= 2, "basic: text came in several deltas (%d)", r->deltas);
    PCMessage *m = [done objectForKey:@"message"];
    CHECK ([[types ([m content]) componentsJoinedByString:@","] isEqual:@"thinking,text"], "basic: stored blocks thinking,text");
    CHECK ([[[[m content] objectAtIndex:0] objectForKey:@"signature"] hasPrefix:@"fake:claude-opus-5-5:"], "basic: thinking signature kept");
    CHECK ([[[m meta] objectForKey:@"stopReason"] isEqual:@"end_turn"] && [[[m meta] objectForKey:@"cost"] doubleValue] > 0, "basic: meta stop + cost");
    NSDictionary *q = lastReq ();
    NSDictionary *h = [q objectForKey:@"headers"], *b = [q objectForKey:@"body"];
    CHECK ([[h objectForKey:@"x-api-key"] isEqual:@"ok"] && [[h objectForKey:@"anthropic-version"] isEqual:@"2026-10-21"], "basic: key + version headers");
    CHECK ([[h objectForKey:@"anthropic-beta"] containsObject:@"thinking-binding-controls-2026-08-01"] &&
           [[h objectForKey:@"anthropic-beta"] containsObject:@"server-side-fallback-2026-07-01"], "basic: beta headers (binding, fallback)");
    CHECK ([[h objectForKey:@"accept"] isEqual:@"text/event-stream"] && [[h objectForKey:@"user-agent"] hasPrefix:@"CodeKit/"], "basic: accept + user agent");
    CHECK ([[b objectForKey:@"model"] isEqual:@"claude-opus-5-5"] && [[b objectForKey:@"stream"] boolValue] &&
           [[b objectForKey:@"fallbacks"] isEqual:@"default"], "basic: body model, stream, fallbacks default");
    CHECK ([[[b objectForKey:@"thinking"] objectForKey:@"type"] isEqual:@"adaptive"] &&
           [[[b objectForKey:@"thinking"] objectForKey:@"display"] isEqual:@"omitted"] &&
           [[[b objectForKey:@"output_config"] objectForKey:@"effort"] isEqual:@"medium"], "basic: adaptive thinking, display omitted, effort medium");
    CHECK ([[[[b objectForKey:@"system"] objectAtIndex:0] objectForKey:@"text"] isEqual:@"Be brief."] &&
           [[[b objectForKey:@"cache_control"] objectForKey:@"type"] isEqual:@"ephemeral"], "basic: system prompt + auto cache");
    CHECK ([b objectForKey:@"temperature"] == nil && [b objectForKey:@"tools"] == nil, "basic: no sampling params, no tools");
}

static void testMultiTurn (void) {
    reset ();
    PCConversation *c = newConv (@"claude-opus-5-5");
    [c setInstructions:@"Rule one."];
    [c setShowThinking:YES];
    int i;
    BOOL allOk = YES;
    NSString *words[] = { @"first", @"second", @"third", @"fourth" };
    for (i = 0; i < 4; i++) {
        if (i == 2) [c setInstructions:@"Rule two."];
        if (i == 3) [c setEffort:@"high"];   /* outside system/tools/messages: allowed */
        [c appendUserText:words[i]];
        Rec *r = runTurn (c, 15, NO);
        if ([r->doneInfo objectForKey:@"error"] != nil) { allOk = NO; printf ("     turn %d: %s\n", i, [[r->doneInfo objectForKey:@"error"] UTF8String]); }
        if (i == 0) CHECK ([r->thinking isEqual:@"Considering: first"], "multi: thinking summary streamed (%s)", [r->thinking UTF8String]);
    }
    CHECK (allOk, "multi: 4 turns, history accepted by the preserved-thinking check every time");
    NSArray *log = reqlog ();
    BOOL prefixOK = YES;
    for (i = 1; i < (int) [log count]; i++) {
        NSArray *prev = [[[log objectAtIndex:i - 1] objectForKey:@"body"] objectForKey:@"messages"];
        NSArray *cur = [[[log objectAtIndex:i] objectForKey:@"body"] objectForKey:@"messages"];
        if ([cur count] <= [prev count] || ![[cur subarrayWithRange:NSMakeRange (0, [prev count])] isEqual:prev]) prefixOK = NO;
        if (![[[[log objectAtIndex:i] objectForKey:@"body"] objectForKey:@"system"] isEqual:[[[log objectAtIndex:0] objectForKey:@"body"] objectForKey:@"system"]]) prefixOK = NO;
    }
    CHECK ([log count] == 4 && prefixOK, "multi: every request = previous messages + new ones; system unchanged");
    NSArray *msgs = [[[log lastObject] objectForKey:@"body"] objectForKey:@"messages"];
    NSMutableArray *roles = [NSMutableArray array];
    NSEnumerator *e = [msgs objectEnumerator];
    NSDictionary *m;
    while ((m = [e nextObject])) [roles addObject:[m objectForKey:@"role"]];
    CHECK ([[roles componentsJoinedByString:@","] isEqual:@"user,assistant,user,assistant,user,system,assistant,user"],
           "multi: changed instructions appended as a system message after the user message (%s)", [[roles componentsJoinedByString:@","] UTF8String]);
    CHECK ([[[msgs objectAtIndex:5] objectForKey:@"content"] rangeOfString:@"Rule two."].location != NSNotFound, "multi: system message carries the new instructions");
    CHECK ([[[[[log lastObject] objectForKey:@"body"] objectForKey:@"output_config"] objectForKey:@"effort"] isEqual:@"high"], "multi: effort change applied");
    CHECK ([[[log lastObject] objectForKey:@"input_transformations"] count] == 0, "multi: nothing dropped by the API");

    /* the fake really checks: an edited earlier message is refused */
    PCConversation *bad = [PCConversation conversationWithPlist:[c plist]];
    NSMutableDictionary *p = [[[bad plist] mutableCopy] autorelease];
    NSMutableArray *ms = [[[p objectForKey:@"messages"] mutableCopy] autorelease];
    NSMutableDictionary *first = [[[ms objectAtIndex:0] mutableCopy] autorelease];
    [first setObject:@"{\"role\":\"user\",\"content\":[{\"type\":\"text\",\"text\":\"EDITED\"}]}" forKey:@"json"];
    [ms replaceObjectAtIndex:0 withObject:first];
    [p setObject:ms forKey:@"messages"];
    bad = [PCConversation conversationWithPlist:p];
    [bad appendUserText:@"fifth"];
    Rec *r = runTurn (bad, 15, NO);
    CHECK ([[r->doneInfo objectForKey:@"error"] rangeOfString:@"bound to a different conversation"].location != NSNotFound,
           "multi: an edited history is caught (%s)", [[r->doneInfo objectForKey:@"error"] UTF8String]);
    CHECK ([[bad messages] count] == 10 && [bad awaitingReply], "multi: failed turn appends nothing, still awaiting reply");
    [bad setPrefixMismatch:@"drop_block"];
    r = runTurn (bad, 15, NO);
    CHECK ([r->doneInfo objectForKey:@"error"] == nil && [[[lastReq () objectForKey:@"input_transformations"] objectAtIndex:0] objectForKey:@"reason"] != nil,
           "multi: with drop_block the same edit goes through (dropped)");

    /* plist round trip gives the same request bytes */
    PCConversation *copy = [PCConversation conversationWithPlist:[c plist]];
    CHECK ([[copy requestBodyWithMaxTokens:100] isEqual:[c requestBodyWithMaxTokens:100]], "multi: saved + loaded conversation builds identical bytes");
    NSString *path = @"/tmp/ppccode-enginetest.plist";
    BOOL wrote = [[c plist] writeToFile:path atomically:YES];
    PCConversation *disk = [PCConversation conversationWithPlist:[NSDictionary dictionaryWithContentsOfFile:path]];
    CHECK (wrote && [[disk requestBodyWithMaxTokens:100] isEqual:[c requestBodyWithMaxTokens:100]], "multi: written to a plist file and read back identical");
    unlink ([path fileSystemRepresentation]);
}

static void testModelSwitch (void) {
    reset ();
    PCConversation *c = newConv (@"claude-opus-5-5");
    [c appendUserText:@"one"];
    runTurn (c, 15, NO);
    [c setModel:@"claude-haiku-5-5"];
    [c appendUserText:@"two"];
    Rec *r = runTurn (c, 15, NO);
    NSDictionary *q = lastReq ();
    CHECK ([r->doneInfo objectForKey:@"error"] == nil, "switch: opus -> haiku mid-conversation works");
    CHECK ([[q objectForKey:@"body"] objectForKey:@"fallbacks"] == nil &&
           ![[[q objectForKey:@"headers"] objectForKey:@"anthropic-beta"] containsObject:@"server-side-fallback-2026-07-01"], "switch: haiku request has no fallbacks");
    CHECK ([[[[q objectForKey:@"input_transformations"] lastObject] objectForKey:@"reason"] isEqual:@"model_binding_mismatch"], "switch: other model's thinking dropped by the API, not by us");
}

static void testRetries (void) {
    reset ();
    PCConversation *c = newConv (@"claude-opus-5-5");
    [c appendUserText:@"retry me"];
    script ([NSArray arrayWithObjects:D (@"status", INT (529), @"type", @"overloaded_error", nil),
             D (@"status", INT (429), @"type", @"rate_limit_error", @"retry_after", DBL (0.3), nil), D (nil), nil]);
    NSDate *t0 = [NSDate date];
    Rec *r = runTurn (c, 20, NO);
    CHECK ([r->doneInfo objectForKey:@"error"] == nil && r->retries == 2 && [reqlog () count] == 3, "retry: 529 then 429 then ok (%d retries)", r->retries);
    CHECK (-[t0 timeIntervalSinceNow] >= 0.45, "retry: waited (backoff + retry-after)");
    CHECK ([r->text isEqual:@"Echo: retry me"], "retry: reply shown once");

    reset ();
    script ([NSArray arrayWithObjects:D (@"error_after", INT (0), nil), D (nil), nil]);
    [c appendUserText:@"overloaded before output"];
    r = runTurn (c, 20, NO);
    CHECK ([r->doneInfo objectForKey:@"error"] == nil && r->retries == 1, "retry: stream error before any text is retried");

    reset ();
    [c setShowThinking:YES];
    script ([NSArray arrayWithObject:D (@"error_after", INT (0), nil)]);
    [c appendUserText:@"overloaded after a visible thinking summary"];
    r = runTurn (c, 20, NO);
    CHECK ([r->doneInfo objectForKey:@"error"] != nil && r->retries == 0, "retry: not retried once a thinking summary was shown");
    [c setShowThinking:NO];
    r = runTurn (c, 20, NO);

    reset ();
    PCAPI *bad = [PCAPI apiWithBaseURL:base key:@"wrong"];
    Rec *rb = [[[Rec alloc] init] autorelease];
    [c appendUserText:@"bad key"];
    PCTurn *t = [[[PCTurn alloc] initWithAPI:bad conversation:c delegate:rb] autorelease];
    [t setStallSeconds:3 maxRetries:3 retryBase:0.2];
    [t start];
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:10];
    while (rb->doneInfo == nil && [end timeIntervalSinceNow] > 0) spin (0.02);
    CHECK ([[rb->doneInfo objectForKey:@"error"] rangeOfString:@"API key was refused"].location != NSNotFound && [reqlog () count] == 1,
           "retry: 401 not retried, says the key was refused");
    reset ();
    script ([NSArray arrayWithObject:D (@"status", INT (400), @"type", @"invalid_request_error", @"message", @"messages.3: bad thing", nil)]);
    r = runTurn (c, 10, NO);
    CHECK ([[r->doneInfo objectForKey:@"error"] rangeOfString:@"messages.3: bad thing"].location != NSNotFound && r->retries == 0, "retry: 400 shows the API's message, no retry");
    reset ();
    script ([NSArray arrayWithObjects:D (@"status", INT (503), nil), D (@"status", INT (503), nil), D (@"status", INT (503), nil), D (@"status", INT (503), nil), nil]);
    r = runTurn (c, 20, NO);
    CHECK ([r->doneInfo objectForKey:@"error"] != nil && r->retries == 3 && [reqlog () count] == 4, "retry: gives up after max retries");
    r = runTurn (c, 10, NO);
    CHECK ([r->doneInfo objectForKey:@"error"] == nil && ![c awaitingReply], "retry: retrying the turn later works");
}

static void testInterrupted (void) {
    reset ();
    PCConversation *c = newConv (@"claude-opus-5-5");
    [c appendUserText:@"a long answer please"];
    script ([NSArray arrayWithObject:D (@"error_after", INT (3), @"chunk", INT (2), nil)]);
    Rec *r = runTurn (c, 15, NO);
    PCMessage *m = [r->doneInfo objectForKey:@"message"];
    CHECK ([r->doneInfo objectForKey:@"error"] != nil && r->retries == 0 && m != nil, "cut: overloaded mid-stream: error, no retry, partial kept");
    CHECK ([[m meta] objectForKey:@"textOnly"] != nil && [[m replayJSON] rangeOfString:@"thinking"].location == NSNotFound &&
           [[m replayJSON] rangeOfString:@"Echo: "].location != NSNotFound, "cut: partial replays as text only (%s)", [[m replayJSON] UTF8String]);
    [c appendUserText:@"go on"];
    r = runTurn (c, 15, NO);
    CHECK ([r->doneInfo objectForKey:@"error"] == nil, "cut: next turn after a partial reply works");

    script ([NSArray arrayWithObject:D (@"drop_after", INT (2), @"chunk", INT (2), nil)]);
    [c appendUserText:@"drop"];
    r = runTurn (c, 15, NO);
    CHECK ([[r->doneInfo objectForKey:@"error"] rangeOfString:@"ended before"].location != NSNotFound && [r->doneInfo objectForKey:@"message"] != nil,
           "cut: dropped connection after output: error + partial (%s)", [[r->doneInfo objectForKey:@"error"] UTF8String]);

    script ([NSArray arrayWithObject:D (@"chunk", INT (1), @"delay", DBL (0.05), nil)]);
    [c appendUserText:@"cancel this one please"];
    r = runTurn (c, 15, YES);
    CHECK ([[r->doneInfo objectForKey:@"cancelled"] boolValue] && [r->doneInfo objectForKey:@"error"] == nil, "cut: cancel mid-stream");
    CHECK ([[[[r->doneInfo objectForKey:@"message"] meta] objectForKey:@"textOnly"] boolValue], "cut: cancelled partial kept as text only");

    script ([NSArray arrayWithObject:D (@"stall", DBL (8), nil)]);
    [c appendUserText:@"stall"];
    NSDate *t0 = [NSDate date];
    r = runTurn (c, 30, NO);
    CHECK ([r->doneInfo objectForKey:@"error"] == nil && r->retries == 1 && -[t0 timeIntervalSinceNow] < 7,
           "cut: a silent stream is dropped after the stall time and retried (%.1fs)", -[t0 timeIntervalSinceNow]);

    script ([NSArray arrayWithObject:D (@"max_tokens", YESNUM, nil)]);
    [c appendUserText:@"hit the limit"];
    r = runTurn (c, 15, NO);
    m = [r->doneInfo objectForKey:@"message"];
    CHECK ([[r->doneInfo objectForKey:@"stopReason"] isEqual:@"max_tokens"] && [[m replayJSON] rangeOfString:@"thinking"].location == NSNotFound,
           "cut: max_tokens: the unsigned thinking block is not replayed");
    [c appendUserText:@"after all that"];
    r = runTurn (c, 15, NO);
    CHECK ([r->doneInfo objectForKey:@"error"] == nil, "cut: the whole history is still accepted");
}

static void testRefusal (void) {
    reset ();
    PCConversation *c = newConv (@"claude-opus-5-5");
    [c setInstructions:@"one"];
    [c appendUserText:@"q1"];
    runTurn (c, 15, NO);
    [c setInstructions:@"two"];
    [c appendUserText:@"refuse before output"];
    script ([NSArray arrayWithObject:D (@"refusal", @"pre", nil)]);
    Rec *r = runTurn (c, 15, NO);
    PCMessage *m = [r->doneInfo objectForKey:@"message"];
    CHECK ([[r->doneInfo objectForKey:@"stopReason"] isEqual:@"refusal"] && [[[r->doneInfo objectForKey:@"stopDetails"] objectForKey:@"category"] isEqual:@"cyber"],
           "refusal: before output: stop reason + category");
    CHECK (m != nil && [m replayJSON] == nil, "refusal: recorded, never replayed");
    [c appendUserText:@"something else"];
    r = runTurn (c, 15, NO);
    NSArray *msgs = [[lastReq () objectForKey:@"body"] objectForKey:@"messages"];
    NSMutableArray *roles = [NSMutableArray array];
    NSEnumerator *e = [msgs objectEnumerator];
    NSDictionary *x;
    while ((x = [e nextObject])) [roles addObject:[x objectForKey:@"role"]];
    CHECK ([r->doneInfo objectForKey:@"error"] == nil && [[roles componentsJoinedByString:@","] isEqual:@"user,assistant,user,user,system"],
           "refusal: next turn ok; the system note moved after the user messages (%s)", [[roles componentsJoinedByString:@","] UTF8String]);
    script ([NSArray arrayWithObject:D (@"refusal", @"mid", nil)]);
    [c appendUserText:@"refuse midway"];
    r = runTurn (c, 15, NO);
    m = [r->doneInfo objectForKey:@"message"];
    CHECK ([[r->doneInfo objectForKey:@"stopReason"] isEqual:@"refusal"] && [[m replayJSON] isEqual:@"{\"content\":[{\"text\":\"Partial answer\",\"type\":\"text\"}],\"role\":\"assistant\"}"],
           "refusal: mid-stream partial replays as text only");
    [c appendUserText:@"and again"];
    r = runTurn (c, 15, NO);
    CHECK ([r->doneInfo objectForKey:@"error"] == nil, "refusal: conversation continues");
}

static void testTools (void) {
    reset ();
    PCConversation *c = newConv (@"claude-sonnet-5-5");
    CHECK ([c setWebTools:YES], "tools: web tools on before the first message");
    [c appendUserText:@"search something"];
    CHECK (![c setWebTools:NO] && [c webTools], "tools: tool set fixed once the conversation started");
    script ([NSArray arrayWithObjects:D (@"pause_turn", YESNUM, nil), D (@"web_search", YESNUM, nil), nil]);
    Rec *r = runTurn (c, 20, NO);
    NSArray *log = reqlog ();
    CHECK ([r->doneInfo objectForKey:@"error"] == nil && r->continuing == 1 && [log count] == 2, "tools: pause_turn continued automatically");
    NSArray *m2 = [[[log objectAtIndex:1] objectForKey:@"body"] objectForKey:@"messages"];
    CHECK ([[[m2 lastObject] objectForKey:@"role"] isEqual:@"assistant"] && [m2 count] == 2, "tools: continuation sends the paused reply, no extra user message");
    NSArray *tools = [[[log objectAtIndex:0] objectForKey:@"body"] objectForKey:@"tools"];
    CHECK ([[tools valueForKey:@"type"] isEqual:[NSArray arrayWithObjects:@"web_search_20260209", @"web_fetch_20260209", nil]], "tools: web search + fetch declared");
    NSArray *ms = [c messages];
    PCMessage *paused = [ms objectAtIndex:1], *final = [ms objectAtIndex:2];
    NSDictionary *stu = [[paused content] objectAtIndex:1];
    CHECK ([[stu objectForKey:@"type"] isEqual:@"server_tool_use"] && [[[stu objectForKey:@"input"] objectForKey:@"query"] isEqual:@"search something"],
           "tools: server tool input assembled from JSON deltas");
    NSDictionary *tb = [[final content] lastObject];
    CHECK ([[[[tb objectForKey:@"citations"] objectAtIndex:0] objectForKey:@"url"] isEqual:@"https://example.com/a"], "tools: citations collected");
    CHECK ([[[final meta] objectForKey:@"cost"] doubleValue] > 0.01, "tools: search counted in the cost");
    [c appendUserText:@"thanks"];
    r = runTurn (c, 15, NO);
    CHECK ([r->doneInfo objectForKey:@"error"] == nil, "tools: history with tool blocks accepted next turn");
    /* an unanswered server tool call is not replayed */
    PCMessage *odd = [PCMessage messageWithRole:@"assistant" json:@"{\"role\":\"assistant\",\"content\":[{\"type\":\"text\",\"text\":\"hi\"},{\"type\":\"server_tool_use\",\"id\":\"x\",\"name\":\"web_search\",\"input\":{}}]}"];
    CHECK ([[odd replayJSON] rangeOfString:@"server_tool_use"].location == NSNotFound, "tools: server_tool_use without a result left out");
}

static void testFallback (void) {
    reset ();
    PCConversation *c = newConv (@"claude-opus-5-5");
    [c appendUserText:@"fall back"];
    script ([NSArray arrayWithObject:D (@"fallback", YESNUM, nil)]);
    Rec *r = runTurn (c, 15, NO);
    PCMessage *m = [r->doneInfo objectForKey:@"message"];
    CHECK ([r->doneInfo objectForKey:@"error"] == nil && [[[m meta] objectForKey:@"model"] isEqual:@"claude-opus-5"], "fallback: served by the fallback model");
    CHECK ([[[[m content] objectAtIndex:0] objectForKey:@"type"] isEqual:@"fallback"] && [[m replayJSON] rangeOfString:@"\"fallback\""].location != NSNotFound,
           "fallback: block kept in place for replay");
    [c appendUserText:@"next"];
    r = runTurn (c, 15, NO);
    CHECK ([r->doneInfo objectForKey:@"error"] == nil, "fallback: next turn ok");
    PCMessage *pre = [PCMessage messageWithRole:@"assistant" json:@"{\"role\":\"assistant\",\"content\":[{\"type\":\"thinking\",\"thinking\":\"\",\"signature\":\"s1\"},{\"type\":\"text\",\"text\":\"part\"},{\"type\":\"fallback\",\"from\":{\"model\":\"a\"},\"to\":{\"model\":\"b\"}},{\"type\":\"thinking\",\"thinking\":\"\",\"signature\":\"s2\"},{\"type\":\"text\",\"text\":\"rest\"}]}"];
    CHECK ([[types ([PCObjectFromJSONString ([pre replayJSON]) objectForKey:@"content"]) componentsJoinedByString:@","] isEqual:@"text,fallback,thinking,text"],
           "fallback: thinking before the boundary left out, after it kept");
}

/* a started chat moved into a project: its files go before the next message,
 * nothing already sent changes, and the queue survives a save */
static void testQueuedFiles (void) {
    PCConversation *c = newConv (@"claude-haiku-5-5");
    [c appendUserText:@"first"];
    [c appendAssistantJSON:@"{\"content\":[{\"text\":\"one\",\"type\":\"text\"}],\"role\":\"assistant\"}" meta:nil];
    NSArray *before = [PCObjectFromJSONString ([[[NSString alloc] initWithData:[c requestBodyWithMaxTokens:100] encoding:NSUTF8StringEncoding] autorelease]) objectForKey:@"messages"];
    NSDictionary *rec = D (@"file_id", @"file_q1", @"kind", @"document", @"name", @"plan.txt", nil);
    [c queueFiles:[NSArray arrayWithObject:rec]];
    CHECK ([[c fileIDsInUse] containsObject:@"file_q1"], "queued: a queued file counts as in use");
    PCConversation *c2 = [PCConversation conversationWithPlist:[c plist]];
    CHECK ([[c2 preambleFiles] count] == 1, "queued: survives save + load");
    [c2 appendUserText:@"second"];
    NSArray *after = [PCObjectFromJSONString ([[[NSString alloc] initWithData:[c2 requestBodyWithMaxTokens:100] encoding:NSUTF8StringEncoding] autorelease]) objectForKey:@"messages"];
    NSArray *uc = [[after lastObject] objectForKey:@"content"];
    CHECK ([after count] == 3 && [[after subarrayWithRange:NSMakeRange (0, 2)] isEqual:before], "queued: the history before is unchanged");
    CHECK ([uc count] == 2 && [[[uc objectAtIndex:0] objectForKey:@"type"] isEqual:@"document"] &&
           [[[[uc objectAtIndex:0] objectForKey:@"source"] objectForKey:@"file_id"] isEqual:@"file_q1"] &&
           [[[uc objectAtIndex:1] objectForKey:@"text"] isEqual:@"second"], "queued: the file goes before the next message's text");
    [c2 appendAssistantJSON:@"{\"content\":[{\"text\":\"two\",\"type\":\"text\"}],\"role\":\"assistant\"}" meta:nil];
    [c2 appendUserText:@"third"];
    NSArray *third = [PCObjectFromJSONString ([[[NSString alloc] initWithData:[c2 requestBodyWithMaxTokens:100] encoding:NSUTF8StringEncoding] autorelease]) objectForKey:@"messages"];
    CHECK ([[[third lastObject] objectForKey:@"content"] isKindOfClass:[NSArray class]] ? [[[third lastObject] objectForKey:@"content"] count] == 1 : YES,
           "queued: only once");
}

static void testUnicode (void) {
    reset ();
    PCConversation *c = newConv (@"claude-haiku-5-5");
    NSString *u = [NSString stringWithUTF8String:"Gr\xc3\xbc\xc3\x9f" "e \xe2\x80\x94 \xe6\x97\xa5\xe6\x9c\xac \xf0\x9f\x98\x80 \"quoted\" \\ end"];
    [c appendUserText:u];
    script ([NSArray arrayWithObject:D (@"chunk", INT (1), nil)]);
    Rec *r = runTurn (c, 15, NO);
    CHECK ([r->text isEqual:[@"Echo: " stringByAppendingString:u]], "unicode: non-ASCII text survives the round trip, 1-char deltas");
    [c appendUserText:u];
    r = runTurn (c, 15, NO);
    CHECK ([r->doneInfo objectForKey:@"error"] == nil, "unicode: replayed history accepted");
}

int main (int argc, char **argv) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    if (argc < 4) { fprintf (stderr, "usage: enginetest python fake-anthropic.py scratchdir\n"); return 2; }
    ppctls_global_init ();
    NSString *dir = [NSString stringWithUTF8String:argv[3]];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir attributes:nil];
    NSString *portFile = [dir stringByAppendingPathComponent:@"port"];
    unlink ([portFile fileSystemRepresentation]);
    NSTask *fake = [[NSTask alloc] init];
    [fake setLaunchPath:[NSString stringWithUTF8String:argv[1]]];
    [fake setArguments:[NSArray arrayWithObjects:[NSString stringWithUTF8String:argv[2]], portFile, @"--key", @"sk-test-key", nil]];
    [fake launch];
    int i;
    NSString *port = nil;
    for (i = 0; i < 100 && port == nil; i++) {
        usleep (100000);
        port = [NSString stringWithContentsOfFile:portFile];
    }
    if (port == nil) { fprintf (stderr, "fake API didn't start\n"); [fake terminate]; return 1; }
    base = [[NSString alloc] initWithFormat:@"http://127.0.0.1:%@", port];
    api = [[PCAPI apiWithBaseURL:base key:@"sk-test-key"] retain];
    printf ("[%s] fake API at %s\n", PPC_SLICE, [base UTF8String]);

    testJSON ();
    testModels ();
    testBasic ();
    testMultiTurn ();
    testModelSwitch ();
    testRetries ();
    testInterrupted ();
    testRefusal ();
    testTools ();
    testFallback ();
    testUnicode ();
    testQueuedFiles ();

    ctl (@"POST", @"/_ctl/quit", nil);
    [fake waitUntilExit];
    [fake release];
    printf ("%d checks, %d failed\n", checks, failures);
    [pool release];
    return failures > 0;
}
