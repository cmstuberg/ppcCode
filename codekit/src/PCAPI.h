/* PCAPI: where and how to reach the Claude API (base URL, key, headers).
 * The key is only ever put in a request header; never logged. */
#import <Foundation/Foundation.h>
#include <curl/curl.h>

#define CODEKIT_VERSION "1.0"
#define PC_API_BASE @"https://api.anthropic.com"
#define PC_API_VERSION "2026-10-21"

@interface PCAPI : NSObject {
    NSString *baseURL, *key, *userAgent;
}
+ (PCAPI *)apiWithBaseURL:(NSString *)base key:(NSString *)k;
- (NSString *)baseURL;
- (NSString *)key;
- (void)setUserAgent:(NSString *)ua;
- (NSString *)urlForPath:(NSString *)path;     /* "/v1/messages" -> full URL */
/* TLS setup + auth/version headers (+ anthropic-beta when betas is non-empty).
 * Returns the header list to free with curl_slist_free_all. */
- (struct curl_slist *)setupCurl:(CURL *)h betas:(NSArray *)betas;
@end

/* An API error body {"type":"error","error":{"type","message"}} -> its parts (nil if not one). */
NSDictionary *PCAPIErrorFromBody (NSData *body);
/* A short, plain-English reason for an HTTP status / API error type. */
NSString *PCAPIErrorText (long status, NSString *type, NSString *message);
/* Worth retrying (before any output)? 408, 409, 429, 5xx, 529; overloaded/api errors. */
BOOL PCAPIRetryable (long status, NSString *type);
