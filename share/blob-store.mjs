// A single private object per snapshot. A create never overwrites anything,
// including the small tombstone left by a successful DELETE.
export function blobStore({ get, put }) {
  const path = id => 'v1/' + id + '.json';
  const options = { access: 'private', addRandomSuffix: false, contentType: 'application/json' };

  async function read(id) {
    const result = await get(path(id), { access: 'private', useCache: false });
    if (result === null) return null;
    if (result.statusCode !== 200) throw new Error('Unexpected read status');
    const record = await new Response(result.stream).json();
    if (record.revoked === true) return { body: null, createdAt: null };
    if (!record.snapshot || !record.createdAt) throw new Error('Invalid snapshot');
    return { body: JSON.stringify(record.snapshot), createdAt: record.createdAt };
  }

  return {
    read,
    async publish(id, body) {
      const value = JSON.stringify({ snapshot: JSON.parse(body), createdAt: new Date().toISOString() });
      try {
        await put(path(id), value, { ...options, allowOverwrite: false });
        return true;
      } catch (error) {
        // A retry may see a conflict or a lost acknowledgement. Let the handler
        // compare the existing snapshot. A failed write alone proves nothing.
        if (await read(id)) return false;
        throw error;
      }
    },
    async revoke(id) {
      await put(path(id), '{"revoked":true}', { ...options, allowOverwrite: true });
      if ((await read(id))?.body !== null) throw new Error('Revocation unconfirmed');
    },
  };
}
