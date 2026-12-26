'use strict';
// Minimal replacement for @0xhamachi/ethereum-events built on ethers v6.
//
// The original library pulled in web3 1.x (and with it swarm-js, tar, request
// and form-data, all with open advisories). This keeps the same public surface
// that http-api.js relies on:
//
//   const ee = new EthereumEvents(provider, contracts, options);
//   ee.on('block.confirmed', (blockNumber, events, done) => { ...; done(); });
//   ee.on('error', err => ...);
//   ee.start(startBlock); ee.stop();
//
// Event objects have the same shape as before: { name, contract, timestamp,
// blockHash, blockNumber, transactionHash, transactionIndex, from, to,
// logIndex, values }. `values` is a plain object keyed by argument name with
// uint values as decimal strings and arrays as plain arrays, which is what the
// web3 1.x `returnValues` looked like and what the queue consumers expect
// (job data has to survive JSON.stringify, so no bigint).

const EventEmitter = require('events');
const { Interface } = require('ethers');
const pLimit = require('p-limit');

const DEFAULTS = {
  pollInterval: 13000,
  confirmations: 12,
  chunkSize: 10000,
  concurrency: 10,
  backoff: 1000,
};

function toPlain(value) {
  if (typeof value === 'bigint') return value.toString();
  if (value && typeof value === 'object' && typeof value.toArray === 'function') {
    // ethers Result: prefer named keys when the ABI has them. A Result is also an
    // Array, so this has to come before the plain array check or the names are lost
    const out = {};
    let named = false;
    try {
      const obj = value.toObject();
      // ethers names the only entry of a one-element array "_"
      if (Object.keys(obj).join() === '_') return value.toArray().map(toPlain);
      for (const k of Object.keys(obj)) { out[k] = toPlain(obj[k]); named = true; }
    } catch (e) { /* positional-only result */ }
    if (!named) return value.toArray().map(toPlain);
    return out;
  }
  if (Array.isArray(value)) return value.map(toPlain);
  return value;
}

class EthereumEvents extends EventEmitter {
  constructor(provider, contracts, options = {}) {
    super();
    this._provider = provider;
    this._contracts = contracts.map(c => ({
      name: c.name,
      address: c.address,
      addressLc: c.address.toLowerCase(),
      events: c.events || null,
      iface: new Interface(c.abi),
    }));
    this._addresses = this._contracts.map(c => c.address);
    this._opts = Object.assign({}, DEFAULTS, options);
    this._running = false;
    this._queue = [];
    this._processing = false;
    this._blockCache = new Map();
    this._timer = null;
    this._run = 0;
  }

  start(startBlock) {
    this.stop();
    this._running = true;
    this._poll(startBlock !== undefined && startBlock !== null ? Number(startBlock) : undefined);
  }

  stop() {
    this._running = false;
    // A poll or block still in progress belongs to the old run and must not continue in a new one
    this._run++;
    this._queue = [];
    this._processing = false;
    if (this._timer) { clearTimeout(this._timer); this._timer = null; }
  }

  isRunning() { return this._running; }

  _schedule(fn, delay) {
    if (!this._running) return;
    this._timer = setTimeout(() => { this._timer = null; if (this._running) fn(); }, delay);
  }

  async _poll(fromBlock) {
    const run = this._run;
    try {
      const latestBlock = await this._provider.getBlockNumber();
      if (run !== this._run) return;
      if (fromBlock === undefined || Number.isNaN(fromBlock)) fromBlock = latestBlock;

      // Only ever hand out confirmed blocks (same contract as 'block.confirmed').
      const latestConfirmed = latestBlock - this._opts.confirmations;
      const toBlock = Math.min(fromBlock + this._opts.chunkSize - 1, latestConfirmed);

      if (toBlock >= fromBlock) {
        const events = await this._getEvents(fromBlock, toBlock);
        if (run !== this._run) return;
        for (let b = fromBlock; b <= toBlock; b++) {
          this._queue.push({ number: b, events: events.filter(e => e.blockNumber === b) });
        }
        this._next();
        this._schedule(() => this._poll(toBlock + 1), 0);
      } else {
        this._schedule(() => this._poll(fromBlock), this._opts.pollInterval);
      }
    } catch (err) {
      if (run !== this._run) return;
      this.emit('error', err);
      this._schedule(() => this._poll(fromBlock), this._opts.backoff);
    }
  }

  _next() {
    const block = this._queue[0];
    if (!this._running || !block || this._processing) return;
    this._processing = true;
    const run = this._run;
    let called = false;
    const done = (err) => {
      if (called || run !== this._run) return;
      called = true;
      if (err == null) this._queue.shift();
      this._processing = false;
      this._next();
    };
    this.emit('block.confirmed', block.number, block.events, done);
  }

  async _getEvents(fromBlock, toBlock) {
    const logs = await this._provider.getLogs({ address: this._addresses, fromBlock, toBlock });
    const parsed = [];
    for (const log of logs) {
      const c = this._contracts.find(x => x.addressLc === log.address.toLowerCase());
      if (!c) continue;
      let desc;
      try { desc = c.iface.parseLog({ topics: Array.from(log.topics), data: log.data }); } catch (e) { desc = null; }
      if (!desc) continue;
      if (c.events && !c.events.includes(desc.name)) continue;
      parsed.push({ log, contract: c, desc });
    }
    if (!parsed.length) return [];

    const hashes = [...new Set(parsed.map(p => p.log.blockHash))];
    const limit = pLimit(this._opts.concurrency);
    const blocks = await Promise.all(hashes.map(h => limit(() => this._getBlock(h))));
    const byHash = new Map(hashes.map((h, i) => [h, blocks[i]]));

    return parsed.map(({ log, contract, desc }) => {
      const block = byHash.get(log.blockHash);
      const tx = block ? block.prefetchedTransactions.find(t => t.hash === log.transactionHash) : null;
      return {
        name: desc.name,
        contract: contract.name,
        timestamp: block ? block.timestamp : null,
        blockHash: log.blockHash,
        blockNumber: log.blockNumber,
        transactionHash: log.transactionHash,
        transactionIndex: log.transactionIndex,
        from: tx ? tx.from : null,
        to: log.address,
        logIndex: log.index,
        values: toPlain(desc.args),
      };
    });
  }

  async _getBlock(hash) {
    if (this._blockCache.has(hash)) return this._blockCache.get(hash);
    const block = await this._provider.getBlock(hash, true);
    if (!block) throw new Error('Block not found: ' + hash);
    this._blockCache.set(hash, block);
    if (this._blockCache.size > 100) this._blockCache.delete(this._blockCache.keys().next().value);
    return block;
  }
}

module.exports = EthereumEvents;
