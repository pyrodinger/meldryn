import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { renderPage } from './reader.mjs';

const origin = 'https://share.example';
const id = 'private-link-id';
const createdAt = '2026-12-19T23:50:00.000Z';
const user = { author: 'user', text: 'Review the checkout' };
const lead = { author: 'assistant', model: 'Astra 6.3', provider: 'openai', role: 'Lead', text: 'Check the total' };

function view(messages, title = 'Secret title') {
  return renderPage({ snapshot: { title, messages }, createdAt, id, origin });
}

test('the preview is the same for every chat and points to the packaged cover', () => {
  const html = view([user, lead]);
  const head = html.split('</head>')[0];
  const other = renderPage({
    origin, id: 'another-id', createdAt: '2026-02-05T00:00:00.000Z',
    snapshot: { title: 'Another chat', messages: [{ author: 'user', text: 'Another prompt' }] }
  });
  assert.equal(head, other.split('</head>')[0]);
  assert.doesNotMatch(head, /Secret|Review|checkout|Astra|Lead|total|2026|private-link-id/);
  assert.match(head, /property="og:title" content="Shared conversation"/);
  assert.match(head, /property="og:image" content="https:\/\/share\.example\/assets\/preview\.png"/);
  assert.match(head, /name="twitter:card" content="summary_large_image"/);
  assert.match(head, /noindex, nofollow, noarchive, nosnippet/);
  assert.match(head, /name="referrer" content="no-referrer"/);
  const image = readFileSync(new URL('./public/preview.png', import.meta.url));
  assert.equal(image.toString('ascii', 1, 4), 'PNG');
  assert.equal(image.readUInt32BE(16), 1200);
  assert.equal(image.readUInt32BE(20), 630);
});

test('the reader preserves speaker order and roles with a UTC date and message count', () => {
  const html = view([
    user, lead,
    { author: 'assistant', model: 'Opus 5.5', provider: 'claude', role: 'Reviewer', text: 'Looks good' },
    { author: 'assistant', model: 'Grok 4.7', provider: 'grok', text: 'Seconded' }
  ]);
  assert.match(html, /View only[\s\S]+Secret title[\s\S]+19 Dec 2026[\s\S]+4 messages/);
  assert.match(html, /Review the checkout.*Astra 6\.3.*Lead.*Check the total.*Opus 5\.5.*Reviewer.*Looks good.*Grok 4\.7.*Seconded/s);
  assert.doesNotMatch(html, /private-link-id|undefined|<form|<button/);
  assert.match(view([user]), /1 message</);
});

test('a missing or revoked chat has no cached metadata or user content', () => {
  const html = renderPage({ snapshot: null, origin, id, createdAt });
  assert.equal(html, renderPage({ snapshot: null }));
  assert.match(html, /This chat is unavailable/);
  assert.match(html, /Ask the sender for a new one/);
  assert.doesNotMatch(html, /View only|<article|private-link-id|2026|og:|twitter:|preview\.png/);
});

test('untrusted text cannot create tags, active links or media requests', () => {
  const attack = '"><script>run()</script><img src="https://outside.invalid/" onerror="run()"> &';
  const html = view([
    { ...user, text: '![tracker](https://outside.invalid/) [open](javascript:run())' },
    { ...lead, model: attack, role: attack, text: attack }
  ], attack);
  assert.equal(html.match(/&lt;script&gt;run\(\)&lt;\/script&gt;/g).length, 4);
  assert.doesNotMatch(html, /<(?:script|a|audio|iframe|video|style)\b| style=/i);
  assert.deepEqual(Array.from(html.matchAll(/<[^>]+ (?:src|href)="([^"]+)"/g), m => m[1]),
    ['/assets/symbol-black.svg', '/assets/reader.css', '/assets/lockup-horizontal-black.svg']);
});

test('emphasis, inline code and multiline code retain their text without HTML interpretation', () => {
  const text = [
    '**Read** `x < y`',
    '````swift',
    '    let x = "<img>"',
    '```',
    '**literal**',
    '````',
    'After',
    '~~~',
    '<script>unclosed fence'
  ].join('\n');
  const html = view([{ ...lead, text }]);
  assert.match(html, /<strong>Read<\/strong> <code>x &lt; y<\/code>/);
  assert.ok(html.includes('<pre><code>    let x = &quot;&lt;img&gt;&quot;\n```\n**literal**\n</code></pre>After'));
  assert.ok(html.includes('<pre><code>&lt;script&gt;unclosed fence</code></pre>'));
  assert.doesNotMatch(html, /<script>/);
});

test('the stylesheet references only bundled local fonts and artwork', () => {
  const css = readFileSync(new URL('./public/reader.css', import.meta.url), 'utf8');
  assert.doesNotMatch(css, /@import/);
  for (const [, resource] of css.matchAll(/url\(([^)]+)\)/g)) {
    assert.match(resource, /^[\w-]+\.(svg|ttf)$/);
    assert.ok(readFileSync(new URL(`./public/${resource}`, import.meta.url)).length > 0);
  }
});
