#import "PCHTTP.h"
#import "PCJSON.h"
#include <unistd.h>

typedef struct { PCHTTPOptions *opt; double lastReport; } ProgressCtx;

static size_t sink (char *p, size_t s, size_t n, void *ctx) { [(NSMutableData *) ctx appendBytes:p length:s * n]; return s * n; }

static int progressCb (void *ctx, curl_off_t dlt, curl_off_t dln, curl_off_t ult, curl_off_t uln) {
    ProgressCtx *pc = ctx;
    PCHTTPOptions *o = pc->opt;
    if (o == NULL) return 0;
    if (o->cancel != NULL && *o->cancel) return 1;
    double now = CFAbsoluteTimeGetCurrent ();
    if (o->progress != NULL && ult > 0 && (now - pc->lastReport >= 0.2 || uln == ult)) {
        pc->lastReport = now;
        o->progress (o->ctx, (double) uln, (double) ult);
    }
    return 0;
}

static NSDictionary *perform (PCAPI *api, NSString *method, NSString *pathAndQuery, NSArray *betas,
                              NSData *body, NSString *filePath, NSString *fileName, NSString *mime,
                              NSDictionary *fields, PCHTTPOptions *opt) {
    int attempt, maxRetries = opt != NULL && opt->maxRetries != 0 ? opt->maxRetries : 3;
    double base = opt != NULL && opt->retryBase > 0 ? opt->retryBase : 2;
    if (maxRetries < 0) maxRetries = 0;
    for (attempt = 0; ; attempt++) {
        NSMutableData *d = [NSMutableData data];
        CURL *h = curl_easy_init ();
        struct curl_slist *hd = [api setupCurl:h betas:betas];
        curl_mime *mp = NULL;
        curl_easy_setopt (h, CURLOPT_URL, [[api urlForPath:pathAndQuery] UTF8String]);
        curl_easy_setopt (h, CURLOPT_WRITEFUNCTION, sink);
        curl_easy_setopt (h, CURLOPT_WRITEDATA, d);
        ProgressCtx pc = { opt, 0 };
        curl_easy_setopt (h, CURLOPT_NOPROGRESS, 0L);
        curl_easy_setopt (h, CURLOPT_XFERINFOFUNCTION, progressCb);
        curl_easy_setopt (h, CURLOPT_XFERINFODATA, &pc);
        curl_easy_setopt (h, CURLOPT_LOW_SPEED_LIMIT, 1L);   /* fine here: nothing is streamed */
        curl_easy_setopt (h, CURLOPT_LOW_SPEED_TIME, 90L);
        if (filePath != nil) {
            mp = curl_mime_init (h);
            curl_mimepart *part = curl_mime_addpart (mp);
            curl_mime_name (part, "file");
            curl_mime_filedata (part, [filePath fileSystemRepresentation]);
            curl_mime_filename (part, [fileName UTF8String]);
            if (mime != nil) curl_mime_type (part, [mime UTF8String]);
            NSEnumerator *e = [fields keyEnumerator];
            NSString *k;
            while ((k = [e nextObject])) {
                part = curl_mime_addpart (mp);
                curl_mime_name (part, [k UTF8String]);
                curl_mime_data (part, [[[fields objectForKey:k] description] UTF8String], CURL_ZERO_TERMINATED);
            }
            curl_easy_setopt (h, CURLOPT_MIMEPOST, mp);
        } else if (body != nil) {
            hd = curl_slist_append (hd, "content-type: application/json");
            curl_easy_setopt (h, CURLOPT_POSTFIELDS, [body bytes]);
            curl_easy_setopt (h, CURLOPT_POSTFIELDSIZE_LARGE, (curl_off_t) [body length]);
            curl_easy_setopt (h, CURLOPT_CUSTOMREQUEST, [method UTF8String]);
        } else if ([method isEqualToString:@"DELETE"]) {
            curl_easy_setopt (h, CURLOPT_CUSTOMREQUEST, "DELETE");
        }
        curl_easy_setopt (h, CURLOPT_HTTPHEADER, hd);
        CURLcode rc = curl_easy_perform (h);
        long status = 0;
        curl_easy_getinfo (h, CURLINFO_RESPONSE_CODE, &status);
        curl_slist_free_all (hd);
        if (mp != NULL) curl_mime_free (mp);
        curl_easy_cleanup (h);

        NSMutableDictionary *r = [NSMutableDictionary dictionary];
        [r setObject:[NSNumber numberWithLong:status] forKey:@"status"];
        [r setObject:d forKey:@"data"];
        json_object *o = [d length] > 0 ? PCParseJSON ([d bytes], [d length]) : NULL;
        if (o != NULL) { [r setObject:PCFromJSON (o) forKey:@"json"]; json_object_put (o); }
        if (opt != NULL && opt->cancel != NULL && *opt->cancel) {
            [r setObject:[NSNumber numberWithBool:YES] forKey:@"cancelled"];
            [r setObject:@"Cancelled." forKey:@"error"];
            return r;
        }
        BOOL retry = NO;
        if (rc != CURLE_OK) {
            [r setObject:[NSString stringWithFormat:@"Network error: %s.", curl_easy_strerror (rc)] forKey:@"error"];
            retry = YES;
        } else if (status < 200 || status >= 300) {
            NSDictionary *e = PCAPIErrorFromBody (d);
            if ([e objectForKey:@"type"] != nil) [r setObject:[e objectForKey:@"type"] forKey:@"errorType"];
            if ([e objectForKey:@"message"] != nil) [r setObject:[e objectForKey:@"message"] forKey:@"errorMessage"];
            [r setObject:PCAPIErrorText (status, [e objectForKey:@"type"], [e objectForKey:@"message"]) forKey:@"error"];
            retry = PCAPIRetryable (status, [e objectForKey:@"type"]);
        } else {
            return r;
        }
        if (!retry || attempt >= maxRetries) return r;
        double end = CFAbsoluteTimeGetCurrent () + MIN (base * (1 << attempt), 30);
        while (CFAbsoluteTimeGetCurrent () < end && !(opt != NULL && opt->cancel != NULL && *opt->cancel)) usleep (50000);
    }
}

NSDictionary *PCHTTPRequest (PCAPI *api, NSString *method, NSString *pathAndQuery, NSArray *betas,
                             NSDictionary *jsonBody, PCHTTPOptions *opt) {
    NSData *b = jsonBody != nil ? [PCJSONFromObject (jsonBody) dataUsingEncoding:NSUTF8StringEncoding] : nil;
    return perform (api, method, pathAndQuery, betas, b, nil, nil, nil, nil, opt);
}

NSDictionary *PCHTTPUpload (PCAPI *api, NSString *path, NSString *filePath, NSString *fileName,
                            NSString *mime, NSDictionary *fields, PCHTTPOptions *opt) {
    return perform (api, @"POST", path, nil, nil, filePath, fileName, mime, fields, opt);
}
