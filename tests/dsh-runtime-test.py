"""Run the packaged DSH graph with ephemeral credentials and a loopback model."""

import base64
import contextlib
import http.client
import http.server
import json
import os
from pathlib import Path
import secrets
import sqlite3
import subprocess
import sys
import tempfile
import threading
import time
import uuid


runtime, profile, domain, port, kg_port, gateway_port, model = sys.argv[1:8]
profile = Path(profile)
proxy = secrets.token_hex(32)
api_key = secrets.token_hex(32)
marker = str(uuid.uuid4())
answer = str(uuid.uuid4())


class WorkBuddy(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_POST(self):
        request = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        if (self.path != '/v1/chat/completions' or request['model'] != model
                or self.headers.get('Authorization') != 'Bearer ' + api_key):
            self.send_error(400)
            return
        self.send_response(200)
        self.send_header('Content-Type', 'text/event-stream')
        self.end_headers()
        for text, finish in [(answer, None), ('', 'stop')]:
            chunk = {'id': 'test', 'model': model, 'object': 'chat.completion.chunk',
                     'created': int(time.time()), 'choices': [{'index': 0,
                     'delta': {'role': 'assistant', 'content': text}, 'finish_reason': finish}]}
            self.wfile.write(b'data: ' + json.dumps(chunk).encode() + b'\n\n')
        self.wfile.write(b'data: [DONE]\n\n')


def request(path, credential=proxy, body=None, **extra):
    headers = {'Host': domain, 'Origin': 'https://' + domain, **extra}
    if credential is not None:
        headers['X-Dsh-Proxy-Auth'] = credential
    if body:
        headers['Content-Type'] = 'application/json'
    with contextlib.closing(http.client.HTTPConnection('127.0.0.1', int(port), timeout=10)) as conn:
        conn.request('POST' if body else 'GET', path, body=body, headers=headers)
        response = conn.getresponse()
        return response.status, response.read()


def rpc(method, **args):
    payload = {'type': 'client-request', 'rpcId': str(uuid.uuid4()), 'method': method,
               'payload': {'args': {'request': args}}}
    status, response = request('/api/' + method, body=json.dumps(payload))
    assert status == 200, (method, status)
    result = json.loads(response)['result']
    if not result['ok']:
        error = result['error']
        reason = error['message'].replace(proxy, '[redacted]').replace(api_key, '[redacted]')
        raise AssertionError((method, error['code'], reason[:600]))
    return result['value']


@contextlib.contextmanager
def boot(home, credential=proxy, expect_failure=False):
    web = home / 'profiles/web'
    web.mkdir(parents=True, exist_ok=True)
    for name in ['node_modules', 'package.json', 'cordis.patch.yml']:
        if not (web / name).exists():
            (web / name).symlink_to(profile / name)
    creds = home.parent / 'credentials'
    creds.mkdir(exist_ok=True)
    (creds / 'proxy-auth').write_text(credential)
    env = dict(PATH=os.environ['PATH'], HOME=str(home.parent), DSH_HOME=str(home),
               KG_PORT=kg_port, DSH_TELEMETRY_DISABLED='1', CREDENTIALS_DIRECTORY=str(creds),
               DSH_WORKBUDDY_API_KEY=api_key)
    with tempfile.TemporaryFile() as log:
        proc = subprocess.Popen([runtime, 'web', '--no-open'], cwd=workspace, env=env,
                                stdout=log, stderr=subprocess.STDOUT)
        try:
            for _ in range(250):
                if proc.poll() is not None:
                    assert expect_failure and proc.returncode != 0, ('DSH exited', proc.returncode)
                    break
                try:
                    status, page = request('/')
                    assert not expect_failure, 'DSH bound with invalid credential or database'
                    if status == 200 and b'<!doctype html>' in page.lower():
                        break
                except (OSError, http.client.HTTPException):
                    pass
                time.sleep(0.1)
            else:
                raise AssertionError('DSH did not reach expected startup state')
            yield
        except Exception:
            log.seek(0)
            text = log.read(8000).decode(errors='replace')
            if '?token=' not in text and proxy not in text and api_key not in text:
                print(text, file=sys.stderr)
            raise
        finally:
            if proc.poll() is None:
                proc.terminate()
                try:
                    proc.wait(timeout=15)
                except subprocess.TimeoutExpired:
                    proc.kill()
                    proc.wait()
            log.seek(0)
            output = log.read()
            assert not any(value in output for value in [proxy.encode(), api_key.encode(), b'?token='])


with tempfile.TemporaryDirectory() as tmp, http.server.ThreadingHTTPServer(
        ('127.0.0.1', int(gateway_port)), WorkBuddy) as gateway:
    root = Path(tmp)
    home = root / 'home'
    workspace = root / 'workspace'
    workspace.mkdir()
    threading.Thread(target=gateway.serve_forever, daemon=True).start()
    with boot(home):
        for path in ['/', '/?token=invalid', '/api/session/events', '/kaogong/api/status']:
            for auth in [None, secrets.token_hex(32)]:
                assert request(path, auth)[0] == 401, path
        upgrade = {'Connection': 'Upgrade', 'Upgrade': 'websocket', 'Sec-WebSocket-Version': '13',
                   'Sec-WebSocket-Key': base64.b64encode(os.urandom(16)).decode()}
        assert request('/api/remote.mux', None, **upgrade)[0] == 401
        assert request('/api/remote.mux', **upgrade)[0] == 101
        assert request('/', Origin='https://other.invalid')[0] == 403
        assert json.loads(request('/kaogong/api/status')[1])['version'] == '1.53.0'
        print('HTTP, WebSocket, origin checks and Kaogong: OK', flush=True)
        session = rpc('session/create', cwd=str(workspace))['sessionId']
        address = {'kind': 'session', 'sessionId': session}
        assert rpc('session/prompt', sessionId=session, requestId=str(uuid.uuid4()),
                   mode='queue', content=[{'type': 'text', 'text': marker}])['accepted']
        for _ in range(100):
            records = rpc('session/events', address=address, maxMessages=10)['records']
            if any(r['event']['type'] == 'assistant/message' and answer in json.dumps(r) for r in records):
                break
            time.sleep(0.1)
        else:
            raise AssertionError([r['event']['type'] for r in records])
        assert rpc('session/selectModel', sessionId=session, provider='workbuddy', model=model)['selected']['model'] == model
        db = home / 'sessions/.segments/sessions.sqlite'
        with contextlib.closing(sqlite3.connect(db.as_uri() + '?mode=ro', uri=True)) as conn:
            assert conn.execute('SELECT event_count FROM session_summary WHERE session_id=?', (session,)).fetchone()[0] > 0
        print('WorkBuddy OpenAI-compatible stream and native SQLite events: OK', flush=True)
    gateway.shutdown()
    with boot(home):
        history = json.dumps(rpc('session/events', address=address, maxMessages=10)['records'])
        assert marker in history and answer in history
        print('DSH restart and history replay: OK', flush=True)
    with boot(root / 'invalid', credential='invalid', expect_failure=True):
        pass
    broken = root / 'corrupt/sessions/.segments/sessions.sqlite'
    broken.parent.mkdir(parents=True)
    broken.write_bytes(os.urandom(8192))
    with boot(root / 'corrupt', expect_failure=True):
        pass
    print('Invalid credential and corrupt database refused: OK')
