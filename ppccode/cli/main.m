/* ppccode: ppcCode in a terminal. Chat with Claude in the folder you're in, with the
 * same chats, settings, API key and shared folders as the app. It's the app's own
 * executable run with --cli (main.m), so the keychain item that trusts ppcCode trusts
 * it too; Contents/Resources/bin/ppccode (cli/ppccode.sh) and the copy Preferences
 * installs in /usr/local/bin start it that way.
 *
 *   ppccode                 chat here (this folder is shared with Claude, after asking)
 *   ppccode -p "question"   one answer, then exit ("-p -": the question from stdin)
 *   ppccode -c              continue the latest chat in this folder
 *   ppccode -r <words|id>   continue a chat by its title or id
 *   ppccode -l              list chats
 *   -m <model>  -e <effort>  --no-folder  [folder]
 *
 * Questions (sharing a folder, running a command) are read from the same input as
 * messages. Ctrl-C stops a reply; Ctrl-D (or /quit) leaves.
 * Environment: ANTHROPIC_API_KEY (instead of the keychain); NO_COLOR.
 * Tests: PPCCODE_APP_ID, PPCCODE_SUPPORT_DIR, PPCCODE_CACHE_DIR, PPCCODE_API_BASE. */
#import "CodeKit.h"
#import "PCLibrary.h"
#import "PCSettings.h"
#include "ppctls.h"
#include <stdio.h>
#include <signal.h>
#include <unistd.h>
#include <errno.h>
#include <string.h>

#ifndef PPCCODE_VERSION
#define PPCCODE_VERSION "0"
#endif
#define APP_ID @"io.github.cmstuberg.ppcCode"
#define CLAIMANT @"the ppccode command-line tool"

static volatile sig_atomic_t interrupted = 0;
static void onInt (int s) { interrupted = 1; }

static BOOL color = NO;
static const char *DIM = "", *RED = "", *BOLD = "", *OFF = "";

static void out (NSString *s) { fputs ([s UTF8String], stdout); fflush (stdout); }
static void outf (NSString *fmt, ...) {
    va_list ap; va_start (ap, fmt);
    out ([[[NSString alloc] initWithFormat:fmt arguments:ap] autorelease]);
    va_end (ap);
}
static void err (NSString *s) { fprintf (stderr, "%s%s%s\n", RED, [s UTF8String], OFF); fflush (stderr); }

/* A line of input (without its newline); nil at the end of input; @"\003" for Ctrl-C. */
static NSString *readLine (NSString *prompt) {
    if (prompt != nil) out (prompt);
    NSMutableData *d = [NSMutableData data];
    char buf[4096];
    for (;;) {
        clearerr (stdin);
        if (fgets (buf, sizeof buf, stdin) == NULL) {
            if (interrupted) { interrupted = 0; out (@"\n"); return @"\003"; }
            if ([d length] > 0) break;
            return nil;
        }
        size_t n = strlen (buf);
        [d appendBytes:buf length:n];
        if (n > 0 && buf[n - 1] == '\n') break;
    }
    NSString *s = [[[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] autorelease];
    if (s == nil) s = [[[NSString alloc] initWithData:d encoding:NSMacOSRomanStringEncoding] autorelease];
    while ([s hasSuffix:@"\n"] || [s hasSuffix:@"\r"]) s = [s substringToIndex:[s length] - 1];
    return s;
}

static int ask (NSString *prompt, NSString *choices, int def) {   /* returns the letter chosen, or def */
    NSString *a = readLine (prompt);
    if (a == nil || [a isEqual:@"\003"]) return 0;
    a = [[a stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]] lowercaseString];
    if ([a length] == 0) return def;
    unichar c = [a characterAtIndex:0];
    return [choices rangeOfString:[NSString stringWithCharacters:&c length:1]].location != NSNotFound ? c : def;
}

static NSString *firstLine (NSString *s, unsigned max) {
    NSString *f = [[s componentsSeparatedByString:@"\n"] objectAtIndex:0];
    return [f length] > max ? [[f substringToIndex:max - 3] stringByAppendingString:@"..."] : f;
}

static PCConversation *findChat (PCLibrary *lib, NSString *q);   /* below */

@interface CLI : NSObject <PCSSHPrompter> {
@public
    PCLibrary *library;
    PCAPI *api;
    PCConversation *conv;
    PCFolderAccess *access;
    PCToolSession *tools;
    NSArray *toolFolders;
    PCTurn *turn;
    NSDictionary *doneInfo;
    NSString *folder;                 /* shared from here (resolved), or nil */
    NSString *here;                   /* the folder ppccode started in (resolved) */
    NSArray *listed;                  /* the last /chats list (for /open <number>) */
    BOOL quiet, inText, inThinking, lineStarted;
}
@end

static NSString *describe (NSDictionary *s) {
    NSString *c = [s objectForKey:@"commands"];
    return [NSString stringWithFormat:@"%@ (%@, %@)", [s objectForKey:@"path"], [[s objectForKey:@"write"] boolValue] ? @"read & write" : @"read only",
            [c isEqual:@"Always"] ? @"runs commands" : ([c isEqual:@"Never"] ? @"no commands" : @"asks before commands")];
}

/* a stored message, briefly: what you said, what Claude answered, the tools it used */
static void printMessage (PCMessage *m, unsigned maxText) {
    NSString *role = [m role];
    if ([role isEqual:@"system"] || [[[m meta] objectForKey:@"toolResults"] boolValue]) return;
    if ([role isEqual:@"user"]) {
        NSString *t = [m text];
        if ([t length] > maxText) t = [[t substringToIndex:maxText] stringByAppendingString:@"..."];
        outf (@"%s> %@%s\n", BOLD, t, OFF);
        return;
    }
    NSEnumerator *e = [[m content] objectEnumerator];
    NSDictionary *b;
    while ((b = [e nextObject])) {
        NSString *type = [b objectForKey:@"type"];
        if ([type isEqual:@"text"]) {
            NSString *t = [b objectForKey:@"text"] ?: @"";
            if ([t length] > maxText) t = [[t substringToIndex:maxText] stringByAppendingString:@" [...]"];
            outf (@"%@\n", t);
        } else if ([type isEqual:@"tool_use"]) outf (@"%s  \xE2\x96\xB8 %@%s\n", DIM, PCToolUseSummary (b), OFF);
    }
}

@implementation CLI

- (void)endLine { if (lineStarted) { out (@"\n"); lineStarted = NO; } if (inThinking) { out ([NSString stringWithUTF8String:OFF]); inThinking = NO; } }

/* --- the reply as it streams --- */
- (void)turn:(PCTurn *)t event:(NSString *)kind info:(NSDictionary *)info {
    if ([kind isEqual:@"delta"]) {
        NSString *text = [info objectForKey:@"text"];
        if ([[info objectForKey:@"kind"] isEqual:@"thinking"]) {
            if (![conv showThinking] || quiet) return;
            if (!inThinking) { [self endLine]; outf (@"%sThinking: ", DIM); inThinking = YES; }
            out (text);
            lineStarted = ![text hasSuffix:@"\n"];
            return;
        }
        if (inThinking) { outf (@"%s\n", OFF); inThinking = NO; lineStarted = NO; }
        out (text);
        lineStarted = ![text hasSuffix:@"\n"];
    } else if ([kind isEqual:@"retrying"]) {
        [self endLine];
        outf (@"%s[%@ Trying again in %.0f s...]%s\n", DIM, [info objectForKey:@"reason"], MAX (1, [[info objectForKey:@"seconds"] doubleValue]), OFF);
    } else if ([kind isEqual:@"tools"]) {
        [self endLine];
        NSEnumerator *e = [[info objectForKey:@"uses"] objectEnumerator];
        NSDictionary *u;
        while ((u = [e nextObject])) outf (@"%s  \xE2\x96\xB8 %@%s\n", DIM, PCToolUseSummary (u), OFF);
    } else if ([kind isEqual:@"toolResults"]) {
        NSEnumerator *e = [[info objectForKey:@"results"] objectEnumerator];
        NSDictionary *r;
        while ((r = [e nextObject])) {
            id c = [r objectForKey:@"content"];
            NSString *s = [c isKindOfClass:[NSString class]] ? c : @"";
            if ([[r objectForKey:@"is_error"] boolValue]) outf (@"%s    %@%s\n", RED, firstLine (s, 100), OFF);
            else {
                NSString *t = [s hasSuffix:@"\n"] ? [s substringToIndex:[s length] - 1] : s;
                unsigned n = [t length] == 0 ? 0 : [[t componentsSeparatedByString:@"\n"] count];
                outf (@"%s    %u line%@ of output%s\n", DIM, n, n == 1 ? @"" : @"s", OFF);
            }
        }
    } else if ([kind isEqual:@"fileMissing"]) {
        [self endLine];
        outf (@"%s[an attachment is no longer stored; carrying on without it]%s\n", DIM, OFF);
    } else if ([kind isEqual:@"done"]) {
        [doneInfo release];
        doneInfo = [info retain];
    }
}

/* --- SSH questions (folders on other machines); from a worker thread, answered here --- */
- (BOOL)sshTrustHost:(NSString *)host keyType:(NSString *)type fingerprint:(NSString *)fp {
    [self endLine];
    outf (@"\n%sThe authenticity of %@ can't be established.%s\n%@ key fingerprint is %@.\n", BOLD, host, OFF, type, fp);
    return ask (@"Trust it and connect? (saved for next time) [y/N] ", @"yn", 'n') == 'y';
}
- (NSString *)sshSecret:(NSString *)prompt forHost:(NSString *)host {
    [self endLine];
    if (!isatty (0)) { NSString *l = readLine ([prompt stringByAppendingString:@" "]); return [l isEqual:@"\003"] ? nil : l; }
    char *pw = getpass ([[prompt stringByAppendingString:@" "] UTF8String]);
    if (pw == NULL || *pw == 0) return nil;
    NSString *r = [NSString stringWithUTF8String:pw];
    memset (pw, 0, strlen (pw));
    return r;
}

/* --- commands that need an OK --- */
- (void)toolSession:(PCToolSession *)s approve:(PCToolCall *)c {
    [self endLine];
    PCFolderGrant *g = [c grant];
    outf (@"\n%sClaude wants to run a command in %@%@:%s\n", BOLD, [c path], g == nil ? @" (outside the shared folders)" : @"", OFF);
    NSEnumerator *e = [[[c command] componentsSeparatedByString:@"\n"] objectEnumerator];
    NSString *l;
    BOOL first = YES;
    while ((l = [e nextObject])) { outf (@"  %@ %@\n", first ? @"$" : @">", l); first = NO; }
    int a = ask (g != nil ? [NSString stringWithFormat:@"Run it? [y]es / [n]o / [a]lways in %@: ", [g name]] : @"Run it? [y]es / [n]o: ",
                 g != nil ? @"yna" : @"yn", 'n');
    if (a == 'a' && g != nil) {
        [g setCommands:PCCommandsAlways];
        [access save];
        outf (@"%sCommands in %@ now run without asking (change it in ppcCode > Chat > Shared Folders).%s\n", DIM, [g name], OFF);
    }
    [s answer:c allow:a == 'y' || a == 'a'];
}

/* --- sending --- */
- (BOOL)runTurn {
    NSString *who = [library claimantOf:conv];
    if (who != nil && ![who isEqual:CLAIMANT]) {
        err ([NSString stringWithFormat:@"This chat is busy in %@: try again when its reply is done.", who]);
        return NO;
    }
    [library claim:conv by:CLAIMANT];
    [doneInfo release]; doneInfo = nil;
    turn = [[PCTurn alloc] initWithAPI:api conversation:conv delegate:self];
    NSArray *fs = [conv folderPaths];
    if ([fs count] > 0 || [[conv activeClientTools] count] > 0) {
        if (tools == nil || ![fs isEqual:toolFolders]) {
            PCClientTools *ct = [[[PCClientTools alloc] initWithAccess:access folders:fs] autorelease];
            [ct setBackupDir:[library backupsDir]];
            [tools release];
            tools = [[PCToolSession alloc] initWithTools:ct approver:self];
            [toolFolders release];
            toolFolders = [fs copy];
        }
        [turn setToolHandler:tools];
    }
    inText = inThinking = lineStarted = NO;
    interrupted = 0;
    [turn start];
    while (doneInfo == nil) {
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
        if (interrupted) { interrupted = 0; [turn cancel]; }
    }
    [turn release];
    turn = nil;
    [self endLine];
    [library save:conv];
    NSString *e = [doneInfo objectForKey:@"error"];
    if (e != nil) { err ([@"Error: " stringByAppendingString:e]); return NO; }
    if ([[doneInfo objectForKey:@"cancelled"] boolValue]) { outf (@"%sStopped.%s\n", DIM, OFF); return YES; }
    if ([[doneInfo objectForKey:@"stopReason"] isEqual:@"refusal"]) err (@"Claude declined this request.");
    if (!quiet) outf (@"%s(%@ \xC2\xB7 %@)%s\n", DIM, PCModelName ([conv model]), PCFormatCost ([[doneInfo objectForKey:@"cost"] doubleValue]), OFF);
    return YES;
}

- (BOOL)send:(NSString *)text {
    [library applyProjectFolders:conv];   /* settings changed meanwhile, the project's folders: Claude hears now */
    if (![conv isLocked] && ![[[conv extra] objectForKey:@"customTitle"] boolValue]) {
        NSString *t = firstLine (text, 60);
        if ([t length] > 0) [conv setTitle:t];
    }
    [conv appendUserText:text];
    [library save:conv];
    return [self runTurn];
}

/* --- this folder --- */
- (void)shareFolder:(NSString *)path {
    PCFolderGrant *g = [access grantForFolder:path];
    if (g == nil) {
        outf (@"%sShare %@ with Claude?%s Claude can read everything in it.\n", BOLD, path, OFF);
        if (ask (@"Share it? [Y/n] ", @"yn", 'y') != 'y') { outf (@"%sNot shared: Claude can't see your files in this chat.%s\n", DIM, OFF); return; }
        BOOL w = ask (@"Let Claude change files in it? [Y/n] ", @"yn", 'y') == 'y';
        int c = ask (@"Shell commands: [a]sk me each time / al[w]ays allow / [n]ever? [a] ", @"awn", 'a');
        g = [access grantFolder:path write:w commands:c == 'w' ? PCCommandsAlways : (c == 'n' ? PCCommandsNever : PCCommandsAsk)];
        [access save];
        if (g == nil) { err (@"That folder can't be shared."); return; }
    }
    folder = [[g path] copy];
    NSMutableArray *ps = [NSMutableArray arrayWithArray:[conv folderPaths]];
    if (![ps containsObject:folder]) [ps addObject:folder];
    [conv setFolders:[library folderStatesFor:ps]];
}

/* chats, newest first: those with these words in their title (all with none) */
- (NSArray *)chatsMatching:(NSString *)words {
    NSMutableArray *a = [NSMutableArray array];
    NSEnumerator *e = [[library conversations] objectEnumerator];
    PCConversation *c;
    while ((c = [e nextObject]))
        if ([words length] == 0 || [[c title] rangeOfString:words options:NSCaseInsensitiveSearch].location != NSNotFound) [a addObject:c];
    return a;
}

- (unsigned)chatsHere {
    unsigned n = 0;
    NSEnumerator *e = [[library conversations] objectEnumerator];
    PCConversation *c;
    while ((c = [e nextObject])) if (c != conv && here != nil && [[c folderPaths] containsObject:here]) n++;
    return n;
}

- (void)listChats:(NSString *)words {
    NSArray *all = [self chatsMatching:words];
    [listed release];
    listed = [[all subarrayWithRange:NSMakeRange (0, MIN (20u, [all count]))] retain];
    if ([listed count] == 0) { out ([words length] ? @"  No chat has that in its title.\n" : @"  No chats yet.\n"); return; }
    unsigned i;
    for (i = 0; i < [listed count]; i++) {
        PCConversation *c = [listed objectAtIndex:i];
        PCProject *p = [library projectOf:c];
        NSString *when = [[c modified] descriptionWithCalendarFormat:@"%b %e %H:%M" timeZone:nil locale:nil];
        BOOL isHere = here != nil && [[c folderPaths] containsObject:here];
        outf (@"%@%3u  %@  %@%s%@%@%s\n", c == conv ? @"*" : @" ", i + 1, when, [c title], DIM,
              p != nil ? [NSString stringWithFormat:@"  [%@]", [p name]] : @"", isHere ? @"  (here)" : @"", OFF);
    }
    if ([all count] > [listed count]) outf (@"%s  ... %u more: /chats <words> to narrow it down%s\n", DIM, (unsigned) ([all count] - [listed count]), OFF);
    outf (@"%s/open <number> to switch to one.%s\n", DIM, OFF);
}

- (void)history:(unsigned)n {
    NSArray *ms = [conv messages];
    NSMutableArray *shown = [NSMutableArray array];
    int i;
    for (i = (int) [ms count] - 1; i >= 0 && [shown count] < n; i--) {
        PCMessage *m = [ms objectAtIndex:i];
        if ([[m role] isEqual:@"system"] || [[[m meta] objectForKey:@"toolResults"] boolValue]) continue;
        [shown insertObject:m atIndex:0];
    }
    if ([shown count] == 0) { outf (@"%s(nothing said yet)%s\n", DIM, OFF); return; }
    if ((int) [ms count] > 0 && [shown count] == n) outf (@"%s(earlier messages: /history <more>)%s\n", DIM, OFF);
    NSEnumerator *e = [shown objectEnumerator];
    PCMessage *m;
    while ((m = [e nextObject])) printMessage (m, n > 6 ? 600 : 1200);
}

- (void)openChat:(NSString *)arg {
    PCConversation *c = nil;
    int n = [arg intValue];
    NSArray *from = listed ?: [self chatsMatching:nil];
    if (n > 0 && [[NSString stringWithFormat:@"%d", n] isEqual:arg]) { if (n <= (int) [from count]) c = [from objectAtIndex:n - 1]; }
    else c = findChat (library, arg);
    if (c == nil) { err ([NSString stringWithFormat:@"No chat %@ (/chats lists them).", arg]); return; }
    if (c == conv) { outf (@"%sThat's this chat.%s\n", DIM, OFF); return; }
    NSString *who = [library claimantOf:c];
    if (who != nil) { err ([NSString stringWithFormat:@"That chat is busy in %@.", who]); return; }
    if ([[conv messages] count] > 0) [library save:conv];
    [library unclaim:conv];
    [conv release];
    conv = [c retain];
    [library claim:conv by:CLAIMANT];
    [tools release]; tools = nil;
    outf (@"%s%@%s\n", BOLD, [conv title], OFF);
    NSArray *st = [library folderStatesFor:[conv folderPaths]];
    NSEnumerator *e = [st objectEnumerator];
    NSDictionary *f;
    while ((f = [e nextObject])) outf (@"%sShared: %@%s\n", DIM, describe (f), OFF);
    if (here != nil && ![[conv folderPaths] containsObject:here]) outf (@"%s(%@ isn't shared in this chat: /share adds it)%s\n", DIM, here, OFF);
    [self history:4];
}

- (void)newChat {
    [library unclaim:conv];
    [conv release];
    conv = [[library newConversation] retain];
    if (folder != nil) [conv setFolders:[library folderStatesFor:[NSArray arrayWithObject:folder]]];
}

- (void)banner {
    outf (@"%sppccode%s %s \xC2\xB7 %@ \xC2\xB7 %@\n", BOLD, OFF, PPCCODE_VERSION, [conv isLocked] ? [conv title] : @"new chat", PCModelName ([conv model]));
    NSArray *st = [library folderStatesFor:[conv folderPaths]];
    if ([st count] > 0) {
        NSEnumerator *e = [st objectEnumerator];
        NSDictionary *s;
        while ((s = [e nextObject])) outf (@"%sShared: %@%s\n", DIM, describe (s), OFF);
    } else outf (@"%sNo folders shared in this chat.%s\n", DIM, OFF);
    unsigned earlier = [self chatsHere];
    if (![conv isLocked] && earlier > 0)
        outf (@"%s%u earlier chat%@ in this folder: /chats lists them, /open 1 for the latest.%s\n", DIM, earlier, earlier == 1 ? @"" : @"s", OFF);
    else if ([conv isLocked]) [self history:2];
    outf (@"%s/help for commands; /chats to find a chat; Ctrl-C stops a reply; Ctrl-D leaves.%s\n", DIM, OFF);
}

/* --- /commands; NO: leave --- */
- (BOOL)command:(NSString *)line {
    NSArray *w = [line componentsSeparatedByString:@" "];
    NSString *cmd = [w objectAtIndex:0], *arg = [w count] > 1 ? [[[w subarrayWithRange:NSMakeRange (1, [w count] - 1)] componentsJoinedByString:@" "]
                                                                stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]] : @"";
    if ([cmd isEqual:@"/quit"] || [cmd isEqual:@"/exit"]) return NO;
    if ([cmd isEqual:@"/help"]) {
        out (@"Chats\n"
             @"  /chats [words]     your chats, newest first (\"here\": sharing this folder)\n"
             @"  /open <n|words>    switch to a chat (its number in /chats, or words from its title)\n"
             @"  /new               start a new chat (sharing the same folder)\n"
             @"  /history [n]       this chat's last messages\n"
             @"  /title <name>      rename this chat\n"
             @"This chat\n"
             @"  /model [name]      show or change the model\n"
             @"  /effort [level]    low, medium, high, xhigh, max\n"
             @"  /folders           what's shared in it\n"
             @"  /share             share the folder you're in with it\n"
             @"  /cost              what it has cost so far\n"
             @"  /retry             send the last message again\n"
             @"  /quit              leave (or Ctrl-D)\n");
    } else if ([cmd isEqual:@"/chats"] || [cmd isEqual:@"/list"]) {
        [self listChats:arg];
    } else if ([cmd isEqual:@"/open"] || [cmd isEqual:@"/resume"]) {
        if ([arg length] == 0) err (@"/open <number from /chats, or words from a title>");
        else [self openChat:arg];
    } else if ([cmd isEqual:@"/history"]) {
        [self history:[arg intValue] > 0 ? (unsigned) [arg intValue] : 10];
    } else if ([cmd isEqual:@"/share"]) {
        if (here == nil) err (@"No folder to share.");
        else { [self shareFolder:here]; if (folder != nil) outf (@"%sShared: %@%s\n", DIM, here, OFF); }
    } else if ([cmd isEqual:@"/new"]) {
        [self newChat];
        outf (@"%sA new chat.%s\n", DIM, OFF);
    } else if ([cmd isEqual:@"/model"]) {
        if ([arg length] == 0) {
            NSEnumerator *e = [PCModelList () objectEnumerator];
            NSDictionary *m;
            while ((m = [e nextObject]))
                outf (@"  %@ %@ (%@)\n", [[m objectForKey:@"id"] isEqual:[conv model]] ? @"*" : @" ", [m objectForKey:@"name"], [m objectForKey:@"id"]);
        } else {
            NSEnumerator *e = [PCModelList () objectEnumerator];
            NSDictionary *m, *hit = nil;
            while ((m = [e nextObject]) && hit == nil)
                if ([[m objectForKey:@"id"] isEqual:arg] || [[m objectForKey:@"name"] rangeOfString:arg options:NSCaseInsensitiveSearch].location != NSNotFound) hit = m;
            if (hit == nil) err ([NSString stringWithFormat:@"No model like \"%@\" (/model lists them).", arg]);
            else { [conv setModel:[hit objectForKey:@"id"]]; outf (@"%sModel: %@ (from your next message).%s\n", DIM, [hit objectForKey:@"name"], OFF); }
        }
    } else if ([cmd isEqual:@"/effort"]) {
        if ([arg length] == 0) outf (@"  %@ (of %@)\n", [conv effort], [PCEffortLevels () componentsJoinedByString:@", "]);
        else if (![PCEffortLevels () containsObject:arg]) err (@"Effort is one of low, medium, high, xhigh, max.");
        else { [conv setEffort:arg]; outf (@"%sEffort: %@.%s\n", DIM, arg, OFF); }
    } else if ([cmd isEqual:@"/title"]) {
        if ([arg length] == 0) outf (@"  %@\n", [conv title]);
        else {
            [conv setTitle:arg];
            NSMutableDictionary *x = [NSMutableDictionary dictionaryWithDictionary:[conv extra]];
            [x setObject:[NSNumber numberWithBool:YES] forKey:@"customTitle"];
            [conv setExtra:x];
            if ([[conv messages] count] > 0) [library save:conv];
            outf (@"%sRenamed: %@%s\n", DIM, arg, OFF);
        }
    } else if ([cmd isEqual:@"/folders"]) {
        NSArray *st = [library folderStatesFor:[conv folderPaths]];
        if ([st count] == 0) out (@"  No folders shared in this chat.\n");
        NSEnumerator *e = [st objectEnumerator];
        NSDictionary *s;
        while ((s = [e nextObject])) outf (@"  %@\n", describe (s));
    } else if ([cmd isEqual:@"/cost"]) {
        double total = 0;
        NSEnumerator *e = [[conv messages] objectEnumerator];
        PCMessage *m;
        while ((m = [e nextObject])) total += [[[m meta] objectForKey:@"cost"] doubleValue];
        outf (@"  %@ so far (list prices)\n", PCFormatCost (total));
    } else if ([cmd isEqual:@"/retry"]) {
        if ([conv awaitingReply]) [self runTurn]; else err (@"Nothing to retry.");
    } else err ([NSString stringWithFormat:@"Unknown command %@ (/help lists them).", cmd]);
    return YES;
}
@end

static void usage (void) {
    out (@"Usage: ppccode [options] [folder]\n"
         @"  Chat with Claude in a folder (default: the one you're in), shared after asking.\n"
         @"  -p, --print <text>   one answer, then exit (\"-\": read the question from stdin)\n"
         @"  -c, --continue       continue the latest chat in this folder\n"
         @"  -r, --resume <words> continue the chat with these words in its title (or its id)\n"
         @"  -l, --list           list chats\n"
         @"  -m, --model <name>   model for this chat (e.g. opus, sonnet, haiku)\n"
         @"  -e, --effort <level> low, medium, high, xhigh, max\n"
         @"      --no-folder      don't share a folder\n"
         @"  -v, --version\n"
         @"The API key comes from ppcCode (your keychain) or ANTHROPIC_API_KEY.\n");
}

static NSString *getKey (BOOL interactive, NSString **source) {
    const char *env = getenv ("ANTHROPIC_API_KEY");
    if (env != NULL && *env) { *source = @"the environment"; return [NSString stringWithUTF8String:env]; }
    *source = @"the keychain";
    PCKeychainResult r;
    NSString *k = [PCKeychain secretForAccount:@"api-key" result:&r];
    if (k == nil && r == PCKeychainLocked && interactive) {
        char *pw = getpass ("Your login keychain is locked (over SSH it usually is). Keychain password: ");
        if (pw != NULL && *pw && [PCKeychain unlockWithPassword:[NSString stringWithUTF8String:pw]]) k = [PCKeychain secretForAccount:@"api-key" result:&r];
        if (pw != NULL) memset (pw, 0, strlen (pw));
        if (k == nil && r == PCKeychainLocked) err (@"That didn't unlock it.");
    }
    if (k == nil && r == PCKeychainNotFound) err (@"No API key: set one in ppcCode (ppcCode > Set API Key), or set ANTHROPIC_API_KEY.");
    else if (k == nil && r == PCKeychainNotAllowed)
        err ([NSString stringWithFormat:@"The keychain won't give ppccode the key (error %d): open ppcCode and allow it to use the key "
              "(Always Allow), or set ANTHROPIC_API_KEY.", [PCKeychain lastStatus]]);
    else if (k == nil && r == PCKeychainLocked) err (@"The keychain is locked: run it in a terminal to unlock it, or set ANTHROPIC_API_KEY.");
    else if (k == nil) err (@"The keychain didn't give the API key.");
    return k;
}

static PCConversation *findChat (PCLibrary *lib, NSString *q) {
    NSEnumerator *e = [[lib conversations] objectEnumerator];
    PCConversation *c;
    while ((c = [e nextObject])) if ([[c ident] hasPrefix:q]) return c;
    e = [[lib conversations] objectEnumerator];
    while ((c = [e nextObject])) if ([[c title] rangeOfString:q options:NSCaseInsensitiveSearch].location != NSNotFound) return c;
    return nil;
}

/* argv[1] is "--cli" (main.m) */
int PCCommandLineMain (int argc, char **argv) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    argc--; argv++;   /* drop "--cli": argv[0] is now the program as before */
    if (isatty (1) && getenv ("NO_COLOR") == NULL) { color = YES; DIM = "\033[2m"; RED = "\033[31m"; BOLD = "\033[1m"; OFF = "\033[0m"; }
    NSString *printText = nil, *resume = nil, *model = nil, *effort = nil, *where = nil;
    BOOL cont = NO, list = NO, noFolder = NO, checkKey = NO;
    int i;
    for (i = 1; i < argc; i++) {
        NSString *a = [NSString stringWithUTF8String:argv[i]];
        NSString *next = i + 1 < argc ? [NSString stringWithUTF8String:argv[i + 1]] : nil;
        if ([a isEqual:@"-h"] || [a isEqual:@"--help"]) { usage (); return 0; }
        else if ([a isEqual:@"-v"] || [a isEqual:@"--version"]) { printf ("ppccode %s (%s)\n", PPCCODE_VERSION, ppctls_version ()); return 0; }
        else if (([a isEqual:@"-p"] || [a isEqual:@"--print"]) && next != nil) { printText = next; i++; }
        else if (([a isEqual:@"-r"] || [a isEqual:@"--resume"]) && next != nil) { resume = next; i++; }
        else if (([a isEqual:@"-m"] || [a isEqual:@"--model"]) && next != nil) { model = next; i++; }
        else if (([a isEqual:@"-e"] || [a isEqual:@"--effort"]) && next != nil) { effort = next; i++; }
        else if ([a isEqual:@"-c"] || [a isEqual:@"--continue"]) cont = YES;
        else if ([a isEqual:@"-l"] || [a isEqual:@"--list"]) list = YES;
        else if ([a isEqual:@"--no-folder"]) noFolder = YES;
        else if ([a isEqual:@"--check-key"]) checkKey = YES;
        else if (![a hasPrefix:@"-"] && where == nil) where = a;
        else { err ([NSString stringWithFormat:@"Unknown option %@", a]); usage (); return 2; }
    }
    ppctls_global_init ();
    const char *appID = getenv ("PPCCODE_APP_ID");
    NSString *app = appID != NULL && *appID ? [NSString stringWithUTF8String:appID] : APP_ID;
    [[NSUserDefaults standardUserDefaults] addSuiteNamed:app];   /* the app's settings */
    [PCKeychain setService:app];
    CLI *cli = [[CLI alloc] init];
    cli->library = [[PCLibrary alloc] init];
    cli->access = [[cli->library folderAccess] retain];
    [[PCSSHPool sharedPool] setKnownHostsFile:[[cli->library supportDir] stringByAppendingPathComponent:@"known_hosts"]];
    [[PCSSHPool sharedPool] setPrompter:cli];

    if (list) {
        NSEnumerator *e = [[cli->library conversations] objectEnumerator];
        PCConversation *c;
        int n = 0;
        while ((c = [e nextObject]) && n++ < 40) {
            PCProject *p = [cli->library projectOf:c];
            NSString *when = [[c modified] descriptionWithCalendarFormat:@"%Y-%m-%d %H:%M" timeZone:nil locale:nil];
            outf (@"%@  %@  %@%@\n", [[c ident] substringToIndex:MIN (8u, [[c ident] length])], when, [c title],
                  p != nil ? [NSString stringWithFormat:@"  [%@]", [p name]] : @"");
        }
        if (n == 0) out (@"No chats yet.\n");
        return 0;
    }

    BOOL interactive = printText == nil;
    NSString *source = nil;
    NSString *key = getKey (isatty (0), &source);
    if (checkKey) { if (key != nil) outf (@"key: found in %@\n", source); return key != nil ? 0 : 1; }
    if (key == nil) return 2;
    cli->api = [[PCAPI apiWithBaseURL:[PCSettings baseURL] key:key] retain];
    [cli->api setUserAgent:[NSString stringWithFormat:@"ppccode/%s (%s)", PPCCODE_VERSION, ppctls_version ()]];

    NSString *here = PCResolvePath (where ?: [[NSFileManager defaultManager] currentDirectoryPath], [[NSFileManager defaultManager] currentDirectoryPath]);
    cli->here = [here retain];
    if (resume != nil) {
        cli->conv = [findChat (cli->library, resume) retain];
        if (cli->conv == nil) { err ([NSString stringWithFormat:@"No chat matches \"%@\" (ppccode -l lists them).", resume]); return 1; }
    } else if (cont) {
        cli->conv = [[cli->library latestChatInFolder:here] retain];
        if (cli->conv == nil) { err ([NSString stringWithFormat:@"No chat shares %@ yet.", here]); return 1; }
    } else cli->conv = [[cli->library newConversation] retain];
    NSString *who = [cli->library claimantOf:cli->conv];
    if (who != nil) { err ([NSString stringWithFormat:@"This chat is busy in %@: try again when its reply is done.", who]); return 1; }
    if (model != nil) { NSArray *w = [NSArray arrayWithObjects:@"/model", model, nil]; [cli command:[w componentsJoinedByString:@" "]]; }
    if (effort != nil) [cli->conv setEffort:effort];

    struct sigaction sa;
    memset (&sa, 0, sizeof sa);
    sa.sa_handler = onInt;   /* no SA_RESTART: a read at the prompt gets interrupted */
    sigaction (SIGINT, &sa, NULL);

    if (!noFolder && (interactive || [[cli->access grantForFolder:here] path] != nil)) [cli shareFolder:here];
    else if (!noFolder && !interactive && [cli->access grantForFolder:here] == nil)
        fprintf (stderr, "%s(%s isn't shared with Claude: run ppccode there once to share it)%s\n", DIM, [here UTF8String], OFF);

    int code = 0;
    if (!interactive) {
        cli->quiet = YES;
        NSString *q = printText;
        if ([q isEqual:@"-"]) {
            NSData *d = [[NSFileHandle fileHandleWithStandardInput] readDataToEndOfFile];
            q = [[[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] autorelease] ?: @"";
        }
        q = [q stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if ([q length] == 0) { err (@"Nothing to ask."); code = 2; }
        else code = [cli send:q] ? 0 : 1;
    } else {
        [cli banner];
        for (;;) {
            NSAutoreleasePool *p2 = [[NSAutoreleasePool alloc] init];
            NSString *line = readLine ([NSString stringWithFormat:@"%s> %s", BOLD, OFF]);
            BOOL go = YES;
            if (line == nil) { out (@"\n"); go = NO; }
            else if ([line isEqual:@"\003"]) outf (@"%s(Ctrl-D or /quit to leave)%s\n", DIM, OFF);
            else {
                NSString *t = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
                if ([t hasPrefix:@"/"]) go = [cli command:t];
                else if ([t length] > 0) [cli send:t];
            }
            [p2 release];
            if (!go) break;
        }
    }
    if ([[cli->conv messages] count] > 0) [cli->library save:cli->conv];
    [cli->library unclaim:cli->conv];
    [pool release];
    return code;
}
