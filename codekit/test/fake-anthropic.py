#!/usr/bin/env python2.7
"""A fake Claude Messages API for CodeKit's tests (and the apps') (Python 2.7, no dependencies).

  fake-anthropic.py PORTFILE [--key KEY]

Listens on 127.0.0.1 on a free port and writes the port to PORTFILE.

  POST /v1/messages        streaming (SSE) Messages API, with the checks the real API makes
                           that matter to a client: headers, model, the 2026-10-21 rules,
                           mid-conversation system message placement, and PRESERVED
                           THINKING: every thinking block's signature is a hash of the
                           conversation before it (system, tools, earlier messages, earlier
                           blocks; earlier thinking excluded) plus the model. A replayed block
                           whose prefix changed is a 400 ("bound to a different conversation")
                           unless block_binding.prefix_mismatch_behavior is "drop_block";
                           another model's blocks are dropped (model_binding_mismatch).
  GET  /v1/models/<id>     model info

Control (no auth):
  POST /_ctl/script        JSON list of behaviours for the next /v1/messages requests (FIFO)
  GET  /_ctl/log           JSON list of requests: path, status, headers, body
  POST /_ctl/reset         clear script and log
  POST /_ctl/quit

Script entries: {"status": 529, "type": "overloaded_error", "retry_after": 0.2}
or a reply: text, thinking, no_signature, chunk, delay, stop_reason, model, error_after,
drop_after, stall, refusal ("pre"|"mid"), pause_turn, web_search, fallback, max_tokens,
tool_use (a list of {"name", "input"}: client tool calls, stop_reason tool_use; a tool
Claude hasn't been given gets a text reply saying so instead).
Client tools: tool_addition (by value: text_editor_20250728 / bash_20250124) and
tool_removal blocks in system messages need the inline-tools beta; every tool_use must be
answered by tool_result blocks at the start of the next message, and only those. A
reply after tool results says "Results: <each result's content> | ...".
"""
import BaseHTTPServer, SocketServer, json, sys, threading, time, hashlib, cgi, re

args = sys.argv[1:]
PORTFILE = args.pop(0)
KEY = 'sk-test-key'
MAX_FILE = 500 * 1024 * 1024
while args:
    a = args.pop(0)
    if a == '--key': KEY = args.pop(0)
    elif a == '--max-file': MAX_FILE = int(args.pop(0))
files = {}            # id -> {"meta": {...}, "data": bytes}
BAD_NAME = re.compile(u'[<>:"|?*\\\\/\x00-\x1f]')

MODELS = {
    'claude-opus-5-5': 'Claude Opus 5.5', 'claude-sonnet-5-5': 'Claude Sonnet 5.5',
    'claude-haiku-5-5': 'Claude Haiku 5.5', 'claude-opus-5': 'Claude Opus 5',
}
FALLBACK_MODEL = 'claude-opus-5'
lock = threading.Lock()
script = []
reqlog = []
state = {'quit': False, 'n': 0}

def canon(o):
    return json.dumps(o, sort_keys=True, separators=(',', ':'), ensure_ascii=False)

def blocks_of(m):
    c = m.get('content')
    if isinstance(c, basestring):
        return [{'type': 'text', 'text': c}]
    return c if isinstance(c, list) else []

def strip_thinking(bs):
    return [b for b in bs if b.get('type') not in ('thinking', 'redacted_thinking')]

def prefix_hash(body, msgs, earlier_blocks):
    tools = sorted(body.get('tools') or [], key=lambda t: t.get('name', t.get('type')))
    pre = {'system': body.get('system'), 'tools': tools,
           'messages': [{'role': m.get('role'), 'content': strip_thinking(blocks_of(m))} for m in msgs],
           'blocks': strip_thinking(earlier_blocks)}
    return hashlib.sha256(canon(pre).encode('utf-8')).hexdigest()[:40]

def signature(model, h):
    return 'fake:%s:%s' % (model, h)

class Reject(Exception):
    def __init__(self, status, etype, msg):
        Exception.__init__(self, msg)
        self.status, self.etype, self.msg = status, etype, msg

def check(body, betas):
    if not isinstance(body, dict): raise Reject(400, 'invalid_request_error', 'body must be an object')
    model = body.get('model')
    if model not in MODELS: raise Reject(404, 'not_found_error', 'model: %s' % model)
    if not isinstance(body.get('max_tokens'), int): raise Reject(400, 'invalid_request_error', 'max_tokens: Field required')
    for p in ('temperature', 'top_p', 'top_k'):
        if p in body: raise Reject(400, 'invalid_request_error', '%s: not supported on this API version' % p)
    th = body.get('thinking') or {}
    if th.get('type') in ('disabled', 'enabled'): raise Reject(400, 'invalid_request_error', '"thinking.type.%s" is not supported for this model.' % th.get('type'))
    if 'block_binding' in th and 'thinking-binding-controls-2026-08-01' not in betas:
        raise Reject(400, 'invalid_request_error', 'thinking.block_binding: Extra inputs are not permitted')
    if 'fallbacks' in body:
        if 'server-side-fallback-2026-07-01' not in betas: raise Reject(400, 'invalid_request_error', 'fallbacks: Extra inputs are not permitted')
        if model == 'claude-haiku-5-5': raise Reject(400, 'invalid_request_error', 'fallbacks: not supported for this model')
    tc = body.get('tool_choice') or {}
    if tc.get('type') in ('any', 'tool'): raise Reject(400, 'invalid_request_error', 'tool_choice: type "tool" and "any" are not supported for this model.')
    msgs = body.get('messages')
    if not isinstance(msgs, list) or not msgs: raise Reject(400, 'invalid_request_error', 'messages: at least one message is required')
    if msgs[0].get('role') != 'user': raise Reject(400, 'invalid_request_error', 'messages.0: the first message must use the "user" role')
    for i, m in enumerate(msgs):
        for j, b in enumerate(blocks_of(m)):
            src = b.get('source') if isinstance(b, dict) else None
            if b.get('type') in ('image', 'document') and isinstance(src, dict) and src.get('type') == 'file':
                fobj = files.get(src.get('file_id'))
                if fobj is None:
                    raise Reject(404, 'not_found_error', 'File `%s` not found.' % src.get('file_id'))
                mt = fobj['meta']['mime_type']
                ok = mt.startswith('image/') if b['type'] == 'image' else mt in ('application/pdf', 'text/plain')
                if not ok: raise Reject(400, 'invalid_request_error', 'messages.%d.content.%d: Invalid file type.' % (i, j))
    for i, m in enumerate(msgs):
        r = m.get('role')
        if r not in ('user', 'assistant', 'system'): raise Reject(400, 'invalid_request_error', 'messages.%d.role: invalid' % i)
        if not blocks_of(m): raise Reject(400, 'invalid_request_error', 'messages.%d: all messages must have non-empty content' % i)
        if r == 'system':
            prev = msgs[i - 1]
            prev_ok = prev.get('role') == 'user' or (prev.get('role') == 'assistant' and blocks_of(prev)[-1].get('type') == 'server_tool_use')
            nxt = msgs[i + 1] if i + 1 < len(msgs) else None
            if not prev_ok or not (nxt is None or nxt.get('role') in ('assistant', 'system')):
                raise Reject(400, 'invalid_request_error', 'messages.%d: a system message must follow a user message and be followed by an assistant message or be last' % i)
        for j, b in enumerate(blocks_of(m)):
            if b.get('type') in ('image', 'document'):
                src = b.get('source') or {}
                if src.get('type') == 'file' and 'files-api' in betas: pass
    # client tools: defined/removed in system messages; every tool_use answered next
    for i, m in enumerate(msgs):
        for b in blocks_of(m):
            if b.get('type') in ('tool_addition', 'tool_removal'):
                if 'inline-tools-2026-09-15' not in betas and 'mid-conversation-tool-changes-2026-07-01' not in betas:
                    raise Reject(400, 'invalid_request_error', 'messages.%d: %s needs the inline-tools-2026-09-15 beta' % (i, b['type']))
                if m.get('role') != 'system': raise Reject(400, 'invalid_request_error', 'messages.%d: %s must be in a system message' % (i, b['type']))
                t = b.get('tool') or {}
                if b['type'] == 'tool_addition' and t.get('type') == 'tool_definition':
                    d = t.get('definition') or {}
                    if (d.get('type'), d.get('name')) not in (('text_editor_20250728', 'str_replace_based_edit_tool'), ('bash_20250124', 'bash')):
                        raise Reject(400, 'invalid_request_error', 'messages.%d: unknown tool definition %s' % (i, json.dumps(d)))
        if m.get('role') != 'assistant': continue
        ids = [b.get('id') for b in blocks_of(m) if b.get('type') == 'tool_use']
        if not ids: continue
        nxt = msgs[i + 1] if i + 1 < len(msgs) else None
        nb = blocks_of(nxt) if nxt else []
        got = [b.get('tool_use_id') for b in nb if b.get('type') == 'tool_result']
        lead = [b.get('type') for b in nb[:len(ids)]]
        if nxt is None or nxt.get('role') != 'user' or sorted(got) != sorted(ids) or lead != ['tool_result'] * len(ids):
            raise Reject(400, 'invalid_request_error', 'messages.%d: `tool_use` ids were found without `tool_result` blocks immediately after: %s' % (i, ', '.join(ids)))
    for i, m in enumerate(msgs):
        prev_ids = [b.get('id') for b in blocks_of(msgs[i - 1]) if b.get('type') == 'tool_use'] if i > 0 and msgs[i - 1].get('role') == 'assistant' else []
        for b in blocks_of(m):
            if b.get('type') == 'tool_result' and b.get('tool_use_id') not in prev_ids:
                raise Reject(400, 'invalid_request_error', 'messages.%d: unexpected `tool_use_id` found in `tool_result` blocks: %s' % (i, b.get('tool_use_id')))
    # preserved thinking
    mode = (th.get('block_binding') or {}).get('prefix_mismatch_behavior') or 'error'
    transforms = []
    dropping = False
    for i, m in enumerate(msgs):
        if m.get('role') != 'assistant': continue
        bs = blocks_of(m)
        for j, b in enumerate(bs):
            if b.get('type') != 'thinking': continue
            sig = b.get('signature')
            if not sig: raise Reject(400, 'invalid_request_error', 'messages.%d.content.%d.signature: Field required' % (i, j))
            parts = sig.split(':')
            if len(parts) != 3 or parts[0] != 'fake':
                raise Reject(400, 'invalid_request_error', 'messages.%d.content.%d: Invalid `signature` in `thinking` block.' % (i, j))
            path = 'messages.%d.content.%d' % (i, j)
            if parts[1] != model:
                transforms.append({'type': 'thinking_dropped', 'path': path, 'reason': 'model_binding_mismatch'})
                continue
            ok = parts[2] == prefix_hash(body, msgs[:i], bs[:j])
            if ok and not dropping: continue
            if mode == 'drop_block':
                dropping = True
                transforms.append({'type': 'thinking_dropped', 'path': path, 'reason': 'prefix_binding_mismatch'})
            else:
                raise Reject(400, 'invalid_request_error', '%s: Invalid `signature` in `thinking` block. The block is bound to a different conversation.' % path)
    return transforms

def chunks(u, n):
    """Split a unicode string into pieces of n code points (never a lone surrogate)."""
    cps, i = [], 0
    while i < len(u):
        if u'\ud800' <= u[i] <= u'\udbff' and i + 1 < len(u): cps.append(u[i:i + 2]); i += 2
        else: cps.append(u[i]); i += 1
    return [u''.join(cps[k:k + n]) for k in range(0, len(cps), n)]

def active_tools(msgs):
    """client tool names Claude has at the end of msgs"""
    have = []
    for m in msgs:
        if m.get('role') != 'system': continue
        for b in blocks_of(m):
            t = b.get('tool') or {}
            name = (t.get('definition') or {}).get('name') if t.get('type') == 'tool_definition' else t.get('name')
            if b.get('type') == 'tool_addition' and name not in have: have.append(name)
            if b.get('type') == 'tool_removal' and name in have: have.remove(name)
    return have

def last_results(msgs):
    """the content of the tool results in the last user message, or None"""
    for m in reversed(msgs):
        if m.get('role') == 'system': continue
        if m.get('role') != 'user': return None
        rs = [b for b in blocks_of(m) if b.get('type') == 'tool_result']
        if not rs: return None
        out = []
        for r in rs:
            c = r.get('content')
            if isinstance(c, list): c = ''.join(x.get('text', '') for x in c if isinstance(x, dict))
            out.append(('ERROR ' if r.get('is_error') else '') + (c or ''))
        return out
    return None

def last_user_text(msgs):
    for m in reversed(msgs):
        if m.get('role') == 'user':
            t = [b.get('text', '') for b in blocks_of(m) if b.get('type') == 'text']
            return ''.join(t)
        if m.get('role') == 'assistant':
            return None
    return None

import socket
class Handler(BaseHTTPServer.BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.0'
    def log_message(self, *a): pass
    def handle(self):
        try: BaseHTTPServer.BaseHTTPRequestHandler.handle(self)
        except socket.error: pass      # the client hung up (cancel tests)
    def finish(self):
        try: BaseHTTPServer.BaseHTTPRequestHandler.finish(self)
        except socket.error: pass

    def send_json(self, code, obj, headers=None):
        data = json.dumps(obj)
        self.send_response(code)
        self.send_header('Content-Type', 'application/json')
        self.send_header('Content-Length', str(len(data)))
        for k, v in (headers or {}).items(): self.send_header(k, v)
        self.end_headers()
        self.wfile.write(data)

    def api_error(self, code, etype, msg, headers=None):
        self.send_json(code, {'type': 'error', 'error': {'type': etype, 'message': msg}}, headers)

    def body(self):
        n = int(self.headers.get('Content-Length') or 0)
        return self.rfile.read(n) if n else ''

    def do_GET(self):
        if self.path == '/_ctl/log':
            with lock: return self.send_json(200, reqlog)
        if self.path.startswith('/v1/files'):
            if self.headers.get('x-api-key') != KEY: return self.api_error(401, 'authentication_error', 'invalid x-api-key')
            with lock: reqlog.append({'path': self.path, 'method': 'GET', 'headers': {'anthropic-beta': self.headers.get('anthropic-beta')}})
            import urlparse
            u = urlparse.urlparse(self.path)
            if u.path == '/v1/files':
                q = urlparse.parse_qs(u.query)
                limit = int(q.get('limit', ['20'])[0])
                if limit < 1 or limit > 1000: return self.api_error(400, 'invalid_request_error', 'limit: must be 1..1000')
                if 'after_id' in q or 'before_id' in q: return self.api_error(400, 'invalid_request_error', 'after_id/before_id: use page')
                order = sorted(files.values(), key=lambda f: f['n'], reverse=True)
                start = int(q.get('page', ['0'])[0].replace('cursor-', '') or 0)
                page = order[start:start + limit]
                nxt = ('cursor-%d' % (start + limit)) if start + limit < len(order) else None
                return self.send_json(200, {'data': [f['meta'] for f in page], 'next_page': nxt})
            fid = u.path[len('/v1/files/'):]
            if fid not in files: return self.api_error(404, 'not_found_error', 'File `%s` not found.' % fid)
            return self.send_json(200, files[fid]['meta'])
        if self.path.startswith('/v1/models/'):
            if self.headers.get('x-api-key') != KEY: return self.api_error(401, 'authentication_error', 'invalid x-api-key')
            mid = self.path[len('/v1/models/'):]
            if mid not in MODELS: return self.api_error(404, 'not_found_error', 'model: %s' % mid)
            return self.send_json(200, {'type': 'model', 'id': mid, 'display_name': MODELS[mid],
                                        'max_input_tokens': 1000000, 'max_tokens': 128000})
        self.api_error(404, 'not_found_error', 'Not found')

    def do_DELETE(self):
        if self.headers.get('x-api-key') != KEY: return self.api_error(401, 'authentication_error', 'invalid x-api-key')
        with lock: reqlog.append({'path': self.path, 'method': 'DELETE'})
        fid = self.path[len('/v1/files/'):]
        if not self.path.startswith('/v1/files/') or fid not in files:
            return self.api_error(404, 'not_found_error', 'File `%s` not found.' % fid)
        del files[fid]
        self.send_json(200, {'id': fid, 'type': 'file_deleted'})

    def upload(self):
        if self.headers.get('x-api-key') != KEY: return self.api_error(401, 'authentication_error', 'invalid x-api-key')
        entry = {'path': '/v1/files', 'method': 'POST', 'headers': {'anthropic-beta': self.headers.get('anthropic-beta'),
                 'anthropic-version': self.headers.get('anthropic-version')}}
        with lock:
            reqlog.append(entry)
            beh = script.pop(0) if script and 'upload' in script[0] else {}
        if beh.get('upload') == 'status':
            n = int(self.headers.get('Content-Length') or 0); self.rfile.read(n)
            return self.api_error(beh['status'], beh.get('type', 'api_error'), 'scripted upload error')
        if int(self.headers.get('Content-Length') or 0) > MAX_FILE + 4096:
            n = int(self.headers.get('Content-Length') or 0)
            while n > 0: n -= len(self.rfile.read(min(n, 65536)))
            return self.api_error(413, 'request_too_large', 'File too large')
        if beh.get('upload') == 'slow':
            n = int(self.headers.get('Content-Length') or 0)
            while n > 0:
                n -= len(self.rfile.read(min(n, 16384))); time.sleep(0.05)
            return self.api_error(500, 'api_error', 'slow upload finished')
        fs = cgi.FieldStorage(fp=self.rfile, headers=self.headers, environ={'REQUEST_METHOD': 'POST',
                              'CONTENT_TYPE': self.headers.get('Content-Type')})
        if 'file' not in fs or not fs['file'].filename:
            return self.api_error(400, 'invalid_request_error', 'file: Field required')
        part = fs['file']
        name = part.filename.decode('utf-8') if isinstance(part.filename, str) else part.filename
        if not (1 <= len(name) <= 255) or BAD_NAME.search(name):
            return self.api_error(400, 'invalid_request_error', 'Invalid file name')
        data = part.file.read()
        if len(data) > MAX_FILE: return self.api_error(413, 'request_too_large', 'File too large')
        mt = part.type or 'application/octet-stream'
        entry.update({'filename': name, 'part_type': part.type, 'size': len(data)})
        with lock:
            state['n'] += 1
            fid = 'file_fake%04d' % state['n']
            meta = {'id': fid, 'type': 'file', 'filename': name, 'mime_type': mt, 'size_bytes': len(data),
                    'created_at': '2026-11-25T00:00:00Z', 'downloadable': False, 'expires_at': None}
            files[fid] = {'meta': meta, 'data': data, 'n': state['n']}
        self.send_json(200, meta)

    def do_POST(self):
        if self.path == '/v1/files':
            return self.upload()
        raw = self.body()
        if self.path == '/_ctl/script':
            with lock: script.extend(json.loads(raw or '[]'))
            return self.send_json(200, {'ok': True})
        if self.path == '/_ctl/reset':
            with lock: del script[:]; del reqlog[:]
            return self.send_json(200, {'ok': True})
        if self.path == '/_ctl/files':
            with lock: return self.send_json(200, {'files': [dict(f['meta'], data=f['data'][:200].decode('utf-8', 'replace')) for f in files.values()]})
        if self.path == '/_ctl/delete-file':
            with lock: files.pop(json.loads(raw).get('id'), None)
            return self.send_json(200, {'ok': True})
        if self.path == '/_ctl/quit':
            state['quit'] = True
            self.send_json(200, {'ok': True})
            threading.Thread(target=self.server.shutdown).start()
            return
        if self.path != '/v1/messages':
            return self.api_error(404, 'not_found_error', 'Not found')
        betas = [b.strip() for b in (self.headers.get('anthropic-beta') or '').split(',') if b.strip()]
        entry = {'path': self.path, 'headers': {
            'x-api-key': 'ok' if self.headers.get('x-api-key') == KEY else ('wrong' if self.headers.get('x-api-key') else 'missing'),
            'anthropic-version': self.headers.get('anthropic-version'), 'anthropic-beta': betas,
            'content-type': self.headers.get('content-type'), 'accept': self.headers.get('accept'),
            'user-agent': self.headers.get('user-agent')}}
        try:
            entry['body'] = json.loads(raw)
        except ValueError:
            entry['body'] = None
        with lock:
            reqlog.append(entry)
            beh = script.pop(0) if script else {}
        def reject(code, etype, msg, headers=None):
            entry['status'] = code
            entry['error'] = msg
            self.api_error(code, etype, msg, headers)
        if self.headers.get('x-api-key') != KEY: return reject(401, 'authentication_error', 'invalid x-api-key')
        if self.headers.get('anthropic-version') != '2026-10-21': return reject(400, 'invalid_request_error', 'anthropic-version: header is required')
        if entry['body'] is None: return reject(400, 'invalid_request_error', 'body is not valid JSON')
        if 'status' in beh:
            h = {'retry-after': str(beh['retry_after'])} if 'retry_after' in beh else None
            return reject(beh['status'], beh.get('type', 'api_error'), beh.get('message', 'scripted error'), h)
        body = entry['body']
        try:
            transforms = check(body, betas)
        except Reject as r:
            return reject(r.status, r.etype, r.msg)
        if not body.get('stream'):
            return reject(400, 'invalid_request_error', 'this fake only streams')
        entry['status'] = 200
        entry['input_transformations'] = transforms
        self.stream(body, betas, beh, transforms)

    def stream(self, body, betas, beh, transforms):
        self.send_response(200)
        self.send_header('Content-Type', 'text/event-stream')
        self.send_header('Cache-Control', 'no-cache')
        self.end_headers()
        delay = beh.get('delay', 0)
        model = body['model']
        served = beh.get('model', model)
        if beh.get('fallback'): served = FALLBACK_MODEL
        msgs = body['messages']
        display = (body.get('thinking') or {}).get('display', 'omitted')
        ut = last_user_text(msgs)
        content = []   # blocks as produced, for signatures
        state['n'] += 1
        out_chars = [0]
        def send(ev, obj):
            self.wfile.write('event: %s\ndata: %s\n\n' % (ev, json.dumps(obj)))
            self.wfile.flush()
            if delay: time.sleep(delay)
        msg = {'id': 'msg_fake_%d' % state['n'], 'type': 'message', 'role': 'assistant', 'model': served,
               'content': [], 'stop_reason': None, 'stop_sequence': None,
               'usage': {'input_tokens': len(json.dumps(body)) // 4, 'output_tokens': 1,
                         'cache_creation_input_tokens': 0, 'cache_read_input_tokens': 0}}
        if 'thinking-binding-controls-2026-08-01' in betas: msg['input_transformations'] = transforms
        send('message_start', {'type': 'message_start', 'message': msg})
        send('ping', {'type': 'ping'})
        if beh.get('stall'):
            time.sleep(beh['stall'])
        idx = [0]
        def block_start(b):
            send('content_block_start', {'type': 'content_block_start', 'index': idx[0], 'content_block': b})
        def block_stop(final):
            send('content_block_stop', {'type': 'content_block_stop', 'index': idx[0]})
            content.append(final)
            idx[0] += 1
        if beh.get('fallback'):
            fb = {'type': 'fallback', 'from': {'model': model}, 'to': {'model': FALLBACK_MODEL}}
            block_start(fb); block_stop(fb)
        stop = beh.get('stop_reason', 'end_turn')
        if beh.get('refusal') == 'pre':
            send('message_delta', {'type': 'message_delta', 'delta': {'stop_reason': 'refusal', 'stop_sequence': None,
                 'stop_details': {'type': 'refusal', 'category': 'cyber', 'explanation': 'scripted refusal'}},
                 'usage': {'output_tokens': 0}})
            send('message_stop', {'type': 'message_stop'})
            return
        # thinking (signature = conversation prefix + model)
        think = beh.get('thinking', ('Considering: %s' % (ut or 'the search results')) if display == 'summarized' else '')
        b = {'type': 'thinking', 'thinking': '', 'signature': ''}
        block_start(b)
        for i in range(0, len(think), 8):
            send('content_block_delta', {'type': 'content_block_delta', 'index': idx[0], 'delta': {'type': 'thinking_delta', 'thinking': think[i:i + 8]}})
        sig = '' if beh.get('no_signature') or beh.get('max_tokens') else signature(served, prefix_hash(body, msgs, content))
        if sig:
            send('content_block_delta', {'type': 'content_block_delta', 'index': idx[0], 'delta': {'type': 'signature_delta', 'signature': sig}})
        block_stop({'type': 'thinking', 'thinking': think, 'signature': sig})
        searches = 0
        if beh.get('pause_turn') or beh.get('web_search'):
            tid = 'srvtoolu_fake_%d' % state['n']
            block_start({'type': 'server_tool_use', 'id': tid, 'name': 'web_search', 'input': {}})
            q = json.dumps({'query': ut or 'more'})
            for i in range(0, len(q), 5):
                send('content_block_delta', {'type': 'content_block_delta', 'index': idx[0], 'delta': {'type': 'input_json_delta', 'partial_json': q[i:i + 5]}})
            block_stop({'type': 'server_tool_use', 'id': tid, 'name': 'web_search', 'input': json.loads(q)})
            res = {'type': 'web_search_tool_result', 'tool_use_id': tid, 'content': [
                {'type': 'web_search_result', 'url': 'https://example.com/a', 'title': 'Example A', 'encrypted_content': 'enc-a', 'page_age': None}]}
            block_start(res); block_stop(res)
            searches = 1
            if beh.get('pause_turn'):
                send('message_delta', {'type': 'message_delta', 'delta': {'stop_reason': 'pause_turn', 'stop_sequence': None},
                     'usage': {'output_tokens': 20, 'server_tool_use': {'web_search_requests': 1}}})
                send('message_stop', {'type': 'message_stop'})
                return
        tools_wanted = beh.get('tool_use') or []
        missing_tools = [t['name'] for t in tools_wanted if t['name'] not in active_tools(msgs)]
        if tools_wanted and not missing_tools:
            if beh.get('pre_text'):
                tb = {'type': 'text', 'text': beh['pre_text']}
                block_start({'type': 'text', 'text': ''})
                send('content_block_delta', {'type': 'content_block_delta', 'index': idx[0], 'delta': {'type': 'text_delta', 'text': beh['pre_text']}})
                block_stop(tb)
            for k, t in enumerate(tools_wanted):
                tid = 'toolu_fake_%d_%d' % (state['n'], k)
                block_start({'type': 'tool_use', 'id': tid, 'name': t['name'], 'input': {}})
                q = json.dumps(t.get('input', {}))
                for i in range(0, len(q), 7):
                    send('content_block_delta', {'type': 'content_block_delta', 'index': idx[0], 'delta': {'type': 'input_json_delta', 'partial_json': q[i:i + 7]}})
                block_stop({'type': 'tool_use', 'id': tid, 'name': t['name'], 'input': t.get('input', {})})
            send('message_delta', {'type': 'message_delta', 'delta': {'stop_reason': 'tool_use', 'stop_sequence': None},
                 'usage': {'output_tokens': 30, 'input_tokens': msg['usage']['input_tokens'], 'cache_creation_input_tokens': 0, 'cache_read_input_tokens': 0}})
            send('message_stop', {'type': 'message_stop'})
            return
        lr = last_results(msgs)
        default = ('Results: ' + ' | '.join(lr)) if lr is not None else (('Echo: %s' % ut) if ut is not None else 'Continued: done')
        if missing_tools: default = 'I don\'t have the tool(s) %s.' % ', '.join(missing_tools)
        text = beh.get('text', default)
        if beh.get('refusal') == 'mid': text = beh.get('text', 'Partial answer')
        chunk = beh.get('chunk', 4)
        block_start({'type': 'text', 'text': ''})
        n = 0
        u = text.decode('utf-8') if isinstance(text, str) else text
        cites = []
        for piece in chunks(u, chunk):
            if beh.get('error_after') is not None and n == beh['error_after']:
                send('error', {'type': 'error', 'error': {'type': 'overloaded_error', 'message': 'Overloaded'}})
                return
            if beh.get('drop_after') is not None and n == beh['drop_after']:
                return
            send('content_block_delta', {'type': 'content_block_delta', 'index': idx[0], 'delta': {'type': 'text_delta', 'text': piece}})
            n += 1
        if beh.get('web_search'):
            c = {'type': 'web_search_result_location', 'url': 'https://example.com/a', 'title': 'Example A',
                 'encrypted_index': 'idx-a', 'cited_text': 'cited words'}
            send('content_block_delta', {'type': 'content_block_delta', 'index': idx[0], 'delta': {'type': 'citations_delta', 'citation': c}})
            cites.append(c)
        tb = {'type': 'text', 'text': u}
        if cites: tb['citations'] = cites
        block_stop(tb)
        out_chars[0] = len(u) + len(think)
        if beh.get('refusal') == 'mid':
            send('message_delta', {'type': 'message_delta', 'delta': {'stop_reason': 'refusal', 'stop_sequence': None,
                 'stop_details': {'type': 'refusal', 'category': 'bio', 'explanation': 'scripted mid-stream refusal'}},
                 'usage': {'output_tokens': out_chars[0] // 4}})
            send('message_stop', {'type': 'message_stop'})
            return
        if beh.get('max_tokens'): stop = 'max_tokens'
        usage = {'output_tokens': max(1, out_chars[0] // 4), 'input_tokens': msg['usage']['input_tokens'],
                 'cache_creation_input_tokens': 0, 'cache_read_input_tokens': 0}
        if searches: usage['server_tool_use'] = {'web_search_requests': searches}
        md = {'type': 'message_delta', 'delta': {'stop_reason': stop, 'stop_sequence': None}, 'usage': usage}
        if beh.get('fallback'):
            md['usage']['iterations'] = [{'type': 'message', 'model': model}, {'type': 'fallback_message', 'model': FALLBACK_MODEL}]
        send('message_delta', md)
        send('message_stop', {'type': 'message_stop'})

class Server(SocketServer.ThreadingMixIn, BaseHTTPServer.HTTPServer):
    daemon_threads = True
    allow_reuse_address = True

srv = Server(('127.0.0.1', 0), Handler)
with open(PORTFILE + '.tmp', 'w') as f: f.write(str(srv.server_address[1]))
import os
os.rename(PORTFILE + '.tmp', PORTFILE)
srv.serve_forever()
