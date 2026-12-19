import { createHash } from 'node:crypto';
import { renderPage } from './reader.mjs';

const maxBytes = 2 * 1024 * 1024;
const localHosts = new Set(['127.0.0.1', '[::1]', 'localhost']);

export function publicOrigin(value) {
  const url = new URL(value);
  if ((url.protocol !== 'https:' && !(url.protocol === 'http:' && localHosts.has(url.hostname))) ||
      url.username || url.password || url.href !== url.origin + '/') {
    throw new Error('Set PUBLIC_ORIGIN to an HTTPS origin, or HTTP on loopback for local testing.');
  }
  return url.origin;
}

function text(value, limit) {
  return typeof value === 'string' && value.trim().length > 0 && value.isWellFormed() &&
    !value.includes('\0') && (!limit || (value.length <= limit * 2 && Array.from(value).length <= limit));
}

function only(value, keys) {
  return value && typeof value === 'object' && !Array.isArray(value) &&
    Object.keys(value).every(key => keys.includes(key));
}

// Construct the published object in a fixed key order so a retried Swift
// request with differently ordered fields still identifies the same snapshot.
function snapshotOf(input) {
  if (!only(input, ['title', 'messages']) || !text(input.title, 512) ||
      !Array.isArray(input.messages) || !input.messages.length || input.messages.length > 5000) return null;
  const messages = [];
  for (const m of input.messages) {
    if (!text(m?.text)) return null;
    if (m.author === 'user' && only(m, ['author', 'text'])) {
      messages.push({ author: 'user', text: m.text });
    } else if (m.author === 'assistant' && only(m, ['author', 'text', 'model', 'provider', 'role']) &&
               text(m.model, 128) && ['openai', 'claude', 'grok'].includes(m.provider) &&
               (m.role === undefined || text(m.role, 64))) {
      messages.push({ author: 'assistant', text: m.text, model: m.model, provider: m.provider, role: m.role });
    } else return null;
  }
  return { title: input.title, messages };
}

async function readSnapshot(req) {
  if (req.headers['content-type']?.split(';')[0].trim().toLowerCase() !== 'application/json' ||
      req.headers['content-encoding']) return { status: 415 };
  if (Number(req.headers['content-length']) > maxBytes) return { status: 413 };
  const chunks = [];
  let length = 0;
  for await (const chunk of req.iterator({ destroyOnReturn: false })) {
    length += chunk.length;
    if (length > maxBytes) return { status: 413 };
    chunks.push(chunk);
  }
  try {
    const str = new TextDecoder('utf-8', { fatal: true }).decode(Buffer.concat(chunks));
    const snapshot = snapshotOf(JSON.parse(str));
    return snapshot ? { snapshot } : { status: 400 };
  } catch {
    return { status: 400 };
  }
}

function ownerID(req) {
  if (req.headersDistinct && req.headersDistinct.authorization?.length !== 1) return null;
  const token = /^Bearer ([A-Za-z0-9_-]{43})$/i.exec(req.headers.authorization)?.[1];
  if (!token || Buffer.from(token, 'base64url').toString('base64url') !== token) return null;
  return createHash('sha256').update(token).digest('base64url');
}

function writeLimiter(clientAddress) {
  const counts = new Map();
  let until = 0;
  return req => {
    const now = Date.now();
    if (now >= until) {
      counts.clear();
      until = now + 60_000;
    }
    // Do not trust client-supplied forwarding headers. Behind a proxy, also
    // enforce per-client limits at the edge. Reserve a separate revoke budget.
    const key = req.method + clientAddress(req);
    const used = counts.get(key) || 0;
    if (used >= 60 || (!used && counts.size >= 4096)) return false;
    counts.set(key, used + 1);
    return true;
  };
}

export function shareHandler({ origin, store, files = new Map(), clientAddress = req => req.socket.remoteAddress }) {
  origin = publicOrigin(origin);
  const canWrite = writeLimiter(clientAddress);
  return async (req, res) => {
    const path = req.url.split('?', 1)[0];
    const method = req.method;
    res.setHeader('Cache-Control', 'private, no-store');
    res.setHeader('Referrer-Policy', 'no-referrer');
    res.setHeader('X-Robots-Tag', 'noindex, nofollow, noarchive, nosnippet');
    res.setHeader('X-Content-Type-Options', 'nosniff');
    res.setHeader('Content-Security-Policy', "default-src 'none'; style-src 'self'; img-src 'self'; font-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'");
    function send(status, body = '', type = 'text/plain; charset=utf-8') {
      if (req.complete === false) res.setHeader('Connection', 'close');
      res.writeHead(status, { 'Content-Type': type });
      if (method !== 'HEAD' && body) res.write(body);
      res.end();
    }
    try {
      if (path === '/api/shares' || path === '/api/shares/current') {
        const creating = path === '/api/shares';
        const methods = creating ? ['POST'] : ['GET', 'DELETE'];
        if (!methods.includes(method)) {
          res.setHeader('Allow', methods.join(', '));
          return send(405);
        }
        const id = ownerID(req);
        if (!id) {
          res.setHeader('WWW-Authenticate', 'Bearer');
          return send(401);
        }
        if (method !== 'GET' && !canWrite(req)) {
          res.setHeader('Retry-After', '60');
          return send(429);
        }
        if (method === 'DELETE') {
          await store.revoke(id);
          res.setHeader('X-Meldryn-Revoked', id);
          return send(204);
        }
        let body;
        let created = false;
        if (creating) {
          const { snapshot, status } = await readSnapshot(req);
          if (!snapshot) return send(status);
          body = JSON.stringify(snapshot);
          created = await store.publish(id, body);
        }
        const row = await store.read(id);
        if (!row) return send(404, JSON.stringify({ id, state: 'missing' }), 'application/json');
        if (row.body === null) return send(410, JSON.stringify({ id, state: 'revoked' }), 'application/json');
        if (creating && row.body !== body) return send(409);
        const { title, messages } = JSON.parse(row.body);
        return send(created ? 201 : 200, JSON.stringify({ id, title, count: messages.length }), 'application/json');
      }
      if (method !== 'GET' && method !== 'HEAD') {
        res.setHeader('Allow', 'GET, HEAD');
        return send(405);
      }
      const asset = files.get(path);
      if (asset) return send(200, asset.body, asset.type);
      if (!path.startsWith('/s/')) return send(404);
      const id = /^\/s\/([A-Za-z0-9_-]{43})$/.exec(path)?.[1];
      const row = id && await store.read(id);
      const snapshot = row?.body ? JSON.parse(row.body) : null;
      const html = renderPage({ snapshot, createdAt: row?.createdAt, id: snapshot ? id : null, origin });
      return send(snapshot ? 200 : 404, html, 'text/html; charset=utf-8');
    } catch {
      // Exceptions may contain a URL, token or a part of the submitted body.
      if (!res.headersSent) send(503);
      else res.destroy();
    }
  };
}
