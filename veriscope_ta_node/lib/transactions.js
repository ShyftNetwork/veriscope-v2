'use strict';

const key = address => `nonceCount_${address}`;

// Sends one transaction with the next number (nonce) of this account. If it fails, the number
// was not used: counting on would leave a gap, and every later transaction would wait forever.
async function sendWithNonce(store, provider, address, send) {
  let nonce = await store.get(key(address));
  if (!Number.isInteger(nonce)) nonce = await provider.getTransactionCount(address, 'pending');
  let result;
  try {
    result = await send(nonce);
  } catch (err) {
    // The chain knows which number is next. If it cannot be reached either, ask it next time.
    const next = await provider.getTransactionCount(address, 'pending').catch(() => undefined);
    if (next === undefined) await store.delete(key(address)); else await store.set(key(address), next);
    throw err;
  }
  await store.set(key(address), nonce + 1);
  return result;
}

// True if the chain has lost this transaction, so its number must be used up by an empty one.
// A slow transaction is still known to the chain, and an empty one could replace it.
async function isStuck(provider, tx) {
  if (await provider.getTransaction(tx.hash)) return false;
  return await provider.getTransactionCount(tx.from, 'latest') <= tx.nonce;
}

// Bull reports every attempt that fails, also when it will try again
const isLastAttempt = job => job.attemptsMade >= (job.opts.attempts || 1);

module.exports = { sendWithNonce, isStuck, isLastAttempt };
