'use strict';
const test = require('node:test');
const assert = require('node:assert');
const { sendWithNonce, isStuck, isLastAttempt } = require('../lib/transactions');
const { asciiToHex, hexToAscii } = require('../lib/eth');

const store = entries => { const m = new Map(entries); return { get: async k => m.get(k), set: async (k, v) => { m.set(k, v); }, delete: async k => m.delete(k), m }; };
const chain = (next, known = null) => ({ getTransactionCount: async () => next, getTransaction: async () => known });

test('a missing memo is written as empty, not as the word "undefined"', () => {
  for (const memo of [undefined, null, '']) assert.equal(asciiToHex(memo), '0x00');
  assert.equal(hexToAscii(asciiToHex('memo 0')), 'memo 0');
});

test('after a failed transaction, the next one uses the same number', async () => {
  const s = store([['nonceCount_A', 7]]);
  await assert.rejects(sendWithNonce(s, chain(7), 'A', async () => { throw new Error('reverted'); }), /reverted/);
  const used = [];
  for (let i = 0; i < 2; i++) await sendWithNonce(s, chain(99), 'A', async n => { used.push(n); return 'ok'; });
  assert.deepEqual(used, [7, 8]);
});

test('when the stored number is wrong or gone, the chain decides', async () => {
  const s = store([['nonceCount_A', 3]]);
  await assert.rejects(sendWithNonce(s, chain(9), 'A', async () => { throw new Error('nonce too low'); }));
  assert.equal(s.m.get('nonceCount_A'), 9);
  s.m.clear();
  assert.equal(await sendWithNonce(s, chain(9), 'A', async n => n), 9);
  assert.equal(s.m.get('nonceCount_A'), 10);
});

test('when the chain cannot be reached, the number is asked again next time', async () => {
  const s = store([['nonceCount_A', 3]]);
  const down = { getTransactionCount: async () => { throw new Error('down'); } };
  await assert.rejects(sendWithNonce(s, down, 'A', async () => { throw new Error('no connection'); }), /no connection/);
  assert.equal(s.m.has('nonceCount_A'), false);
});

test('an empty transaction is only for one the chain has lost', async () => {
  const tx = { hash: '0x1', from: 'A', nonce: 5 };
  assert.equal(await isStuck(chain(5, { hash: '0x1' }), tx), false, 'still waiting');
  assert.equal(await isStuck(chain(6), tx), false, 'number already used');
  assert.equal(await isStuck(chain(5), tx), true, 'lost');
});

test('only the last failed check counts', () => {
  assert.deepEqual([1, 4, 5].map(attemptsMade => isLastAttempt({ attemptsMade, opts: { attempts: 5 } })), [false, false, true]);
});
