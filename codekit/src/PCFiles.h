/* PCFiles: attachments on the Claude Files API.
 *
 * Files are uploaded once and referenced by file_id in every later request, so a
 * slow connection never re-sends a PDF with each turn. PCFileStore remembers
 * uploads by SHA-256, so attaching the same file again costs nothing. */
#import <Foundation/Foundation.h>
#import "PCAPI.h"
#import "PCHTTP.h"

#define PC_MAX_FILE_BYTES (500.0 * 1024 * 1024)

/* What a local file is, from its first bytes (and extension for text):
 *   kind "image"   mime image/png|jpeg|gif|webp          -> image block
 *        "document" mime application/pdf | text/plain    -> document block
 *        "convert"  needs converting first: mime "image" (other images -> PNG), "text"
 *                   (rtf/doc/docx/html -> text), "macroman-text" / "utf16-text" (-> UTF-8)
 *        "unsupported" (with "reason")
 * Also: size (bytes), name. */
NSDictionary *PCClassifyFile (NSString *path);
/* A name the Files API accepts: 1-255 chars, no < > : " | ? * \ / or control chars. */
NSString *PCSafeFileName (NSString *name);
/* Hex SHA-256 of a file's contents, nil if unreadable. */
NSString *PCSHA256File (NSString *path);
/* Rough input tokens an attachment adds to each request (for the cost warning). */
double PCEstimateTokens (NSDictionary *record);

/* --- Files API (synchronous; call from a worker thread) --- */
/* -> file object dictionary (id, filename, mime_type, size_bytes, ...) in "json". */
NSDictionary *PCFilesUpload (PCAPI *api, NSString *path, NSString *name, NSString *mime, PCHTTPOptions *opt);
/* Every file (follows next_page), or nil + *error. */
NSArray *PCFilesListAll (PCAPI *api, int pageSize, NSString **error);
NSDictionary *PCFilesGet (PCAPI *api, NSString *fileID);
NSDictionary *PCFilesDelete (PCAPI *api, NSString *fileID);

/* --- one upload on a worker thread ---
 * Delegate gets -upload:event:info: on the main thread:
 *   "progress" {sent, total}   "finished" {record | error, cancelled} */
@interface PCUpload : NSObject {
@public
    PCAPI *api;
    NSString *path, *name, *mime;
    NSDictionary *local;    /* extra fields copied into the record (kind, sha256, pages...) */
    id delegate;
    volatile int cancelFlag;
    int maxRetries;
    double retryBase;
}
- (id)initWithAPI:(PCAPI *)a path:(NSString *)p name:(NSString *)n mime:(NSString *)m
            local:(NSDictionary *)extra delegate:(id)d;
- (void)setMaxRetries:(int)n retryBase:(double)b;
- (void)start;
- (void)cancel;
@end
@interface NSObject (PCUploadDelegate)
- (void)upload:(PCUpload *)u event:(NSString *)kind info:(NSDictionary *)info;
@end

/* --- what the app has uploaded ---
 * A record: file_id, name, kind, mime, size, sha256, uploaded (date), pages (PDF),
 * tokens (estimate). Saved as a plist. */
@interface PCFileStore : NSObject {
    NSString *path;
    NSMutableDictionary *bySHA;   /* sha256 -> record */
}
- (id)initWithPath:(NSString *)p;  /* nil path = in memory */
- (NSDictionary *)recordForSHA:(NSString *)sha;
- (NSDictionary *)recordForFileID:(NSString *)fid;
- (void)addRecord:(NSDictionary *)r;
- (void)removeFileID:(NSString *)fid;
- (NSArray *)records;
- (BOOL)save;
/* Delete (on the API and here) every stored file not in `inUse` (file_ids).
 * Returns the ids deleted; *errors gets the ones that failed. Worker thread. */
- (NSArray *)deleteUnusedExcept:(NSSet *)inUse api:(PCAPI *)api errors:(NSArray **)errors;
@end
