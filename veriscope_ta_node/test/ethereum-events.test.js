'use strict';
const test = require('node:test');
const assert = require('node:assert');
const { Interface } = require('ethers');
const EthereumEvents = require('../lib/ethereum-events');

test('event values keep their argument names and survive JSON', async () => {
  const abi = ['event Sample(address trustAnchorAddress, string _keyValuePairName, uint256 _effectiveTime, uint8[4] _ipv4Address, bool _isManaged)'];
  const address = '0x43E56edA913216666DA92Bc27a874D967F3Cb206';
  const iface = new Interface(abi);
  const { topics, data } = iface.encodeEventLog('Sample', [address, 'API_URL', 1700000000n, [10, 0, 0, 1], true]);
  const provider = {
    getLogs: async () => [{ address, topics, data, blockHash: '0xaa', blockNumber: 5, transactionHash: '0xbb', transactionIndex: 0, index: 0 }],
    getBlock: async () => ({ timestamp: 1, prefetchedTransactions: [] })
  };
  const [event] = await new EthereumEvents(provider, [{ name: 'C', address, abi }])._getEvents(1, 10);

  assert.deepStrictEqual(JSON.parse(JSON.stringify(event.values)), {
    trustAnchorAddress: address,
    _keyValuePairName: 'API_URL',
    _effectiveTime: '1700000000',
    _ipv4Address: ['10', '0', '0', '1'],
    _isManaged: true
  });
});

test('a restart during a poll delivers every block once, from the new position', async () => {
  let release;
  let head = 30;
  let first = true;
  const provider = {
    getBlockNumber: async () => {
      if (first) { first = false; await new Promise(resolve => { release = resolve; }); }
      return head;
    },
    getLogs: async () => []
  };
  const ee = new EthereumEvents(provider, [], { confirmations: 0, pollInterval: 1 });
  const seen = [];
  ee.on('block.confirmed', (number, events, done) => { seen.push(number); done(); done(); });

  ee.start(10);
  ee.stop();
  ee.start(25);
  release();
  await new Promise(resolve => setTimeout(resolve, 30));
  head = 32;
  await new Promise(resolve => setTimeout(resolve, 30));
  ee.stop();

  assert.deepStrictEqual(seen, [25, 26, 27, 28, 29, 30, 31, 32]);
});

test('calling done twice does not start two blocks at once', async () => {
  const provider = { getBlockNumber: async () => 20, getLogs: async () => [] };
  const ee = new EthereumEvents(provider, [], { confirmations: 0, pollInterval: 1000 });
  const seen = [];
  let active = 0;
  let most = 0;
  ee.on('block.confirmed', async (number, events, done) => {
    most = Math.max(most, ++active);
    seen.push(number);
    await new Promise(resolve => setImmediate(resolve));
    active--;
    done();
    done();
  });
  ee.start(1);
  await new Promise(resolve => setTimeout(resolve, 60));
  ee.stop();

  assert.strictEqual(most, 1);
  assert.deepStrictEqual(seen, Array.from({ length: 20 }, (_, i) => i + 1));
});
