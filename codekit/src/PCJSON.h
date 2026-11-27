/* PCJSON: json-c <-> Foundation, and compact serialization.
 *
 * Serialization is deterministic: dictionary keys are written sorted, so the
 * same Foundation tree always gives the same bytes (the API binds thinking
 * blocks to the exact conversation, so history must never change shape). */
#import <Foundation/Foundation.h>
#include <json.h>

/* Foundation tree from json-c (NSString, NSNumber, NSArray, NSDictionary, NSNull). */
id PCFromJSON (json_object *o);
/* json-c tree (new reference) from Foundation; bools stay bools. Keys sorted. */
json_object *PCToJSON (id obj);
/* Compact JSON text, UTF-8, "/" not escaped. */
NSString *PCJSONString (json_object *o);
/* Foundation -> compact JSON text (sorted keys). */
NSString *PCJSONFromObject (id obj);
/* Parse a complete JSON document; NULL (and nothing allocated) on error. */
json_object *PCParseJSON (const char *bytes, size_t len);
/* Parse JSON text to Foundation; nil on error. */
id PCObjectFromJSONString (NSString *s);
/* A copy safe for property lists: NSNull and other non-plist values removed. */
id PCPlistSafe (id obj);
