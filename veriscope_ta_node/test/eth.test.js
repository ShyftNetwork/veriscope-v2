'use strict';
const test = require('node:test');
const assert = require('node:assert');
const { ethers, normalizePrivateKey, toJsonSafe } = require('../lib/eth');

const KEY = '11'.repeat(32);

test('private keys work with and without 0x', () => {
  for (const key of [KEY, '0x' + KEY, '0X' + KEY, ` ${KEY}\n`]) {
    assert.strictEqual(normalizePrivateKey(key), '0x' + KEY);
  }
});

test('a wrong private key does not appear in the error', () => {
  for (const key of [KEY.slice(0, -1) + 'g', KEY.slice(1), KEY + '1']) {
    assert.throws(() => normalizePrivateKey(key), err => !err.message.includes('1111'));
  }
});

test('an array with one entry stays an array', () => {
  const coder = ethers.AbiCoder.defaultAbiCoder();
  for (const list of [[], ['a'], ['a', 'b']]) {
    const [value] = coder.decode(['string[]'], coder.encode(['string[]'], [list]));
    assert.deepStrictEqual(toJsonSafe(value), list);
  }
});
