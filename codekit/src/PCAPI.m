#import "PCAPI.h"
#import "PCJSON.h"
#include "ppctls.h"

@implementation PCAPI

+ (PCAPI *)apiWithBaseURL:(NSString *)base key:(NSString *)k {
    PCAPI *a = [[[PCAPI alloc] init] autorelease];
    while ([base hasSuffix:@"/"]) base = [base substringToIndex:[base length] - 1];
    a->baseURL = [base copy];
    a->key = [k copy];
    a->userAgent = [[NSString alloc] initWithFormat:@"CodeKit/%s (%s)", CODEKIT_VERSION, ppctls_version ()];
    return a;
}

- (void)dealloc { [baseURL release]; [key release]; [userAgent release]; [super dealloc]; }
- (NSString *)baseURL { return baseURL; }
- (NSString *)key { return key; }
- (void)setUserAgent:(NSString *)ua { if (ua != userAgent) { [userAgent release]; userAgent = [ua copy]; } }
- (NSString *)urlForPath:(NSString *)path { return [baseURL stringByAppendingString:path]; }

- (struct curl_slist *)setupCurl:(CURL *)h betas:(NSArray *)betas {
    ppctls_curl_setup (h);
    curl_easy_setopt (h, CURLOPT_USERAGENT, [userAgent UTF8String]);
    curl_easy_setopt (h, CURLOPT_NOSIGNAL, 1L);
    curl_easy_setopt (h, CURLOPT_CONNECTTIMEOUT, 30L);
    curl_easy_setopt (h, CURLOPT_FOLLOWLOCATION, 0L);   /* the key never follows a redirect */
    curl_easy_setopt (h, CURLOPT_TCP_KEEPALIVE, 1L);
    struct curl_slist *hd = NULL;
    NSString *k = [@"x-api-key: " stringByAppendingString:key != nil ? key : @""];
    hd = curl_slist_append (hd, [k UTF8String]);
    hd = curl_slist_append (hd, "anthropic-version: " PC_API_VERSION);
    if ([betas count] > 0)
        hd = curl_slist_append (hd, [[@"anthropic-beta: " stringByAppendingString:[betas componentsJoinedByString:@","]] UTF8String]);
    return hd;
}
@end

NSDictionary *PCAPIErrorFromBody (NSData *body) {
    if ([body length] == 0) return nil;
    json_object *o = PCParseJSON ([body bytes], [body length]);
    if (o == NULL) return nil;
    NSDictionary *d = PCFromJSON (o);
    json_object_put (o);
    NSDictionary *err = [d isKindOfClass:[NSDictionary class]] ? [d objectForKey:@"error"] : nil;
    if (![err isKindOfClass:[NSDictionary class]]) return nil;
    NSMutableDictionary *r = [NSMutableDictionary dictionary];
    if ([[err objectForKey:@"type"] isKindOfClass:[NSString class]]) [r setObject:[err objectForKey:@"type"] forKey:@"type"];
    if ([[err objectForKey:@"message"] isKindOfClass:[NSString class]]) [r setObject:[err objectForKey:@"message"] forKey:@"message"];
    return r;
}

NSString *PCAPIErrorText (long status, NSString *type, NSString *message) {
    NSString *what;
    if (status == 401 || [type isEqualToString:@"authentication_error"])
        what = @"The API key was refused. Check it in Preferences.";
    else if (status == 402 || [type isEqualToString:@"billing_error"])
        what = @"The API account has a billing problem (out of credit?).";
    else if (status == 403 || [type isEqualToString:@"permission_error"])
        what = @"This API key isn't allowed to do that.";
    else if (status == 404 || [type isEqualToString:@"not_found_error"])
        what = @"Not found (is the model name right?).";
    else if (status == 413 || [type isEqualToString:@"request_too_large"])
        what = @"The conversation is too large to send.";
    else if (status == 429 || [type isEqualToString:@"rate_limit_error"])
        what = @"Rate limited by the API. Try again in a moment.";
    else if (status == 529 || [type isEqualToString:@"overloaded_error"])
        what = @"The API is overloaded right now. Try again in a moment.";
    else if (status >= 500 || [type isEqualToString:@"api_error"])
        what = @"The API had an internal error. Try again.";
    else if (status == 400 || [type isEqualToString:@"invalid_request_error"])
        what = @"The API rejected the request.";
    else
        what = status > 0 ? [NSString stringWithFormat:@"API error %ld.", status] : @"API error.";
    if ([message length] > 0) return [NSString stringWithFormat:@"%@ (%@)", what, message];
    return what;
}

BOOL PCAPIRetryable (long status, NSString *type) {
    if (status == 408 || status == 409 || status == 429 || status >= 500) return YES;
    return [type isEqualToString:@"overloaded_error"] || [type isEqualToString:@"api_error"] ||
           [type isEqualToString:@"rate_limit_error"];
}
