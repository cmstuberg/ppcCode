#import "PCAttachPrep.h"
#import "PCFiles.h"
#import <AppKit/AppKit.h>
#include <ApplicationServices/ApplicationServices.h>

static NSString *uniquePath (NSString *dir, NSString *name) {
    [[NSFileManager defaultManager] createDirectoryAtPath:dir attributes:nil];
    NSString *p = [dir stringByAppendingPathComponent:name];
    int i = 2;
    while ([[NSFileManager defaultManager] fileExistsAtPath:p])
        p = [dir stringByAppendingPathComponent:[NSString stringWithFormat:@"%@ %d.%@",
             [name stringByDeletingPathExtension], i++, [name pathExtension]]];
    return p;
}

static CFURLRef fileURL (NSString *p) {
    const char *fs = [p fileSystemRepresentation];
    return CFURLCreateFromFileSystemRepresentation (NULL, (const UInt8 *) fs, strlen (fs), false);
}

/* Write img as PNG or JPEG; returns NO on failure. */
static BOOL writeImage (CGImageRef img, NSString *out, BOOL jpeg) {
    CFURLRef u = fileURL (out);
    CGImageDestinationRef d = CGImageDestinationCreateWithURL (u, jpeg ? CFSTR ("public.jpeg") : CFSTR ("public.png"), 1, NULL);
    CFRelease (u);
    if (d == NULL) return NO;
    NSDictionary *props = jpeg ? [NSDictionary dictionaryWithObject:[NSNumber numberWithFloat:0.85f]
                                                             forKey:(NSString *) kCGImageDestinationLossyCompressionQuality] : nil;
    CGImageDestinationAddImage (d, img, (CFDictionaryRef) props);
    BOOL ok = CGImageDestinationFinalize (d);
    CFRelease (d);
    return ok;
}

static unsigned long long fileSize (NSString *p) {
    return [[[NSFileManager defaultManager] fileAttributesAtPath:p traverseLink:YES] fileSize];
}

/* Scale / convert an image. *mime in: current mime ("image" = needs converting). */
static NSString *prepImage (NSString *path, NSString *tmpDir, NSString **mime, NSString **note, NSString **error) {
    CFURLRef u = fileURL (path);
    CGImageSourceRef src = CGImageSourceCreateWithURL (u, NULL);
    CFRelease (u);
    if (src == NULL || CGImageSourceGetCount (src) == 0) {
        if (src) CFRelease (src);
        if ([*mime isEqual:@"image"]) { *error = @"This image can't be read on this Mac."; return nil; }
        return path;   /* e.g. WebP on 10.4: send as is */
    }
    NSDictionary *pr = [(NSDictionary *) CGImageSourceCopyPropertiesAtIndex (src, 0, NULL) autorelease];
    double w = [[pr objectForKey:(NSString *) kCGImagePropertyPixelWidth] doubleValue];
    double h = [[pr objectForKey:(NSString *) kCGImagePropertyPixelHeight] doubleValue];
    BOOL convert = [*mime isEqual:@"image"], big = MAX (w, h) > PC_MAX_IMAGE_EDGE;
    BOOL animated = [*mime isEqual:@"image/gif"] && CGImageSourceGetCount (src) > 1;
    if ((!convert && !big) || (animated && !convert) || [*mime isEqual:@"image/webp"]) { CFRelease (src); return path; }
    NSDictionary *opts = [NSDictionary dictionaryWithObjectsAndKeys:
        (id) kCFBooleanTrue, (NSString *) kCGImageSourceCreateThumbnailFromImageAlways,
        (id) kCFBooleanTrue, (NSString *) kCGImageSourceCreateThumbnailWithTransform,
        [NSNumber numberWithInt:(int) MIN (MAX (w, h), PC_MAX_IMAGE_EDGE)], (NSString *) kCGImageSourceThumbnailMaxPixelSize, nil];
    CGImageRef img = CGImageSourceCreateThumbnailAtIndex (src, 0, (CFDictionaryRef) opts);
    CFRelease (src);
    if (img == NULL) { *error = @"This image can't be converted."; return nil; }
    BOOL jpeg = [*mime isEqual:@"image/jpeg"];
    NSString *base = [[path lastPathComponent] stringByDeletingPathExtension];
    NSString *out = uniquePath (tmpDir, [base stringByAppendingPathExtension:jpeg ? @"jpg" : @"png"]);
    BOOL ok = writeImage (img, out, jpeg);
    if (ok && !jpeg && fileSize (out) > 5 * 1024 * 1024) {   /* a photo saved as PNG: JPEG instead */
        NSString *j = uniquePath (tmpDir, [base stringByAppendingPathExtension:@"jpg"]);
        if (writeImage (img, j, YES)) { [[NSFileManager defaultManager] removeFileAtPath:out handler:nil]; out = j; jpeg = YES; }
    }
    CGImageRelease (img);
    if (!ok) { *error = @"This image can't be converted."; return nil; }
    *mime = jpeg ? @"image/jpeg" : @"image/png";
    *note = big ? [NSString stringWithFormat:@"Scaled down from %.0f x %.0f", w, h]
                : [NSString stringWithFormat:@"Converted to %@", jpeg ? @"JPEG" : @"PNG"];
    return out;
}

static NSString *writeText (NSString *text, NSString *path, NSString *tmpDir, NSString **error) {
    NSString *out = uniquePath (tmpDir, [[[path lastPathComponent] stringByDeletingPathExtension] stringByAppendingPathExtension:@"txt"]);
    if (![[text dataUsingEncoding:NSUTF8StringEncoding] writeToFile:out atomically:YES]) {
        *error = @"The converted text couldn't be saved.";
        return nil;
    }
    return out;
}

/* MacRoman (what old Mac text files are) or UTF-16 with a BOM -> UTF-8. */
static NSString *prepLegacyText (NSString *path, NSString *mime, NSString *tmpDir, NSString **note, NSString **error) {
    NSData *d = [NSData dataWithContentsOfFile:path];
    BOOL u16 = [mime isEqual:@"utf16-text"];
    NSString *text = d != nil ? [[[NSString alloc] initWithData:d encoding:u16 ? NSUnicodeStringEncoding : NSMacOSRomanStringEncoding] autorelease] : nil;
    if (text == nil) { *error = @"The text file can't be read."; return nil; }
    *note = u16 ? @"Converted from UTF-16 to UTF-8" : @"Converted from Mac Roman to UTF-8";
    return writeText (text, path, tmpDir, error);
}

static NSString *prepText (NSString *path, NSString *tmpDir, NSString **note, NSString **error) {
    NSError *err = nil;
    NSDictionary *attrs = nil;
    NSAttributedString *as = [[[NSAttributedString alloc] initWithURL:[NSURL fileURLWithPath:path] options:[NSDictionary dictionary]
                                                   documentAttributes:&attrs error:&err] autorelease];
    if (as == nil) {
        NSString *ext = [[path pathExtension] lowercaseString];
        if ([ext isEqual:@"docx"] || [ext isEqual:@"odt"])
            *error = @"This Mac can't read that format (Word .docx needs Mac OS X 10.5). Save it as PDF, RTF or .doc first.";
        else
            *error = @"The document can't be read. Save it as PDF or plain text first.";
        return nil;
    }
    NSString *out = writeText ([as string], path, tmpDir, error);
    if (out == nil) return nil;
    *note = [NSString stringWithFormat:@"Converted to plain text (%@)", [[path pathExtension] uppercaseString]];
    return out;
}

NSDictionary *PCPrepareAttachment (NSString *path, NSString *tmpDir, NSString **error) {
    NSString *err = nil, *note = nil;
    NSDictionary *c = PCClassifyFile (path);
    NSString *kind = [c objectForKey:@"kind"], *mime = [c objectForKey:@"mime"], *out = path;
    if ([kind isEqual:@"unsupported"]) { if (error) *error = [c objectForKey:@"reason"]; return nil; }
    if ([kind isEqual:@"image"] || ([kind isEqual:@"convert"] && [mime isEqual:@"image"])) {
        out = prepImage (path, tmpDir, &mime, &note, &err);
        kind = @"image";
    } else if ([kind isEqual:@"convert"] && [mime hasSuffix:@"-text"]) {
        out = prepLegacyText (path, mime, tmpDir, &note, &err);
        mime = @"text/plain";
        kind = @"document";
    } else if ([kind isEqual:@"convert"]) {
        out = prepText (path, tmpDir, &note, &err);
        mime = @"text/plain";
        kind = @"document";
    }
    if (out == nil) { if (error) *error = err; return nil; }
    NSMutableDictionary *r = [NSMutableDictionary dictionary];
    NSDictionary *final = out == path ? c : PCClassifyFile (out);
    [r setObject:out forKey:@"path"];
    [r setObject:PCSafeFileName ([out lastPathComponent]) forKey:@"name"];
    [r setObject:[path lastPathComponent] forKey:@"originalName"];
    [r setObject:mime forKey:@"mime"];
    [r setObject:kind forKey:@"kind"];
    if ([final objectForKey:@"size"] != nil) [r setObject:[final objectForKey:@"size"] forKey:@"size"];
    if ([final objectForKey:@"pages"] != nil) [r setObject:[final objectForKey:@"pages"] forKey:@"pages"];
    if (out != path) [r setObject:[NSNumber numberWithBool:YES] forKey:@"converted"];
    if (note != nil) [r setObject:note forKey:@"note"];
    NSString *sha = PCSHA256File (out);
    if (sha == nil) { if (error) *error = @"The file can't be read."; return nil; }
    [r setObject:sha forKey:@"sha256"];
    [r setObject:[NSNumber numberWithDouble:PCEstimateTokens (r)] forKey:@"tokens"];
    return r;
}
