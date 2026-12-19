import { get, put } from '@vercel/blob';
import { blobStore } from '../blob-store.mjs';
import { shareHandler } from '../service.mjs';

export default shareHandler({
  origin: 'https://share.meldryn.designtechie.com',
  store: blobStore({ get, put }),
  clientAddress: req => req.headers['x-vercel-forwarded-for'] || req.socket.remoteAddress,
});
