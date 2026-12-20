#!/usr/bin/env node
// PhoneDive bridge: lets the PhoneDive app plan with Claude through YOUR OWN Claude Code sign-in.
//
// It runs the unmodified `claude` CLI in print mode with stream-json input and output, and streams
// the reply text to the phone. PhoneDive never sees, stores or forwards a Claude token: the CLI signs
// in by itself (`claude` then /login). Run it for yourself only. Anthropic does not allow an app to
// offer Claude.ai login to other people.
//
// Where it runs:
//   - On the phone in Termux (see docs/termux.md). The app talks to http://127.0.0.1:8765.
//   - On your computer, with `adb reverse tcp:8765 tcp:8765` so the phone's 127.0.0.1 reaches it.
//
// No dependencies. Node 18 or later.
import http from 'node:http';
import {spawn} from 'node:child_process';
import {mkdtempSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {createHash, randomUUID} from 'node:crypto';

const HOST = '127.0.0.1';
const PORT = Number(process.env.PHONEDIVE_PORT || 8765);
const CLAUDE = process.env.CLAUDE_BIN || 'claude';
const EFFORT = process.env.PHONEDIVE_EFFORT || 'low';
const EFFORTS = new Set(['low', 'medium', 'high', 'xhigh', 'max']);
const MAX_BODY = 8 * 1024 * 1024;
const IDLE_MS = 5 * 60_000;
// An empty folder, so Claude Code reads no project files, CLAUDE.md or settings.
const WORKDIR = mkdtempSync(join(tmpdir(), 'phonedive-'));

const log = (...a) => console.log(new Date().toISOString().slice(11, 23), ...a);
const keyOf = (system, model, effort) => createHash('sha256').update(model + '\0' + effort + '\0' + system).digest('hex').slice(0, 16);

// The subscription sign-in must be used, so drop variables that would switch Claude Code to API billing
// or another endpoint.
function childEnv() {
  const env = {...process.env};
  for (const k of ['ANTHROPIC_API_KEY', 'ANTHROPIC_AUTH_TOKEN', 'ANTHROPIC_BASE_URL', 'CLAUDE_CODE_USE_BEDROCK',
    'CLAUDE_CODE_USE_VERTEX']) delete env[k];
  env.MAX_THINKING_TOKENS = '0';
  return env;
}

class Session {
  constructor(system, model, effort) {
    this.key = keyOf(system, model, effort);
    this.model = model;
    this.dead = false;
    this.listener = null;
    this.buf = '';
    this.used = Date.now();
    const args = ['-p', '--input-format', 'stream-json', '--output-format', 'stream-json', '--verbose',
      '--include-partial-messages', '--model', model, '--system-prompt', system, '--tools', '',
      '--strict-mcp-config', '--setting-sources', '', '--disable-slash-commands', '--no-session-persistence',
      '--effort', effort];
    this.proc = spawn(CLAUDE, args, {cwd: WORKDIR, stdio: ['pipe', 'pipe', 'pipe'], env: childEnv()});
    this.proc.stdout.setEncoding('utf8');
    this.proc.stdout.on('data', d => {
      this.buf += d;
      let i;
      while ((i = this.buf.indexOf('\n')) >= 0) {
        const line = this.buf.slice(0, i);
        this.buf = this.buf.slice(i + 1);
        this.onLine(line);
      }
    });
    this.proc.stderr.setEncoding('utf8');
    this.proc.stderr.on('data', d => log('claude stderr:', String(d).trim().slice(0, 400)));
    this.proc.on('error', e => this.fail(e));
    this.proc.on('exit', code => this.fail(new Error('claude exited with code ' + code)));
    this.proc.stdin.on('error', () => {});
    this.queue = Promise.resolve();
  }

  // One tiny turn right after start: it opens the connection and caches the system prompt, so the
  // user's first real turn starts fast.
  prime() {
    const t0 = Date.now();
    this.queue = this.run([{type: 'text', text: 'Reply with the single word: ready'}], () => {})
      .then(() => log(`spare ready in ${Date.now() - t0} ms`), e => log('prime failed:', e.message));
    return this;
  }

  fail(error) {
    this.dead = true;
    const l = this.listener;
    this.listener = null;
    l?.fail(error);
  }

  onLine(line) {
    if (!line.trim()) return;
    let ev;
    try { ev = JSON.parse(line); } catch { return; }
    const l = this.listener;
    if (!l) return;
    if (ev.type === 'stream_event') {
      const e = ev.event;
      if (e?.type === 'content_block_delta' && e.delta?.type === 'text_delta') l.text(e.delta.text);
    } else if (ev.type === 'result') {
      this.listener = null;
      if (ev.is_error) l.fail(new Error(String(ev.result || ev.subtype || 'error')));
      else l.done(ev);
    }
  }

  turn(content, onText) {
    const next = this.queue.then(() => this.run(content, onText));
    this.queue = next.catch(() => {});
    return next;
  }

  run(content, onText) {
    if (this.dead) return Promise.reject(new Error('session ended'));
    this.used = Date.now();
    return new Promise((resolve, reject) => {
      this.listener = {text: onText, done: resolve, fail: reject};
      const msg = {type: 'user', message: {role: 'user', content}, parent_tool_use_id: null, session_id: 'default'};
      this.proc.stdin.write(JSON.stringify(msg) + '\n');
    });
  }

  kill() {
    this.dead = true;
    try { this.proc.kill(); } catch {}
  }
}

// One warm spare per system prompt and model: starting the CLI takes a second or two, so the next task
// gets a process that already started.
const spares = new Map();
const tasks = new Map();

function ensureSpare(system, model, effort) {
  const key = keyOf(system, model, effort);
  const s = spares.get(key);
  if (s && !s.dead) return;
  spares.set(key, new Session(system, model, effort).prime());
}

function take(system, model, effort) {
  const key = keyOf(system, model, effort);
  let s = spares.get(key);
  spares.delete(key);
  if (!s || s.dead) s = new Session(system, model, effort);
  return s;
}

function endTask(id) {
  const s = tasks.get(id);
  tasks.delete(id);
  s?.kill();
}

setInterval(() => {
  for (const [id, s] of tasks) if (s.dead || Date.now() - s.used > IDLE_MS) endTask(id);
}, 30_000).unref();

function readJson(req) {
  return new Promise((resolve, reject) => {
    let size = 0;
    const chunks = [];
    req.on('data', c => {
      size += c.length;
      if (size > MAX_BODY) { reject(new Error('body too large')); req.destroy(); return; }
      chunks.push(c);
    });
    req.on('end', () => {
      try { resolve(JSON.parse(Buffer.concat(chunks).toString('utf8') || '{}')); } catch { reject(new Error('invalid JSON')); }
    });
    req.on('error', reject);
  });
}

function json(res, code, body) {
  res.writeHead(code, {'content-type': 'application/json'});
  res.end(JSON.stringify(body));
}

const server = http.createServer(async (req, res) => {
  if (req.method === 'GET' && req.url === '/health') return json(res, 200, {ok: true, tasks: tasks.size, spares: spares.size});
  if (req.method !== 'POST') return json(res, 404, {error: 'not found'});
  let body;
  try { body = await readJson(req); } catch (e) { return json(res, 400, {error: e.message}); }
  const system = String(body.system || '');
  const model = String(body.model || 'sonnet');
  const effort = EFFORTS.has(body.effort) ? body.effort : EFFORT;

  if (req.url === '/warm') { ensureSpare(system, model, effort); return json(res, 200, {ok: true}); }
  if (req.url === '/end') { endTask(String(body.task || '')); return json(res, 200, {ok: true}); }
  if (req.url !== '/turn') return json(res, 404, {error: 'not found'});

  const id = String(body.task || randomUUID());
  log(`turn start task=${id.slice(0, 8)} image=${body.image ? body.image.length : 0} text=${String(body.text || '').length}`);
  let s = tasks.get(id);
  if (!s || s.dead || s.key !== keyOf(system, model, effort)) {
    s?.kill();
    s = take(system, model, effort);
    tasks.set(id, s);
  }
  // Each turn is complete in itself (task, steps so far, screen), so a fresh process loses nothing.
  const content = [];
  if (body.image) content.push({type: 'image', source: {type: 'base64', media_type: 'image/jpeg', data: String(body.image)}});
  content.push({type: 'text', text: String(body.text || '')});

  let finished = false;
  let started = false;
  const t0 = Date.now();
  let first = 0;
  res.on('close', () => {
    if (!finished) {
      // The phone cancelled the turn (the user spoke or touched the screen). Drop this process: an
      // interrupted turn could still deliver a late result.
      log(`turn cancelled after ${Date.now() - t0} ms`);
      endTask(id);
    }
  });
  try {
    await s.turn(content, text => {
      if (!started) {
        started = true;
        first = Date.now();
        res.writeHead(200, {'content-type': 'text/plain; charset=utf-8', 'cache-control': 'no-store'});
      }
      res.write(text);
    });
    finished = true;
    if (!started) res.writeHead(200, {'content-type': 'text/plain; charset=utf-8'});
    res.end();
    log(`turn ok: first text ${first ? first - t0 : -1} ms, total ${Date.now() - t0} ms, model ${model}`);
  } catch (e) {
    finished = true;
    log('turn failed:', e.message);
    endTask(id);
    if (!started) json(res, 502, {error: e.message.slice(0, 300)});
    else res.end();
  }
  ensureSpare(system, model, effort);
});

server.listen(PORT, HOST, () => log(`PhoneDive bridge on http://${HOST}:${PORT} using ${CLAUDE}`));
for (const sig of ['SIGINT', 'SIGTERM']) process.on(sig, () => {
  for (const s of spares.values()) s.kill();
  for (const s of tasks.values()) s.kill();
  process.exit(0);
});
