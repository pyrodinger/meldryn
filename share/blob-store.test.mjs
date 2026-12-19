import test from 'node:test';
import assert from 'node:assert/strict';
import { blobStore } from './blob-store.mjs';

function fixture() {
  const files = new Map();
  const store = blobStore({
    async get(path, options) {
      assert.deepEqual(options, { access: 'private', useCache: false });
      return files.has(path) ? { statusCode: 200, stream: new Response(files.get(path)).body } : null;
    },
    async put(path, value, options) {
      assert.equal(options.access, 'private');
      assert.equal(options.addRandomSuffix, false);
      if (files.has(path) && !options.allowOverwrite) throw new Error('conflict');
      files.set(path, value);
    },
  });
  return { files, store };
}

test('private snapshots are create-only and cannot be restored by a late upload', async () => {
  const { files, store } = fixture();
  const body = '{"title":"Fictional"}';
  assert.equal(await store.read('id'), null);
  assert.equal(await store.publish('id', body), true);
  assert.equal(await store.publish('id', '{}'), false);
  assert.equal((await store.read('id')).body, body);
  await store.revoke('id');
  assert.equal(await store.publish('id', body), false);
  assert.equal((await store.read('id')).body, null);
  assert.deepEqual([...files.values()], ['{"revoked":true}']);
  await store.revoke('late');
  assert.equal(await store.publish('late', body), false);
});

test('unconfirmed writes and revocations fail closed', async () => {
  const broken = blobStore({ get: async () => null, put: async () => { throw new Error('offline'); } });
  await assert.rejects(broken.publish('id', '{}'), /offline/);
  const stale = blobStore({ get: async () => null, put: async () => {} });
  await assert.rejects(stale.revoke('id'), /unconfirmed/);
});
