/* PCConversation: one chat, stored append-only.
 *
 * Every message is kept as the exact JSON that was sent (user, system) or
 * received (assistant), and the request body is rebuilt from those strings the
 * same way every time. Opus/Sonnet/Haiku 5.5 bind each thinking block to the
 * conversation before it (system prompt, tools, earlier messages), so nothing
 * that has been sent may change afterwards:
 *   - the system prompt and the tool set are fixed when the first message is sent;
 *     changed instructions are appended as a mid-conversation system message;
 *   - "edit and resend" / "regenerate" only cut the tail (truncateToMessage:);
 *   - shared folders (client tools) never touch `tools`: the tool definitions and
 *     a note on the folders go in an appended system message (tool_addition by
 *     value, tool_removal by reference; beta inline-tools-2026-09-15), so folders
 *     can be shared, changed or withdrawn at any point of any conversation.
 *
 * Replay rules (applied identically on every request, so they are stable):
 *   - thinking blocks without a signature (cut off) are left out;
 *   - a server tool call without its result is left out;
 *   - before a "fallback" block (refusal fallback), thinking / tool_use blocks are left out;
 *   - an interrupted or refused reply replays only its text;
 *   - an attachment the API lost is replayed as a note saying it was there (worded
 *     so the model doesn't disown answers that used it);
 *   - an assistant message with nothing left is skipped;
 *   - a client tool call is always answered: if the reply stopped before its
 *     result, the next user message starts with an error result for it. */
#import <Foundation/Foundation.h>

@interface PCMessage : NSObject {
    NSString *role;           /* user, assistant, system */
    NSString *json;           /* the message object, exactly as sent / received */
    NSMutableDictionary *meta;/* model, usage, stopReason, stopDetails, date, cost, error, textOnly */
}
+ (PCMessage *)messageWithRole:(NSString *)r json:(NSString *)j;
- (NSString *)role;
- (NSString *)json;
- (NSMutableDictionary *)meta;
- (NSArray *)content;         /* content blocks (Foundation); a string content -> one text block */
- (NSString *)text;           /* all text blocks joined */
- (NSString *)replayJSON;     /* what goes into the next request, nil = skip */
/* The same, with attachments whose file_id is in `missing` replaced by a note. */
- (NSString *)replayJSONMissing:(NSSet *)missing;
- (NSSet *)fileIDs;           /* file_ids this message refers to */
- (NSDictionary *)plist;
+ (PCMessage *)messageWithPlist:(NSDictionary *)p;
@end

@interface PCConversation : NSObject {
    NSString *ident, *title, *model, *effort, *system, *pendingSystem, *prefixMismatch;
    NSArray *pendingFolders;   /* folder states to tell Claude with the next user message */
    NSDate *created, *modified;
    BOOL webTools, showThinking, locked;   /* locked: system + tools fixed (first message sent) */
    NSMutableArray *messages;
    NSArray *preamble;       /* project files placed before the first message's text */
    NSMutableSet *missing;   /* file_ids the API no longer has */
    NSDictionary *extra;     /* app-owned fields saved with the conversation */
}
- (id)init;
- (NSString *)ident;
- (NSString *)title;            - (void)setTitle:(NSString *)t;
- (NSString *)model;            - (void)setModel:(NSString *)m;
- (NSString *)effort;           - (void)setEffort:(NSString *)e;
- (BOOL)showThinking;           - (void)setShowThinking:(BOOL)b;
- (BOOL)webTools;               - (BOOL)setWebTools:(BOOL)b;     /* NO once locked */
- (NSString *)system;
/* Before the first message: replaces the system prompt. After: appended as a
 * system message right after the next user message. */
- (void)setInstructions:(NSString *)s;
/* The instructions in effect for the next message (pending change, last system
 * note, or the system prompt). */
- (NSString *)currentInstructions;
- (BOOL)isLocked;
- (NSDate *)created;            - (NSDate *)modified;
- (NSArray *)messages;
- (NSDictionary *)extra;        - (void)setExtra:(NSDictionary *)d;
/* "error" (tests: any history edit is a 400) or "drop_block" (the app: the API
 * drops a bad block instead of failing the turn). */
- (NSString *)prefixMismatch;   - (void)setPrefixMismatch:(NSString *)s;

/* Files (records) to put before the text of the first user message (projects). */
- (void)setPreambleFiles:(NSArray *)records;
- (NSArray *)preambleFiles;
/* Files (records) to put before the text of the NEXT user message, also in a chat
 * that has started (a chat moved into a project gets its files this way; the
 * history before stays as it was). Replaces any queued before. */
- (void)queueFiles:(NSArray *)records;
/* The API lost this file (deleted / expired): from now on it's replayed as a note.
 * That edits history, so it needs prefixMismatch "drop_block" (the app's setting). */
- (void)markFileMissing:(NSString *)fileID;
- (NSSet *)missingFiles;
/* Every file_id the conversation refers to (for cleaning up uploads). */
- (NSSet *)fileIDsInUse;

/* Shared folders: states as from -[PCFolderGrant state] ({path, write, commands}),
 * in order; an empty array withdraws them all. Told to Claude (with the tools it
 * then has) in a system message right after the next user message; nothing is
 * sent if they're what Claude already knows. */
- (void)setFolders:(NSArray *)states;
- (NSArray *)folders;              /* as they'll be for the next message */
- (NSArray *)folderPaths;
- (NSArray *)toldFolders;          /* what Claude has been told so far */
- (NSArray *)activeClientTools;    /* tool names Claude has now (after the last note) */
/* Client tool_use blocks in the last reply that have no result yet. */
- (NSArray *)unansweredToolUses;
/* The user message with tool_result blocks (PCTurn); no notes are added after it. */
- (PCMessage *)appendToolResults:(NSArray *)results;

/* content: an array of content blocks (Foundation), e.g. from PCUserContent(). */
- (PCMessage *)appendUserContent:(NSArray *)content;
- (PCMessage *)appendUserText:(NSString *)text;
- (PCMessage *)appendAssistantJSON:(NSString *)messageJSON meta:(NSDictionary *)m;
/* Drop msg and everything after it. */
- (void)truncateToMessage:(PCMessage *)msg;
/* The last message is a user message (or a system note after one) waiting for a reply. */
- (BOOL)awaitingReply;

/* The Messages API request: body and the anthropic-beta values it needs. */
- (NSData *)requestBodyWithMaxTokens:(int)maxTokens;
- (NSArray *)betas;

- (NSDictionary *)plist;
+ (PCConversation *)conversationWithPlist:(NSDictionary *)p;
/* Become a copy of `other` (the same chat, saved by another program), keeping this
 * object, so whoever holds it sees the new state. */
- (void)takeStateFrom:(PCConversation *)other;
@end

/* Content blocks for a user message: text plus attachments already on the Files
 * API (dictionaries with file_id + kind "image" or "document"). */
NSArray *PCUserContent (NSString *text, NSArray *files);
