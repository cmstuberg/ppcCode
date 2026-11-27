#import "PCModels.h"

static NSDictionary *model (NSString *ident, NSString *name, double in, double out, double cw, double cr,
                            NSString *effort, BOOL fb) {
    return [NSDictionary dictionaryWithObjectsAndKeys:ident, @"id", name, @"name",
            [NSNumber numberWithDouble:in], @"input", [NSNumber numberWithDouble:out], @"output",
            [NSNumber numberWithDouble:cw], @"cacheWrite", [NSNumber numberWithDouble:cr], @"cacheRead",
            effort, @"defaultEffort", [NSNumber numberWithBool:fb], @"fallbacks", nil];
}

NSArray *PCModelList (void) {
    static NSArray *list = nil;
    if (list == nil) {
        /* list prices (Claude API, 2026-11); cache write = 5-minute write (1.25x input) */
        list = [[NSArray alloc] initWithObjects:
            model (@"claude-opus-5-5", @"Claude Opus 5.5", 4.00, 20.00, 5.00, 0.20, @"medium", YES),
            model (@"claude-sonnet-5-5", @"Claude Sonnet 5.5", 2.00, 10.00, 2.50, 0.10, @"medium", YES),
            model (@"claude-haiku-5-5", @"Claude Haiku 5.5", 0.10, 0.50, 0.125, 0.01, @"medium", NO),
            nil];
    }
    return list;
}

NSDictionary *PCModelInfo (NSString *ident) {
    NSEnumerator *e = [PCModelList () objectEnumerator];
    NSDictionary *m;
    while ((m = [e nextObject])) if ([[m objectForKey:@"id"] isEqualToString:ident]) return m;
    return nil;
}

NSString *PCModelName (NSString *ident) {
    NSDictionary *m = PCModelInfo (ident);
    return m != nil ? [m objectForKey:@"name"] : ident;
}

NSArray *PCEffortLevels (void) {
    return [NSArray arrayWithObjects:@"low", @"medium", @"high", @"xhigh", @"max", nil];
}

static double num (NSDictionary *d, NSString *k) {
    id v = [d objectForKey:k];
    return [v isKindOfClass:[NSNumber class]] ? [v doubleValue] : 0;
}

double PCCostForUsage (NSString *ident, NSDictionary *usage) {
    NSDictionary *m = PCModelInfo (ident);
    if (m == nil || ![usage isKindOfClass:[NSDictionary class]]) return 0;
    double in = num (usage, @"input_tokens"), out = num (usage, @"output_tokens");
    double cw = num (usage, @"cache_creation_input_tokens"), cr = num (usage, @"cache_read_input_tokens");
    double pin = num (m, @"input"), pout = num (m, @"output");
    /* Haiku 5.5: prompts over 100K tokens cost 5x */
    if ([ident isEqualToString:@"claude-haiku-5-5"] && in + cw + cr > 100000) { pin = 0.50; pout = 2.50; }
    double usd = (in * pin + out * pout + cw * num (m, @"cacheWrite") + cr * num (m, @"cacheRead")) / 1e6;
    id stu = [usage objectForKey:@"server_tool_use"];
    if ([stu isKindOfClass:[NSDictionary class]])
        usd += num (stu, @"web_search_requests") * 0.01;   /* $10 per 1000 searches */
    return usd;
}

NSString *PCFormatCost (double usd) {
    if (usd <= 0) return @"$0";
    if (usd < 0.0001) return @"<$0.0001";
    if (usd < 1) return [NSString stringWithFormat:@"$%.4f", usd];
    return [NSString stringWithFormat:@"$%.2f", usd];
}
