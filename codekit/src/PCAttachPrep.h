/* PCAttachPrep: turn a file the user picked into something the Files API takes.
 *
 *   images: PNG/JPEG/GIF/WebP as they are, unless the long edge is over
 *           PC_MAX_IMAGE_EDGE (then scaled down: less to upload, the model
 *           doesn't use more); other image formats (TIFF, BMP, PICT, PSD, JP2,
 *           ICNS...) -> PNG, or JPEG if the PNG would be big. ImageIO, no WindowServer.
 *   text:   RTF/RTFD, Word .doc, .docx/.odt (Leopard only), HTML, webarchive ->
 *           plain UTF-8 text "<name>.txt" (AppKit's NSAttributedString).
 *   PDF / plain text: as they are.
 *
 * Returns {path (the file to upload; maybe a new file in tmpDir), name, mime,
 * kind, size, sha256, pages?, converted?, note?} or nil + *error. */
#import <Foundation/Foundation.h>

#define PC_MAX_IMAGE_EDGE 2048

NSDictionary *PCPrepareAttachment (NSString *path, NSString *tmpDir, NSString **error);
