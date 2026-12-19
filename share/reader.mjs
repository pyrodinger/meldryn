const shareDate = new Intl.DateTimeFormat('en-GB', {
  day: 'numeric', month: 'short', year: 'numeric', timeZone: 'UTC',
});

const entities = { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' };

function escape(text) {
  return text.replace(/[&<>"']/g, ch => entities[ch]);
}

// Format only text. Message content never becomes a URL, an attribute or executable markup.
function inline(text) {
  return escape(text).replace(/`[^`\n]+`|\*\*[^*\n]+\*\*/g, part =>
    part.startsWith('`')
      ? `<code>${part.slice(1, -1)}</code>`
      : `<strong>${part.slice(2, -2)}</strong>`
  );
}

function messageBody(text) {
  const fragments = [];
  let opening;
  let start = 0;
  for (const match of text.matchAll(/^ {0,3}(`{3,}|~{3,})([^\r\n]*)\r?(?:\n|$)/gm)) {
    const [, marker, info] = match;
    if (!opening) {
      if (info.trim() && !/^[\w.+#-]+$/.test(info.trim())) continue;
      fragments.push(inline(text.slice(start, match.index)));
      opening = marker;
      start = match.index + match[0].length;
    } else if (marker.startsWith(opening) && !info.trim()) {
      fragments.push(`<pre><code>${escape(text.slice(start, match.index))}</code></pre>`);
      opening = null;
      start = match.index + match[0].length;
    }
  }
  const tail = text.slice(start);
  fragments.push(opening ? `<pre><code>${escape(tail)}</code></pre>` : inline(tail));
  return fragments.join('');
}

function renderMessage(message) {
  const content = `<div dir="auto" class="text">${messageBody(message.text)}</div>`;
  if (message.author === 'user') {
    return `<article class="prompt" aria-label="User">${content}</article>`;
  }
  const role = message.role ? `<span>${escape(message.role)}</span>` : '';
  return `<article class="reply ${escape(message.provider)}">
    <h2><bdi>${escape(message.model)}</bdi>${role}</h2>
    ${content}
  </article>`;
}

function transcript(snapshot, createdAt) {
  const count = snapshot.messages.length;
  return `<main>
    <h1 dir="auto">${escape(snapshot.title)}</h1>
    <p class="details">Shared <time datetime="${escape(createdAt)}">${shareDate.format(new Date(createdAt))}</time>
      <span aria-hidden="true">·</span> ${count} ${count === 1 ? 'message' : 'messages'}</p>
    <section aria-label="Messages" data-nosnippet>${snapshot.messages.map(renderMessage).join('\n')}</section>
  </main>`;
}

const linkIcon = `<svg aria-hidden="true" width="14" height="14" viewBox="0 0 24 24" fill="none"
    stroke="currentColor" stroke-width="2" stroke-linecap="round">
  <path d="M10 13a5 5 0 0 0 7.5.5l3-3a5 5 0 0 0-7-7l-2 2M14 11a5 5 0 0 0-7.5-.5l-3 3a5 5 0 0 0 7 7l2-2"/>
</svg>`;

const unavailable = `<main class="unavailable">
  ${linkIcon}
  <h1>This chat is unavailable</h1>
  <p>The link is invalid or has been turned off. Ask the sender for a new one.</p>
</main>`;

function preview(origin) {
  const image = escape(origin) + '/assets/preview.png';
  return `<meta name="description" content="Read a shared conversation on Meldryn.">
  <meta property="og:type" content="website">
  <meta property="og:site_name" content="Meldryn">
  <meta property="og:title" content="Shared conversation">
  <meta property="og:description" content="Read a shared conversation on Meldryn.">
  <meta property="og:image" content="${image}">
  <meta property="og:image:width" content="1200">
  <meta property="og:image:height" content="630">
  <meta property="og:image:alt" content="An illustration of a team chat in Meldryn">
  <meta name="twitter:card" content="summary_large_image">
  <meta name="twitter:title" content="Shared conversation">
  <meta name="twitter:image" content="${image}">`;
}

export function renderPage({ snapshot, createdAt, origin }) {
  return `<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <meta name="color-scheme" content="light dark">
  <meta name="robots" content="noindex, nofollow, noarchive, nosnippet">
  <meta name="referrer" content="no-referrer">
  <meta name="format-detection" content="telephone=no, address=no, email=no">
  <title>${snapshot ? 'Shared conversation' : 'Chat unavailable'} · Meldryn</title>
  ${snapshot ? preview(origin) : ''}
  <link rel="icon" type="image/svg+xml" href="/assets/symbol-black.svg">
  <link rel="stylesheet" href="/assets/reader.css">
</head>
<body>
  <header>
    <img src="/assets/lockup-horizontal-black.svg" width="128" height="41" alt="Meldryn">
    ${snapshot ? `<span>${linkIcon}View only</span>` : ''}
  </header>
  ${snapshot ? transcript(snapshot, createdAt) : unavailable}
</body>
</html>`;
}
