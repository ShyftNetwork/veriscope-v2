'use strict';

const key = address => `nonceCount_${address}`;

// The chain refused this number because another transaction already has it
const numberIsTaken = err => ['NONCE_EXPIRED', 'REPLACEMENT_UNDERPRICED'].includes(err.code) ||
  /nonce too low|OldNonce|ReplacementNotAllowed|replacement transaction underpriced/i
    .test([err.shortMessage, err.error && err.error.message, err.info && err.info.error && err.info.error.message].join());

// Sends one transaction with the next number (nonce) of this account. If it fails, the number
// was not used: counting on would leave a gap, and every later transaction would wait forever.
// Several processes send for the same account, so a number can be taken in the meantime.
async function sendWithNonce(store, provider, address, send, tries = 5) {
  let nonce = await store.get(key(address));
  if (!Number.isInteger(nonce)) nonce = await provider.getTransactionCount(address, 'pending');
  let result;
  try {
    result = await send(nonce);
  } catch (err) {
    // The chain knows which number is next. If it cannot be reached either, ask it next time.
    const next = await provider.getTransactionCount(address, 'pending').catch(() => undefined);
    if (next === undefined) await store.delete(key(address)); else await store.set(key(address), next);
    if (tries > 1 && next !== undefined && next !== nonce && numberIsTaken(err)) {
      return sendWithNonce(store, provider, address, send, tries - 1);
    }
    throw err;
  }
  // It is on its way. An error here must not make the caller send it again.
  await store.set(key(address), nonce + 1).catch(() => {});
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
