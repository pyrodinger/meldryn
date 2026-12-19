import assert from 'node:assert/strict';
import { createHash, randomBytes } from 'node:crypto';
import { once } from 'node:events';
import { mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { request } from 'node:http';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { createShareServer } from './server.mjs';

const origin = 'https://meldryn.example';
const example = {
  title: 'Fictional moon mission',
  messages: [
    { author: 'user', text: 'Which phases can we see?' },
    { author: 'assistant', model: 'Astra 6.3', provider: 'openai', role: 'Lead', text: 'Crescent' },
    { author: 'assistant', model: 'Opus 5.5', provider: 'claude', role: 'Reviewer', text: 'Gibbous' },
    { author: 'assistant', model: 'Grok 4.7', provider: 'grok', text: 'Full moon' },
  ],
};
const token = () => randomBytes(32).toString('base64url');
const identifier = secret => createHash('sha256').update(secret).digest('base64url');
const headers = secret => ({ authorization: 'Bearer ' + secret, 'content-type': 'application/json' });

async function serve(t, database = ':memory:') {
  const server = createShareServer({ database, origin });
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  const base = 'http://127.0.0.1:' + server.address().port;
  async function close() {
    if (!server.listening) return;
    server.close();
    await once(server, 'close');
  }
  t.after(close);
  return {
    base, close,
    read: (id, options) => fetch(base + '/s/' + id, options),
    post: (secret, data = example) => fetch(base + '/api/shares', {
      method: 'POST', headers: headers(secret), body: JSON.stringify(data),
    }),
    owner: (secret, method = 'GET') => fetch(base + '/api/shares/current', { method, headers: headers(secret) }),
  };
}

test('creating a snapshot returns a stable public read URL and exact preview metadata', async t => {
  const s = await serve(t);
  const owner = token(), id = identifier(owner);
  const status = { id, title: example.title, count: example.messages.length };
  const missing = await s.owner(owner);
  assert.equal(missing.status, 404);
  assert.equal(missing.headers.get('content-type'), 'application/json');
  assert.deepEqual(await missing.json(), { id, state: 'missing' });
  const created = await s.post(owner);
  assert.equal(created.status, 201);
  assert.deepEqual(await created.json(), status);
  assert.deepEqual(await (await s.owner(owner)).json(), status);
  const page = await s.read(id);
  assert.equal(page.status, 200);
  assert.match(page.headers.get('content-type'), /text\/html/);
  assert.match(page.headers.get('cache-control'), /no-store/);
  assert.match(page.headers.get('content-security-policy'), /default-src 'none'/);
  assert.match(page.headers.get('x-robots-tag'), /noindex/);
  assert.equal(page.headers.get('referrer-policy'), 'no-referrer');
  assert.equal(page.headers.has('set-cookie'), false);
  const html = await page.text();
  for (const { text } of example.messages) assert.ok(html.includes(text));
  assert.ok(html.includes(origin + '/assets/preview.png'));
  assert.ok(!html.includes(owner));
  const head = await s.read(id, { method: 'HEAD' });
  assert.equal(head.status, 200);
  assert.equal(await head.text(), '');
  const retry = await s.post(owner, {
    messages: example.messages.map(m => Object.fromEntries(Object.entries(m).reverse())),
    title: example.title,
  });
  assert.equal(retry.status, 200);
  assert.deepEqual(await retry.json(), status);
  assert.equal((await s.post(owner, { ...example, title: 'Different chat' })).status, 409);
  assert.equal(await (await s.read(id)).text(), html);
});

test('a viewer cannot mutate the snapshot and revoking one chat leaves others readable', async t => {
  const s = await serve(t);
  const a = token(), b = token(), id = identifier(a);
  const results = await Promise.all([s.post(a), s.post(a), s.post(b)]);
  assert.deepEqual(results.map(r => r.status).sort(), [200, 201, 201]);
  assert.equal((await s.owner(id)).status, 404);
  assert.equal((await s.read(id, { method: 'DELETE' })).status, 405);
  await s.owner(id, 'DELETE');
  assert.equal((await s.read(id)).status, 200);
  for (let retry = 0; retry < 2; retry++) {
    const removed = await s.owner(a, 'DELETE');
    assert.equal(removed.status, 204);
    assert.equal(removed.headers.get('X-Meldryn-Revoked'), id);
    assert.equal(await removed.text(), '');
  }
  for (const res of [await s.owner(a), await s.post(a)]) {
    assert.equal(res.status, 410);
    assert.equal(res.headers.get('content-type'), 'application/json');
    assert.deepEqual(await res.json(), { id, state: 'revoked' });
  }
  assert.equal((await s.read(identifier(b))).status, 200);
  const gone = await s.read(id);
  assert.equal(gone.status, 404);
  assert.equal(gone.headers.get('X-Meldryn-Revoked'), null);
  const missing = await s.read(token());
  assert.equal(missing.status, 404);
  const body = await gone.text();
  assert.ok(body.length > 0 && !body.includes(example.title) && !body.includes(id));
  assert.equal(body, await missing.text());
  assert.equal((await s.read(id, { method: 'HEAD' })).status, 404);
});

test('local storage survives a restart and erases revoked message text while preventing replay', async t => {
  const folder = mkdtempSync(join(tmpdir(), 'meldryn-share-'));
  const database = join(folder, 'shares.sqlite');
  const owner = token(), id = identifier(owner);
  let server;
  try {
    server = await serve(t, database);
    assert.equal((await server.post(owner)).status, 201);
    await server.close();
    assert.ok(!readFileSync(database).includes(owner));
    server = await serve(t, database);
    assert.match(await (await server.read(id)).text(), /Crescent/);
    assert.equal((await server.owner(owner, 'DELETE')).status, 204);
    await server.close();
    assert.ok(!readFileSync(database).includes('Crescent'));
    server = await serve(t, database);
    assert.equal((await server.post(owner)).status, 410);
    assert.equal((await server.read(id)).status, 404);
  } finally {
    await server?.close();
    rmSync(folder, { recursive: true });
  }
});

test('a cancelled creation cannot publish after a successful revoke', async t => {
  const s = await serve(t);
  const owner = token();
  const upload = request(s.base + '/api/shares', { method: 'POST', headers: headers(owner) });
  const response = once(upload, 'response');
  upload.write('{');
  assert.equal((await s.owner(owner, 'DELETE')).status, 204);
  upload.end(JSON.stringify(example).slice(1));
  const [result] = await response;
  result.resume();
  assert.equal(result.statusCode, 410);
  assert.equal((await s.read(identifier(owner))).status, 404);
});

test('unexpected keys, invalid messages, and oversized text never create a share', async t => {
  const s = await serve(t);
  const owner = token(), user = example.messages[0], bot = example.messages[1];
  for (const data of [
    {}, { ...example, folder: 'private' }, { ...example, title: ' ' }, { ...example, title: '🌙'.repeat(513) },
    { ...example, messages: [] }, { ...example, messages: Array(5001).fill(user) },
    ...[null, { ...user, role: 'owner' }, { ...user, files: [] }, { ...user, text: '\ud800' },
      { ...user, author: 'system' }, { ...bot, steps: [] }, { ...bot, role: 'r'.repeat(65) },
      { ...bot, model: 'a'.repeat(129) }, { ...bot, provider: 'unknown' },
    ].map(m => ({ ...example, messages: [m] })),
  ]) assert.equal((await s.post(owner, data)).status, 400);
  const tooLarge = { ...user, text: 'a'.repeat(2 * 1024 * 1024) };
  assert.equal((await s.post(owner, { ...example, messages: [tooLarge] })).status, 413);
  assert.equal((await s.owner(owner)).status, 404);
  const limit = { title: '🌙'.repeat(512), messages: Array(5000).fill(user) };
  assert.equal((await s.post(owner, limit)).status, 201);
});

test('requires an owner token and valid UTF-8 JSON', async t => {
  const s = await serve(t);
  const owner = token();
  const post = (body, headers) => fetch(s.base + '/api/shares', { method: 'POST', headers, body });
  for (const authorization of ['', 'Bearer wrong', 'Basic ' + owner, 'Bearer ' + 'a'.repeat(43)]) {
    assert.equal((await post('{}', { authorization })).status, 401);
  }
  assert.equal((await post('abc', { authorization: headers(owner).authorization })).status, 415);
  assert.equal((await post(Buffer.from([0xff]), headers(owner))).status, 400);
  assert.equal((await post('{', headers(owner))).status, 400);
  assert.equal((await s.owner(owner)).status, 404);
});

test('serves approved local assets only, with an explicit media type', async t => {
  const s = await serve(t);
  for (const [path, mime] of [['preview.png', 'image/png'], ['reader.css', 'text/css'],
    ['openai.svg', 'image/svg+xml'], ['Geist-Regular.ttf', 'font/ttf']]) {
    const res = await fetch(s.base + '/assets/' + path);
    assert.equal(res.status, 200);
    assert.ok(res.headers.get('content-type').startsWith(mime));
    assert.ok((await res.arrayBuffer()).byteLength > 0);
  }
  for (const path of ['/assets/..%2Fserver.mjs', '/server.mjs', '/assets/shares.sqlite', '/api/shares/current/']) {
    assert.equal((await fetch(s.base + path)).status, 404);
  }
});

test('creation bursts cannot consume the revocation budget', async t => {
  const s = await serve(t);
  const owner = token();
  for (let i = 0; i < 60; i++) assert.equal((await s.post(owner)).status, i ? 200 : 201);
  const busy = await s.post(owner);
  assert.equal(busy.status, 429);
  assert.ok(busy.headers.has('retry-after'));
  assert.equal((await s.owner(owner, 'DELETE')).status, 204);
});

test('rejects non-local HTTP origins and origins with paths or credentials', () => {
  for (const origin of ['http://insecure.example', 'https://example.test/chat', 'https://name@example.test']) {
    assert.throws(() => createShareServer({ database: ':memory:', origin }), /PUBLIC_ORIGIN/);
  }
});
