#import "PCJSON.h"

id PCFromJSON (json_object *o) {
    if (o == NULL) return [NSNull null];
    switch (json_object_get_type (o)) {
    case json_type_string:
        return [[[NSString alloc] initWithBytes:json_object_get_string (o)
                                         length:json_object_get_string_len (o)
                                       encoding:NSUTF8StringEncoding] autorelease];
    case json_type_int: return [NSNumber numberWithLongLong:json_object_get_int64 (o)];
    case json_type_double: return [NSNumber numberWithDouble:json_object_get_double (o)];
    case json_type_boolean: return [NSNumber numberWithBool:json_object_get_boolean (o)];
    case json_type_array: {
        size_t i, n = json_object_array_length (o);
        NSMutableArray *a = [NSMutableArray arrayWithCapacity:n];
        for (i = 0; i < n; i++) [a addObject:PCFromJSON (json_object_array_get_idx (o, i))];
        return a;
    }
    case json_type_object: {
        NSMutableDictionary *d = [NSMutableDictionary dictionary];
        json_object_object_foreach (o, k, v) [d setObject:PCFromJSON (v) forKey:[NSString stringWithUTF8String:k]];
        return d;
    }
    default: return [NSNull null];
    }
}

static BOOL isBool (id n) {
    return CFGetTypeID ((CFTypeRef) n) == CFBooleanGetTypeID ();
}

json_object *PCToJSON (id obj) {
    if (obj == nil || obj == [NSNull null]) return NULL;
    if ([obj isKindOfClass:[NSString class]]) {
        NSData *d = [obj dataUsingEncoding:NSUTF8StringEncoding];
        return json_object_new_string_len ([d bytes], (int) [d length]);
    }
    if ([obj isKindOfClass:[NSNumber class]]) {
        if (isBool (obj)) return json_object_new_boolean ([obj boolValue]);
        const char *t = [obj objCType];
        if (t[0] == 'd' || t[0] == 'f') return json_object_new_double ([obj doubleValue]);
        return json_object_new_int64 ([obj longLongValue]);
    }
    if ([obj isKindOfClass:[NSArray class]]) {
        json_object *a = json_object_new_array ();
        NSEnumerator *e = [obj objectEnumerator];
        id x;
        while ((x = [e nextObject])) json_object_array_add (a, PCToJSON (x));
        return a;
    }
    if ([obj isKindOfClass:[NSDictionary class]]) {
        json_object *o = json_object_new_object ();
        NSArray *keys = [[obj allKeys] sortedArrayUsingSelector:@selector(compare:)];
        NSEnumerator *e = [keys objectEnumerator];
        NSString *k;
        while ((k = [e nextObject])) json_object_object_add (o, [k UTF8String], PCToJSON ([obj objectForKey:k]));
        return o;
    }
    if ([obj isKindOfClass:[NSData class]]) {   /* raw JSON text, inserted as-is */
        return PCParseJSON ([obj bytes], [obj length]);
    }
    return NULL;
}

NSString *PCJSONString (json_object *o) {
    size_t len = 0;
    const char *s = json_object_to_json_string_length (o, JSON_C_TO_STRING_PLAIN | JSON_C_TO_STRING_NOSLASHESCAPE, &len);
    return [[[NSString alloc] initWithBytes:s length:len encoding:NSUTF8StringEncoding] autorelease];
}

NSString *PCJSONFromObject (id obj) {
    json_object *o = PCToJSON (obj);
    NSString *s = PCJSONString (o);
    json_object_put (o);
    return s;
}

json_object *PCParseJSON (const char *bytes, size_t len) {
    json_tokener *tok = json_tokener_new ();
    json_object *o = json_tokener_parse_ex (tok, bytes, (int) len);
    enum json_tokener_error err = json_tokener_get_error (tok);
    size_t used = json_tokener_get_parse_end (tok);
    json_tokener_free (tok);
    if (o != NULL && (err != json_tokener_success || used != len)) {
        /* trailing garbage is an error, trailing whitespace isn't */
        size_t i;
        for (i = used; i < len; i++)
            if (bytes[i] != ' ' && bytes[i] != '\n' && bytes[i] != '\r' && bytes[i] != '\t') break;
        if (err != json_tokener_success || i < len) { json_object_put (o); return NULL; }
    }
    return o;
}

id PCObjectFromJSONString (NSString *s) {
    NSData *d = [s dataUsingEncoding:NSUTF8StringEncoding];
    json_object *o = PCParseJSON ([d bytes], [d length]);
    if (o == NULL && !([d length] == 4 && memcmp ([d bytes], "null", 4) == 0)) return nil;
    id r = PCFromJSON (o);
    if (o != NULL) json_object_put (o);
    return r;
}

id PCPlistSafe (id obj) {
    if ([obj isKindOfClass:[NSDictionary class]]) {
        NSMutableDictionary *d = [NSMutableDictionary dictionary];
        NSEnumerator *e = [obj keyEnumerator];
        id k;
        while ((k = [e nextObject])) {
            id v = PCPlistSafe ([obj objectForKey:k]);
            if (v != nil && [k isKindOfClass:[NSString class]]) [d setObject:v forKey:k];
        }
        return d;
    }
    if ([obj isKindOfClass:[NSArray class]]) {
        NSMutableArray *a = [NSMutableArray array];
        NSEnumerator *e = [obj objectEnumerator];
        id x;
        while ((x = [e nextObject])) { id v = PCPlistSafe (x); if (v != nil) [a addObject:v]; }
        return a;
    }
    if ([obj isKindOfClass:[NSString class]] || [obj isKindOfClass:[NSNumber class]] ||
        [obj isKindOfClass:[NSDate class]] || [obj isKindOfClass:[NSData class]]) return obj;
    return nil;
}
