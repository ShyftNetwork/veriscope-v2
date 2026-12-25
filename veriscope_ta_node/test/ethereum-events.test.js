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
