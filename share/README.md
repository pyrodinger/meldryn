# Shared chats

Use **Share chat** in the chat header or the chat menu. Preview the whole conversation, choose **Create link**, then copy the link or open the reader. The snapshot includes complete messages and folded team replies in order. Highlighting text in the chat has no effect on the link. The snapshot is fixed when the preview opens. To replace it, stop sharing first and create a new link. The previous URL stays disabled.

The reader works without a Meldryn account, JavaScript or external assets. It supports light and dark mode, code blocks and basic inline formatting. The social card uses the same fictional conversation for everyone. See [what leaves the Mac](../docs/privacy.md#shared-chat-links).

## Production

Packaged builds use [share.meldryn.designtechie.com](https://share.meldryn.designtechie.com). Hostinger manages DNS. The Vercel project `meldryn-share` deploys only the contents of `share/`. The reader and API use `api/index.js` and the static assets use `vercel.json`. Keep the preview origin in the API and the default in `app/scripts/build-app.sh` in sync.

Connect a private Vercel Blob store to Production only. Keep previews and tests separate. The function reads snapshots by ID without caching. Stopping sharing replaces the snapshot with a revocation marker. Anyone with the reader URL can view the text. Only the original Mac holds the key to stop sharing.

The function limits writes per client within each instance. Monitor [Blob quotas](https://vercel.com/docs/vercel-blob/usage-and-pricing) and add edge limits before increasing traffic. Keep revocations available independently of uploads.

## Local verification

Use Node.js 24.2 or later with built-in SQLite. The standalone server and tests run without installing dependencies. The Vercel function uses `@vercel/blob`, installed by Vercel with `npm ci`. Run these commands from the repository root.

```sh
node --test share/*.test.mjs
PUBLIC_ORIGIN=http://127.0.0.1:8787 DATABASE=:memory: node share/server.mjs
```

In another terminal on a Mac, run the synthetic app checks against that listener.

```sh
PARITY_SHARE_LOOPBACK=http://127.0.0.1:8787 ./app/scripts/parity.sh share
```

The Swift checks use a temporary home, simulated Keychain and a real HTTP client. Without `PARITY_SHARE_LOOPBACK` the Swift suite runs offline. Stop the listener with Ctrl-C. Its in-memory links disappear on exit. For offscreen layout checks run `bash app/Tests/Visual/render.sh share-preview share-ready share-copy share-stop share-error`.

## Self-hosting

For the standalone SQLite service, replace the example domain below with a host you control. The app reads the origin from its signed Info.plist. An explicitly empty `MELDRYN_SHARE_ORIGIN` disables new links. HTTP is allowed only on loopback for development.

```sh
PUBLIC_ORIGIN=https://share.example.org DATABASE=/data/shares.sqlite HOST=127.0.0.1 PORT=8787 node share/server.mjs
```

Build the Mac app separately with the same origin.

```sh
MELDRYN_SHARE_ORIGIN=https://share.example.org ./app/scripts/build-app.sh
```

For a container, build from the `share/` directory, supply `PUBLIC_ORIGIN`, mount a writable persistent volume at `/data` for the container’s `node` user and keep port 8787 private behind HTTPS. Run one instance per database. Use a private volume with enough space for transactions and deletion. Do not serve the database as a static file.

### Operating the standalone service

- Terminate TLS at a trusted reverse proxy. Forward `/s/`, `/assets/` and `/api/shares` paths without redirects. Preserve Authorization, response status, JSON bodies, `X-Meldryn-Revoked` and cache controls. Never log request bodies, authorization headers or full share URLs. Disable caching and analytics on the reader.
- Creation is anonymous. The management key controls one link and does not identify an account. Apply per-client rate limits, a storage quota and abuse controls at the edge before opening public access. Keep revocation available independently of upload limits. The service’s own limit is 60 creates and 60 deletes per minute per direct peer, which can be a shared reverse proxy.
- A snapshot is limited to 2 MiB of JSON and 5,000 messages. Enforce a matching upload limit. The service stores readable text in SQLite. Protect the host and storage, decide how long backups can retain data and prevent restores from reactivating revoked URLs.
- Keep the original host under your control for existing links. The original Mac uses a per-link secret and the original origin from Keychain to manage a snapshot across releases. There is no account recovery service. If the key is lost, the service operator must handle removal.
