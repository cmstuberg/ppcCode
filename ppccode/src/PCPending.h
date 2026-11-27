/* PCPending: an attachment on its way: prepare (convert / scale) on a worker
 * thread, reuse an earlier upload of the same bytes, else upload with progress.
 * Delegate: -pendingChanged:(PCPending *) on the main thread. */
#import <Foundation/Foundation.h>
#import "PCFiles.h"
#import "PCLibrary.h"

typedef enum { PCPendingPreparing, PCPendingUploading, PCPendingReady, PCPendingFailed } PCPendingState;

@interface PCPending : NSObject {
    NSString *path, *error;
    PCPendingState state;
    double progress;
    NSDictionary *prepared, *record;
    PCUpload *upload;
    PCLibrary *library;
    PCAPI *api;
    id delegate;
    BOOL reused;
}
- (id)initWithPath:(NSString *)p library:(PCLibrary *)l api:(PCAPI *)a delegate:(id)d;
/* already uploaded (e.g. from an edited message) */
- (id)initWithRecord:(NSDictionary *)r delegate:(id)d;
- (void)start;
- (void)cancel;
- (PCPendingState)state;
- (double)progress;
- (NSString *)error;
- (NSString *)name;
- (NSString *)note;        /* "Scaled down from ...", "Converted to plain text" */
- (NSDictionary *)record;  /* when ready */
- (BOOL)reused;            /* the same bytes were uploaded before: no upload */
- (NSString *)label;       /* for the attachment strip */
@end
@interface NSObject (PCPendingDelegate)
- (void)pendingChanged:(PCPending *)p;
@end
