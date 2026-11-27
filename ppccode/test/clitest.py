# -*- coding: utf-8 -*-
"""clitest.py PPCCODE FAKE DIR: the ppccode command-line tool (the app run with --cli)
against CodeKit's fake API, through its stdin and stdout. A test app id, data folder
and API base keep it away from the real ones; the key comes from ANTHROPIC_API_KEY.
Prints a line per check and "N checks, M failed"; exits 1 if any failed."""
import json, os, plistlib, shutil, signal, subprocess, sys, threading, time, urllib2

CLI, FAKE, DIR = sys.argv[1:4]
PY = sys.executable
checks = [0, 0]
def check(ok, what):
    checks[0] += 1
    if not ok: checks[1] += 1
    print '%s  %s' % ('ok  ' if ok else 'FAIL', what)
    sys.stdout.flush()

shutil.rmtree(DIR + '/run', True)
os.makedirs(DIR + '/run/proj')
os.makedirs(DIR + '/run/other')
PROJ = os.path.realpath(DIR + '/run/proj')
OTHER = os.path.realpath(DIR + '/run/other')
open(PROJ + '/README.md', 'w').write('# Proj\nA test.\n')
SUPPORT = DIR + '/run/support'

portfile = DIR + '/run/port'
fake = subprocess.Popen([PY, FAKE, portfile, '--key', 'sk-test-key'])
for i in range(100):
    if os.path.exists(portfile) and open(portfile).read().strip(): break
    time.sleep(0.1)
BASE = 'http://127.0.0.1:%s' % open(portfile).read().strip()
def ctl(path, body=None):
    req = urllib2.Request(BASE + path, json.dumps(body) if body is not None else None)
    if body is not None: req.add_header('Content-Type', 'application/json')
    return json.loads(urllib2.urlopen(req, timeout=10).read() or 'null')
def script(entries): ctl('/_ctl/script', entries)
def reqlog(): return json.loads(urllib2.urlopen(BASE + '/_ctl/log', timeout=10).read())

ENV = dict(os.environ)
ENV.update({'PPCCODE_APP_ID': 'io.github.cmstuberg.ppcCode.clitest', 'PPCCODE_SUPPORT_DIR': SUPPORT,
            'PPCCODE_CACHE_DIR': DIR + '/run/caches', 'PPCCODE_API_BASE': BASE, 'ANTHROPIC_API_KEY': 'sk-test-key', 'NO_COLOR': '1'})

def run(args, stdin='', cwd=PROJ, env=None, timeout=60):
    p = subprocess.Popen([CLI] + args, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, cwd=cwd, env=env or ENV)
    t = threading.Timer(timeout, p.kill if hasattr(p, 'kill') else lambda: os.kill(p.pid, 9))
    t.start()
    out, err = p.communicate(stdin)
    t.cancel()
    return p.returncode, out, err

def chats():
    d = SUPPORT + '/Conversations'
    return [plistlib.readPlist(os.path.join(d, f)) for f in sorted(os.listdir(d)) if f.endswith('.plist')] if os.path.isdir(d) else []
def chat_titled(t):
    for c in chats():
        if c.get('title') == t: return c
    return None
def grants():
    f = SUPPORT + '/Folders.plist'
    return plistlib.readPlist(f) if os.path.exists(f) else []

# --- basics ---
code, out, err = run(['--help'])
check(code == 0 and '--print' in out and '--continue' in out, 'ppccode --help')
code, out, err = run(['--version'])
check(code == 0 and out.startswith('ppccode '), 'ppccode --version (%s)' % out.strip())
env = dict(ENV); del env['ANTHROPIC_API_KEY']
code, out, err = run(['-p', 'hi', '--no-folder'], env=env)
check(code == 2 and ('API key' in err or 'keychain' in err), 'no key: says so, exit 2 (%s)' % err.strip())

# --- one answer ---
code, out, err = run(['-p', 'Hello', '--no-folder'])
check(code == 0 and out == 'Echo: Hello\n', '-p: just the answer (%r)' % out)
check(len(chats()) == 1 and chats()[0]['title'] == 'Hello', '-p: the chat is saved in the shared library')
code, out, err = run(['-p', '-', '--no-folder'], stdin='From stdin\n')
check(code == 0 and out == 'Echo: From stdin\n', '-p -: the question from stdin')
code, out, err = run(['-l'])
check(code == 0 and 'Hello' in out and 'From stdin' in out, '-l lists chats')

# --- a session in a folder ---
script([
    {'tool_use': [{'name': 'str_replace_based_edit_tool', 'input': {'command': 'view', 'path': PROJ + '/README.md'}}]},
    {}, {'tool_use': [{'name': 'bash', 'input': {'command': 'ls'}}]},
    {}, {'tool_use': [{'name': 'bash', 'input': {'command': 'pwd'}}]},
    {}, {'tool_use': [{'name': 'bash', 'input': {'command': 'echo hi-there'}}]}, {}])
inp = 'y\ny\na\nWhat is in the README?\nRun ls\ny\nRun pwd\na\nRun echo\n/title CLI chat\n/model haiku\n/folders\n/cost\n/quit\n'
code, out, err = run([], stdin=inp)
open(DIR + '/session.txt', 'w').write(out)   # for reading by eye
check(code == 0 and ('Share %s with Claude?' % PROJ) in out and 'Shared: %s (read & write, asks before commands)' % PROJ in out,
      'asks to share the folder (defaults: change files, ask before commands); the banner says so')
check(u'▸ Read proj/README.md'.encode('utf-8') in out and 'Results:      1\t# Proj' in out, 'Claude reads a file: the call, then the answer')
check(out.count('Claude wants to run a command in') == 2 and '$ ls' in out and '$ pwd' in out and '$ echo' not in out,
      'commands ask first (ls, pwd); after "always" no more asking')
check('README.md' in out and PROJ in out and 'hi-there' in out, 'the commands ran (their output reached Claude)')
check('Commands in proj now run without asking' in out and any(g['path'] == PROJ and g['commands'] == 2 and g['write'] for g in grants()),
      '"always" is saved for the folder (shared with the app)')
check('Renamed: CLI chat' in out and 'Model: Claude Haiku 5.5' in out and '(read & write, runs commands)' in out and 'so far' in out,
      '/title, /model, /folders, /cost')
c = chat_titled('CLI chat')
check(c is not None and c['model'] == 'claude-haiku-5-5' and PROJ in [f['path'] for f in c.get('messages') and
      [m for m in c['messages'] if m['role'] == 'system'][0]['meta']['folders']], 'the chat is saved: title, model, its shared folder')
check(all(r.get('status') == 200 and not r.get('input_transformations') for r in reqlog()[-8:]), 'every request accepted, nothing earlier edited')

# --- continue, resume ---
code, out, err = run(['-c'], stdin='Again\n/quit\n')
last = reqlog()[-1]['body']['messages']
check(code == 0 and 'Share ' not in out and 'Echo: Again' in out and len(last) > 10, '-c continues this folder\'s chat (no share question again)')
code, out, err = run(['-r', 'CLI chat', '-p', 'From resume'], cwd=OTHER)
check(code == 0 and out.strip() == 'Echo: From resume', '-r finds a chat by title')

# --- finding chats from inside ---
code, out, err = run([], stdin='/chats\n/open 1\n/history 3\n/open Hello\n/share\n/folders\n/quit\n')
open(DIR + '/chats.txt', 'w').write(out)
check(code == 0 and 'earlier chat' in out and 'in this folder: /chats lists them, /open 1 for the latest' in out, 'the banner points at earlier chats in this folder')
check('  1  ' in out and 'CLI chat' in out and '(here)' in out and '/open <number> to switch to one.' in out, '/chats: numbered, newest first, "(here)" for this folder')
check('> From resume' in out and 'Echo: From resume' in out, '/open 1: that chat, with its last messages')
check("isn't shared in this chat: /share adds it" in out and 'Shared: %s' % PROJ in out and '(read & write, runs commands)' in out,
      '/open by title words; a chat without this folder says so; /share adds it')
c = chat_titled('Hello')
check(c is not None, 'the switched-to chat is still there')

# --- Ctrl-C stops a reply ---
script([{'chunk': 2, 'delay': 0.08, 'text': 'A slow reply that goes on and on and on for quite a while, word by word, until it is stopped.'}])
p = subprocess.Popen([CLI, '--no-folder'], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, cwd=PROJ, env=ENV)
got = []
def reader():
    while True:
        b = p.stdout.read(1)
        if not b: break
        got.append(b)
th = threading.Thread(target=reader); th.daemon = True; th.start()
p.stdin.write('slow please\n'); p.stdin.flush()
for i in range(100):
    if 'A slow' in ''.join(got): break
    time.sleep(0.1)
time.sleep(0.3)
os.kill(p.pid, signal.SIGINT)
for i in range(50):
    if 'Stopped.' in ''.join(got): break
    time.sleep(0.1)
p.stdin.write('/quit\n'); p.stdin.flush()
p.wait(); th.join(5)
text = ''.join(got)
check(p.returncode == 0 and 'Stopped.' in text and 'until it is stopped.' not in text, 'Ctrl-C stops the reply; the session goes on')

# --- busy elsewhere ---
c = chat_titled('CLI chat')
sleeper = subprocess.Popen(['/bin/sleep', '60'])
lock = SUPPORT + '/Conversations/%s.lock' % c['id']
open(lock, 'w').write('%d\nppcCode\n' % sleeper.pid)
code, out, err = run(['-r', 'CLI chat', '-p', 'x'])
check(code == 1 and 'busy in ppcCode' in err, 'a chat the app is replying in: not touched (%s)' % err.strip())
sleeper.terminate(); sleeper.wait()
code, out, err = run(['-r', 'CLI chat', '-p', 'Now'])
check(code == 0 and out.strip() == 'Echo: Now' and not os.path.exists(lock), 'once that program is gone: works again, its stale mark removed')

# --- declining ---
code, out, err = run([], stdin='n\n/quit\n', cwd=OTHER)
check(code == 0 and 'Not shared' in out and not any(g['path'] == OTHER for g in grants()), 'declining to share: nothing saved, no folder in the chat')

ctl('/_ctl/quit', {})
fake.wait()
print '%d checks, %d failed' % (checks[0], checks[1])
sys.exit(1 if checks[1] else 0)
