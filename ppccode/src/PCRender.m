#import "PCRender.h"
#import "PCClientTools.h"
#import "PCSSH.h"
#import "PCModels.h"
#include <md4c.h>
#include <md4c-html.h>

NSString *PCHTMLEscape (NSString *s) {
    if (s == nil) return @"";
    NSMutableString *o = [NSMutableString stringWithCapacity:[s length] + 16];
    unsigned i, n = [s length];
    for (i = 0; i < n; i++) {
        unichar c = [s characterAtIndex:i];
        switch (c) {
        case '&': [o appendString:@"&amp;"]; break;
        case '<': [o appendString:@"&lt;"]; break;
        case '>': [o appendString:@"&gt;"]; break;
        case '"': [o appendString:@"&quot;"]; break;
        case '\'': [o appendString:@"&#39;"]; break;
        default: [o appendString:[NSString stringWithCharacters:&c length:1]];
        }
    }
    return o;
}

static NSString *textWithBreaks (NSString *s) {
    NSArray *lines = [PCHTMLEscape (s) componentsSeparatedByString:@"\n"];
    return [lines componentsJoinedByString:@"<br>"];
}

static void htmlOut (const MD_CHAR *t, MD_SIZE n, void *ud) { [(NSMutableData *) ud appendBytes:t length:n]; }

/* collect code block texts */
typedef struct { NSMutableArray *blocks; NSMutableData *cur; } CodeCtx;
static int codeEnterCb (MD_BLOCKTYPE t, void *d, void *ud) { CodeCtx *c = ud; if (t == MD_BLOCK_CODE) c->cur = [NSMutableData data]; return 0; }
static int codeLeaveCb (MD_BLOCKTYPE t, void *d, void *ud) {
    CodeCtx *c = ud;
    if (t == MD_BLOCK_CODE && c->cur != nil) {
        NSString *s = [[[NSString alloc] initWithData:c->cur encoding:NSUTF8StringEncoding] autorelease];
        [c->blocks addObject:s != nil ? s : @""];
        c->cur = nil;
    }
    return 0;
}
static int codeSpanCb (MD_SPANTYPE t, void *d, void *ud) { return 0; }
static int codeTextCb (MD_TEXTTYPE t, const MD_CHAR *s, MD_SIZE n, void *ud) {
    CodeCtx *c = ud;
    if (c->cur != nil) [c->cur appendBytes:s length:n];
    return 0;
}

#define PC_MD_FLAGS (MD_DIALECT_GITHUB | MD_FLAG_NOHTML)

NSString *PCMarkdownToHTML (NSString *md, NSString *msgKey, NSArray **codeBlocks) {
    NSData *in = [md dataUsingEncoding:NSUTF8StringEncoding];
    NSMutableData *out = [NSMutableData dataWithCapacity:[in length] * 2 + 64];
    md_html ([in bytes], (MD_SIZE) [in length], htmlOut, out, PC_MD_FLAGS, 0);
    NSString *html = [[[NSString alloc] initWithData:out encoding:NSUTF8StringEncoding] autorelease];
    if (html == nil) html = textWithBreaks (md);
    /* code blocks: a Copy link above each */
    NSMutableString *h = [NSMutableString stringWithCapacity:[html length] + 128];
    NSRange r, from = NSMakeRange (0, [html length]);
    int n = 0;
    while ((r = [html rangeOfString:@"<pre><code" options:0 range:from]).location != NSNotFound) {
        [h appendString:[html substringWithRange:NSMakeRange (from.location, r.location - from.location)]];
        [h appendFormat:@"<div class=\"code\"><div class=\"codebar\"><a href=\"ppccode:copy/%@/%d\">Copy</a></div><pre><code", msgKey, n++];
        unsigned next = NSMaxRange (r);
        NSRange e = [html rangeOfString:@"</code></pre>" options:0 range:NSMakeRange (next, [html length] - next)];
        if (e.location == NSNotFound) { from = NSMakeRange (next, [html length] - next); break; }
        [h appendString:[html substringWithRange:NSMakeRange (next, NSMaxRange (e) - next)]];
        [h appendString:@"</div>"];
        from = NSMakeRange (NSMaxRange (e), [html length] - NSMaxRange (e));
    }
    [h appendString:[html substringWithRange:from]];
    /* images: remote loads are blocked anyway, so show them as links */
    NSRange ir;
    while ((ir = [h rangeOfString:@"<img src=\""]).location != NSNotFound) {
        unsigned s0 = NSMaxRange (ir);
        NSRange q = [h rangeOfString:@"\"" options:0 range:NSMakeRange (s0, [h length] - s0)];
        NSRange end = [h rangeOfString:@">" options:0 range:NSMakeRange (s0, [h length] - s0)];
        if (q.location == NSNotFound || end.location == NSNotFound) break;
        NSString *src = [h substringWithRange:NSMakeRange (s0, q.location - s0)];
        NSString *alt = @"";
        NSRange a = [h rangeOfString:@"alt=\"" options:0 range:NSMakeRange (s0, end.location - s0)];
        if (a.location != NSNotFound) {
            NSRange aq = [h rangeOfString:@"\"" options:0 range:NSMakeRange (NSMaxRange (a), end.location - NSMaxRange (a))];
            if (aq.location != NSNotFound) alt = [h substringWithRange:NSMakeRange (NSMaxRange (a), aq.location - NSMaxRange (a))];
        }
        NSString *link = [NSString stringWithFormat:@"<a href=\"%@\">[image%@%@]</a>", src, [alt length] ? @": " : @"", alt];
        [h replaceCharactersInRange:NSMakeRange (ir.location, NSMaxRange (end) - ir.location) withString:link];
    }
    if (codeBlocks != NULL) {
        CodeCtx c = { [NSMutableArray array], nil };
        MD_PARSER p = { 0, PC_MD_FLAGS, codeEnterCb, codeLeaveCb, codeSpanCb, codeSpanCb, codeTextCb, NULL, NULL };
        md_parse ([in bytes], (MD_SIZE) [in length], &p, &c);
        *codeBlocks = c.blocks;
    }
    return h;
}

NSString *PCChatPageHTML (void) {
    return @"<!DOCTYPE html><html><head><meta http-equiv=\"Content-Type\" content=\"text/html; charset=utf-8\"><style>"
    "body{font:13px 'Lucida Grande',Helvetica,sans-serif;color:#1d1d1f;background:#fff;margin:0;padding:12px 16px 4px 16px;}"
    ".msg{margin:0 0 14px 0;line-height:1.45;}"
    ".user{background:#eef3fb;border:1px solid #d3deef;padding:8px 11px;margin-left:48px;-webkit-border-radius:8px;}"
    ".assistant{padding:2px 2px;}"
    ".who{font-size:11px;color:#8a8a8e;margin-bottom:3px;}"
    ".assistant p,.assistant ul,.assistant ol,.assistant table,.assistant blockquote{margin:0 0 8px 0;}"
    ".assistant h1,.assistant h2,.assistant h3,.assistant h4{margin:12px 0 6px 0;line-height:1.25;}"
    ".assistant h1{font-size:18px;}.assistant h2{font-size:16px;}.assistant h3{font-size:14px;}.assistant h4{font-size:13px;}"
    "code{font:11px Monaco,monospace;background:#f2f2f4;padding:1px 3px;}"
    ".code{margin:0 0 8px 0;border:1px solid #dedee3;background:#f7f7f9;}"
    ".codebar{text-align:right;font-size:10px;padding:2px 6px;border-bottom:1px solid #e6e6ea;background:#efeff2;}"
    "pre{margin:0;padding:7px 9px;overflow:auto;}pre code{background:none;padding:0;}"
    "table{border-collapse:collapse;}th,td{border:1px solid #d6d6dc;padding:3px 7px;}th{background:#f2f2f5;}"
    "blockquote{border-left:3px solid #d6d6dc;padding-left:9px;color:#555;}"
    "a{color:#2a62bc;text-decoration:none;}"
    ".think{margin:0 0 8px 0;font-size:12px;color:#6e6e73;}"
    ".think a:before{content:'\\25B8  ';}.think.open a:before{content:'\\25BE  ';}"
    ".think .tbody{display:none;border-left:2px solid #dcdce2;padding:2px 0 2px 9px;margin-top:3px;}"
    ".think.open .tbody{display:block;}"
    ".tool{font-size:12px;color:#6e6e73;margin:0 0 6px 0;}"
    ".results{font-size:11px;margin:0 0 8px 12px;}"
    ".tres{font-size:11px;color:#6e6e73;margin:-3px 0 8px 14px;}"
    ".tres .tbody{font:10px Monaco,monospace;white-space:pre-wrap;color:#444;max-height:none;}"
    ".tres .warn{font-size:11px;}"
    ".note{font-size:11px;color:#8a8a8e;text-align:center;margin:6px 0 12px 0;}"
    ".foot{font-size:11px;color:#9a9a9f;margin-top:2px;}"
    ".foot a{margin-left:8px;}"
    ".warn{color:#b3261e;}"
    ".chips{margin-bottom:5px;}"
    ".chip{display:inline-block;font-size:11px;background:#fff;border:1px solid #cfd8e8;padding:1px 6px;margin:0 4px 3px 0;-webkit-border-radius:4px;}"
    ".sources{font-size:11px;color:#6e6e73;margin-top:4px;}"
    ".status{font-size:12px;color:#8a8a8e;font-style:italic;}"
    ".empty{color:#9a9a9f;text-align:center;margin-top:90px;font-size:14px;}"
    "sup{font-size:9px;}"
    "</style></head><body><div id=\"msgs\"></div><div id=\"live\"></div><div id=\"end\"></div></body></html>";
}

static NSString *str (id v) { return [v isKindOfClass:[NSString class]] ? v : nil; }

/* content blocks -> HTML (shared by stored and live replies) */
static NSString *renderBlocks (NSArray *blocks, NSString *key, NSSet *open, BOOL live, NSMutableDictionary *codes) {
    NSMutableString *h = [NSMutableString string];
    NSMutableArray *sources = [NSMutableArray array];
    unsigned i;
    for (i = 0; i < [blocks count]; i++) {
        NSDictionary *b = [blocks objectAtIndex:i];
        if (![b isKindOfClass:[NSDictionary class]]) continue;
        NSString *t = str ([b objectForKey:@"type"]);
        if ([t isEqual:@"thinking"]) {
            NSString *th = str ([b objectForKey:@"thinking"]);
            if ([th length] == 0) continue;
            NSString *tid = [NSString stringWithFormat:@"%@-%u", key, i];
            [h appendFormat:@"<div class=\"think%@\" id=\"t-%@\"><a href=\"ppccode:toggle/%@\">Thinking</a><div class=\"tbody\">%@</div></div>",
             [open containsObject:tid] ? @" open" : @"", tid, tid, textWithBreaks (th)];
        } else if ([t isEqual:@"text"]) {
            NSArray *cb = nil;
            NSString *key2 = [NSString stringWithFormat:@"%@.%u", key, i];
            NSMutableString *th = [NSMutableString stringWithString:PCMarkdownToHTML (str ([b objectForKey:@"text"]) ?: @"", key2, &cb)];
            if ([cb count] > 0) [codes setObject:cb forKey:key2];
            NSArray *cits = [b objectForKey:@"citations"];
            if ([cits isKindOfClass:[NSArray class]] && [cits count] > 0) {
                NSMutableString *sup = [NSMutableString string];
                NSEnumerator *e = [cits objectEnumerator];
                NSDictionary *c;
                while ((c = [e nextObject])) {
                    NSString *url = str ([c objectForKey:@"url"]);
                    if (url == nil) continue;
                    unsigned k = [sources indexOfObject:url];
                    if (k == NSNotFound) { [sources addObject:url]; k = [sources count] - 1; }
                    [sup appendFormat:@"<a href=\"%@\">[%u]</a>", PCHTMLEscape (url), k + 1];
                }
                if ([sup length] > 0) {   /* inside the last paragraph, not on a line of its own */
                    NSString *tag = [NSString stringWithFormat:@"<sup>%@</sup>", sup];
                    NSRange lp = [th rangeOfString:@"</p>" options:NSBackwardsSearch];
                    if (lp.location != NSNotFound && [[[th substringFromIndex:NSMaxRange (lp)] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] length] == 0)
                        [th insertString:tag atIndex:lp.location];
                    else [th appendString:tag];
                }
            }
            [h appendString:th];
        } else if ([t isEqual:@"server_tool_use"]) {
            NSDictionary *in = [b objectForKey:@"input"];
            NSString *name = str ([b objectForKey:@"name"]);
            if ([name isEqual:@"web_search"])
                [h appendFormat:@"<div class=\"tool\">Searched the web for &ldquo;%@&rdquo;</div>",
                 PCHTMLEscape ([in isKindOfClass:[NSDictionary class]] ? str ([in objectForKey:@"query"]) : (live ? @"..." : @""))];
            else if ([name isEqual:@"web_fetch"])
                [h appendFormat:@"<div class=\"tool\">Read %@</div>",
                 PCHTMLEscape ([in isKindOfClass:[NSDictionary class]] ? str ([in objectForKey:@"url"]) : @"a page")];
            else
                [h appendFormat:@"<div class=\"tool\">Used %@</div>", PCHTMLEscape (name)];
        } else if ([t isEqual:@"web_search_tool_result"]) {
            id c = [b objectForKey:@"content"];
            if ([c isKindOfClass:[NSArray class]]) {
                NSMutableString *r = [NSMutableString string];
                unsigned k;
                for (k = 0; k < [c count] && k < 5; k++) {
                    NSDictionary *res = [c objectAtIndex:k];
                    if (![res isKindOfClass:[NSDictionary class]]) continue;
                    [r appendFormat:@"<a href=\"%@\">%@</a><br>", PCHTMLEscape (str ([res objectForKey:@"url"])),
                     PCHTMLEscape (str ([res objectForKey:@"title"]) ?: str ([res objectForKey:@"url"]))];
                }
                if ([c count] > 5) [r appendFormat:@"and %u more", (unsigned) [c count] - 5];
                [h appendFormat:@"<div class=\"results\">%@</div>", r];
            } else if ([c isKindOfClass:[NSDictionary class]]) {
                [h appendFormat:@"<div class=\"tool warn\">The search didn't work (%@)</div>", PCHTMLEscape (str ([c objectForKey:@"error_code"]))];
            }
        } else if ([t isEqual:@"web_fetch_tool_result"]) {
            id c = [b objectForKey:@"content"];
            if ([c isKindOfClass:[NSDictionary class]] && [c objectForKey:@"error_code"] != nil)
                [h appendFormat:@"<div class=\"tool warn\">The page couldn't be read (%@)</div>", PCHTMLEscape (str ([c objectForKey:@"error_code"]))];
        } else if ([t isEqual:@"tool_use"]) {
            /* a client tool (shared folders); while streaming its input may be incomplete */
            [h appendFormat:@"<div class=\"tool\">&#9656; %@</div>",
             PCHTMLEscape (live && [[b objectForKey:@"input"] count] == 0 ? @"Using a tool..." : PCToolUseSummary (b))];
        } else if ([t isEqual:@"fallback"]) {
            NSString *from = str ([[b objectForKey:@"from"] objectForKey:@"model"]), *to = str ([[b objectForKey:@"to"] objectForKey:@"model"]);
            [h appendFormat:@"<div class=\"note\">%@ declined this request; %@ answered instead.</div>",
             PCHTMLEscape (PCModelName (from)), PCHTMLEscape (PCModelName (to))];
        }
    }
    if ([sources count] > 0) {
        NSMutableString *s = [NSMutableString stringWithString:@"<div class=\"sources\">Sources: "];
        unsigned k;
        for (k = 0; k < [sources count]; k++)
            [s appendFormat:@"%@<a href=\"%@\">[%u] %@</a>", k ? @" &middot; " : @"", PCHTMLEscape ([sources objectAtIndex:k]), k + 1,
             PCHTMLEscape ([[NSURL URLWithString:[sources objectAtIndex:k]] host] ?: [sources objectAtIndex:k])];
        [s appendString:@"</div>"];
        [h appendString:s];
    }
    return h;
}

static NSString *stopNote (NSDictionary *meta) {
    NSString *stop = str ([meta objectForKey:@"stopReason"]);
    if ([meta objectForKey:@"error"] != nil)
        return [NSString stringWithFormat:@"<span class=\"warn\">Cut off: %@</span>", PCHTMLEscape ([meta objectForKey:@"error"])];
    if ([[meta objectForKey:@"cancelled"] boolValue]) return @"Stopped";
    if ([stop isEqual:@"refusal"]) {
        NSString *cat = str ([[meta objectForKey:@"stopDetails"] objectForKey:@"category"]);
        return [NSString stringWithFormat:@"<span class=\"warn\">Claude declined this request%@.</span>",
                cat != nil ? [NSString stringWithFormat:@" (%@)", PCHTMLEscape (cat)] : @""];
    }
    if ([stop isEqual:@"max_tokens"]) return @"<span class=\"warn\">Stopped at the length limit</span>";
    return nil;
}

NSString *PCRenderMessage (PCMessage *m, NSDictionary *opts, NSMutableDictionary *codes) {
    NSString *role = [m role];
    int index = [[opts objectForKey:@"index"] intValue];
    BOOL busy = [[opts objectForKey:@"busy"] boolValue];
    NSString *key = [NSString stringWithFormat:@"%d", index];
    if ([role isEqual:@"system"]) {
        NSMutableArray *lines = [NSMutableArray array];
        NSArray *fs = [[m meta] objectForKey:@"folders"];
        if (fs != nil) {
            if ([fs count] == 0) [lines addObject:@"Folders are no longer shared with Claude in this chat."];
            else {
                NSMutableArray *parts = [NSMutableArray array];
                NSEnumerator *e = [fs objectEnumerator];
                NSDictionary *f;
                while ((f = [e nextObject])) {
                    NSString *c = [f objectForKey:@"commands"];
                    NSString *fp = [f objectForKey:@"path"], *spec = nil;
                    NSString *nm = [fp hasPrefix:@"ssh://"] && PCSplitRemote (fp, &spec, NULL) ? [NSString stringWithFormat:@"%@ on %@", [fp lastPathComponent], spec] : [fp lastPathComponent];
                    [parts addObject:[NSString stringWithFormat:@"%@ (%@%@)", PCHTMLEscape (nm),
                        [[f objectForKey:@"write"] boolValue] ? @"read &amp; write" : @"read only",
                        [c isEqual:@"Never"] ? @"" : ([c isEqual:@"Always"] ? @", runs commands" : @", asks before commands")]];
                }
                [lines addObject:[@"Shared with Claude from here: " stringByAppendingString:[parts componentsJoinedByString:@", "]]];
            }
        }
        if ([[m meta] objectForKey:@"instructions"] != nil || fs == nil) [lines addObject:@"The instructions for this chat changed here."];
        return [NSString stringWithFormat:@"<div class=\"note\">%@</div>", [lines componentsJoinedByString:@"<br>"]];
    }
    if ([role isEqual:@"user"] && [[[m meta] objectForKey:@"toolResults"] boolValue]) {
        /* the results of the tool calls above: a line each, output tucked away */
        NSMutableString *h = [NSMutableString stringWithFormat:@"<div class=\"tres\" id=\"m-%d\">", index];
        NSArray *rs = [m content];
        unsigned k;
        for (k = 0; k < [rs count]; k++) {
            NSDictionary *r = [rs objectAtIndex:k];
            id c = [r objectForKey:@"content"];
            NSString *out = [c isKindOfClass:[NSString class]] ? c : @"";
            if ([out length] > 20000) out = [[out substringToIndex:20000] stringByAppendingString:@"\n[...]"];
            NSString *tid = [NSString stringWithFormat:@"%d-r%u", index, k];
            NSString *label;
            if ([[r objectForKey:@"is_error"] boolValue]) {
                NSString *first = [[out componentsSeparatedByString:@"\n"] objectAtIndex:0];
                if ([first length] > 160) first = [[first substringToIndex:157] stringByAppendingString:@"..."];
                label = [NSString stringWithFormat:@"<span class=\"warn\">%@</span>", PCHTMLEscape (first)];
                if ([out length] == [first length]) { [h appendFormat:@"<div>%@</div>", label]; continue; }
            } else {
                unsigned lines = [[out componentsSeparatedByString:@"\n"] count];
                label = [NSString stringWithFormat:@"Output (%u line%@)", lines, lines == 1 ? @"" : @"s"];
            }
            [h appendFormat:@"<div class=\"think%@\" id=\"t-%@\"><a href=\"ppccode:toggle/%@\">%@</a><div class=\"tbody\">%@</div></div>",
             [[opts objectForKey:@"open"] containsObject:tid] ? @" open" : @"", tid, tid, label, PCHTMLEscape (out)];
        }
        [h appendString:@"</div>"];
        return h;
    }
    if ([role isEqual:@"user"]) {
        NSMutableString *h = [NSMutableString stringWithFormat:@"<div class=\"msg user\" id=\"m-%d\">", index];
        NSArray *att = [[m meta] objectForKey:@"attachments"];
        if ([att count] > 0) {
            [h appendString:@"<div class=\"chips\">"];
            NSEnumerator *e = [att objectEnumerator];
            NSDictionary *a;
            while ((a = [e nextObject]))
                [h appendFormat:@"<span class=\"chip\">%@ %@</span>", [[a objectForKey:@"kind"] isEqual:@"image"] ? @"&#9635;" : @"&#9636;",
                 PCHTMLEscape (str ([a objectForKey:@"name"]))];
            [h appendString:@"</div>"];
        } else {
            /* attachments added by a project / older data: count the file blocks */
            unsigned files = [[m fileIDs] count];
            if (files > 0) [h appendFormat:@"<div class=\"chips\"><span class=\"chip\">%u attached file%@</span></div>", files, files == 1 ? @"" : @"s"];
        }
        [h appendString:textWithBreaks ([m text])];
        if ([[opts objectForKey:@"lastUser"] boolValue] && !busy) [h appendString:@"<div class=\"foot\"><a href=\"ppccode:edit\">Edit</a></div>"];
        [h appendString:@"</div>"];
        return h;
    }
    NSMutableString *h = [NSMutableString stringWithFormat:@"<div class=\"msg assistant\" id=\"m-%d\">", index];
    [h appendString:renderBlocks ([m content], key, [opts objectForKey:@"open"], NO, codes)];
    NSMutableArray *foot = [NSMutableArray array];
    NSString *model = str ([[m meta] objectForKey:@"model"]);
    if (model != nil) [foot addObject:PCHTMLEscape (PCModelName (model))];
    double cost = [[[m meta] objectForKey:@"cost"] doubleValue];
    if (cost > 0) [foot addObject:PCFormatCost (cost)];
    NSString *note = stopNote ([m meta]);
    if (note != nil) [foot addObject:note];
    /* a step that only called tools: no footer of its own (the answer after it has one) */
    if ([[[m meta] objectForKey:@"stopReason"] isEqual:@"tool_use"] && note == nil) [foot removeAllObjects];
    NSMutableString *f = [NSMutableString stringWithString:[foot componentsJoinedByString:@" &middot; "]];
    if ([[opts objectForKey:@"last"] boolValue] && !busy) [f appendString:@"<a href=\"ppccode:regenerate\">Regenerate</a>"];
    if ([f length] > 0) [h appendFormat:@"<div class=\"foot\">%@</div>", f];
    [h appendString:@"</div>"];
    return h;
}

NSString *PCRenderLive (NSArray *blocks, NSString *status, NSSet *open, NSMutableDictionary *codes) {
    NSMutableString *h = [NSMutableString stringWithString:@"<div class=\"msg assistant\" id=\"m-live\">"];
    [h appendString:renderBlocks (blocks, @"live", open, YES, codes)];
    if ([status length] > 0) [h appendFormat:@"<div class=\"status\">%@</div>", PCHTMLEscape (status)];
    [h appendString:@"</div>"];
    return h;
}

NSString *PCRenderError (NSString *error) {
    return [NSString stringWithFormat:@"<div class=\"msg assistant\"><div class=\"warn\">%@</div><div class=\"foot\"><a href=\"ppccode:retry\">Try again</a></div></div>",
            PCHTMLEscape (error)];
}

NSString *PCRenderEmpty (NSString *hint) {
    return [NSString stringWithFormat:@"<div class=\"empty\">%@</div>", PCHTMLEscape (hint)];
}
