import { readFileSync } from 'node:fs';
import { createServer } from 'node:http';
import { DatabaseSync } from 'node:sqlite';
import { publicOrigin, shareHandler } from './service.mjs';

function assets() {
  const files = new Map();
  for (const [type, names] of [
    ['text/css; charset=utf-8', ['reader.css']],
    ['image/png', ['preview.png']],
    ['image/svg+xml', ['openai.svg', 'claude.svg', 'grok.svg', 'lockup-horizontal-black.svg', 'symbol-black.svg']],
    ['font/ttf', ['Geist-Regular.ttf', 'Geist-Medium.ttf', 'Geist-SemiBold.ttf', 'GeistMono-Regular.ttf']],
    ['text/plain; charset=utf-8', ['OFL.txt', 'LICENSE-lobehub-icons.txt']],
  ]) {
    for (const name of names) {
      files.set('/assets/' + name, { type, body: readFileSync(new URL('./public/' + name, import.meta.url)) });
    }
  }
  return files;
}

function openStore(database) {
  const db = new DatabaseSync(database);
  db.exec(`
    PRAGMA secure_delete = ON;
    PRAGMA journal_mode = DELETE;
    CREATE TABLE IF NOT EXISTS shares (
      id TEXT PRIMARY KEY,
      body TEXT,
      createdAt TEXT
    ) STRICT;
  `);
  const get = db.prepare('SELECT body, createdAt FROM shares WHERE id = ?');
  const create = db.prepare('INSERT INTO shares VALUES (?, ?, ?) ON CONFLICT(id) DO NOTHING');
  // Retain only the ID. A delayed create must never revive a revoked URL,
  // even if the delete arrived before the upload finished.
  const revoke = db.prepare(`INSERT INTO shares (id) VALUES (?)
    ON CONFLICT(id) DO UPDATE SET body = NULL, createdAt = NULL`);
  return {
    read: id => get.get(id),
    publish: (id, body) => create.run(id, body, new Date().toISOString()).changes > 0,
    revoke: id => revoke.run(id),
    close: () => db.close(),
  };
}

export function createShareServer({ database, origin }) {
  const store = openStore(database);
  const handler = shareHandler({ origin, store, files: assets() });
  const server = createServer({ requestTimeout: 30_000, headersTimeout: 10_000 }, handler);
  server.on('close', store.close);
  return server;
}

if (import.meta.main) {
  process.umask(0o077);
  const { DATABASE, PUBLIC_ORIGIN, HOST = '127.0.0.1', PORT = '8787' } = process.env;
  if (!DATABASE || !PUBLIC_ORIGIN) throw new Error('Set DATABASE and PUBLIC_ORIGIN before starting Meldryn Share.');
  if (publicOrigin(PUBLIC_ORIGIN).startsWith('http:') && !['127.0.0.1', '::1', 'localhost'].includes(HOST)) {
    throw new Error('HTTP previews must bind to loopback.');
  }
  const server = createShareServer({ database: DATABASE, origin: PUBLIC_ORIGIN });
  server.listen(Number(PORT), HOST);
  for (const signal of ['SIGINT', 'SIGTERM']) process.once(signal, () => server.close());
}
