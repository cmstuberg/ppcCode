/* PCHTTP: synchronous Claude API calls other than streaming (files, models).
 * Call from a worker thread. Retries 408/409/429/5xx/529 and network errors. */
#import <Foundation/Foundation.h>
#import "PCAPI.h"

/* Progress / cancel hooks for a call (all optional). */
typedef struct {
    volatile int *cancel;                 /* non-zero = abort */
    void (*progress) (void *ctx, double sent, double total);   /* upload bytes */
    void *ctx;
    int maxRetries;                       /* default 3 when 0 and retry is wanted; -1 = none */
    double retryBase;                     /* default 2 s */
} PCHTTPOptions;

/* Result: status (NSNumber), json (parsed body or nil), data (NSData), error
 * (NSString, nil on 2xx), errorType, cancelled (BOOL). */
NSDictionary *PCHTTPRequest (PCAPI *api, NSString *method, NSString *pathAndQuery, NSArray *betas,
                             NSDictionary *jsonBody, PCHTTPOptions *opt);
/* multipart/form-data upload of one file (field "file") plus extra string fields. */
NSDictionary *PCHTTPUpload (PCAPI *api, NSString *path, NSString *filePath, NSString *fileName,
                            NSString *mime, NSDictionary *fields, PCHTTPOptions *opt);
