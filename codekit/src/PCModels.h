/* PCModels: the models offered, their prices, and cost from usage. */
#import <Foundation/Foundation.h>

#define PC_DEFAULT_MODEL @"claude-opus-5-5"

/* Array of dictionaries: id, name, input, output, cacheWrite, cacheRead (USD per
 * million tokens), defaultEffort, fallbacks (BOOL: server-side refusal fallback). */
NSArray *PCModelList (void);
NSDictionary *PCModelInfo (NSString *ident);    /* nil if unknown */
NSString *PCModelName (NSString *ident);        /* display name, or the id */
NSArray *PCEffortLevels (void);                 /* low, medium, high, xhigh, max */
/* USD for one response's usage (input/output/cache tokens + web searches); 0 if unknown model. */
double PCCostForUsage (NSString *model, NSDictionary *usage);
/* "$0.0123" / "<$0.0001" */
NSString *PCFormatCost (double usd);
