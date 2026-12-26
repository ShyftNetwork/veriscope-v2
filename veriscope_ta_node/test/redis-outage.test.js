'use strict';
const test = require('node:test');
const assert = require('node:assert');
const net = require('node:net');
const { spawn } = require('node:child_process');
const path = require('node:path');

// utility.js is loaded by the API and by every worker process
test('a Redis outage does not end the process', async () => {
  const server = net.createServer(socket => socket.on('error', () => {}));
  await new Promise(r => server.listen(0, '127.0.0.1', r));
  const port = server.address().port;
  await new Promise(r => server.close(r)); // nothing listens here now

  const abi = path.join(__dirname, 'fixtures/');
  const env = { ...process.env, REDIS_URI: `redis://127.0.0.1:${port}`, HTTP: 'http://127.0.0.1:1', CONTRACTS: abi, TRUST_ANCHOR_PK: '11'.repeat(32), TRUST_ANCHOR_ACCOUNT: 'x', LOG_LEVEL: 'silent' };
  for (const c of ['MANAGER', 'STORAGE', 'EXTRA_DATA_UNIQUE', 'EXTRA_DATA_GENERIC']) env[`TRUST_ANCHOR_${c}_CONTRACT_ADDRESS`] = '0x' + '1'.repeat(40);
  const child = spawn(process.execPath, ['-e', "require('./utility'); setTimeout(() => { console.log('alive'); process.exit(0); }, 1500)"], { cwd: path.join(__dirname, '..'), env });
  let out = '';
  child.stdout.on('data', d => { out += d; });
  child.stderr.on('data', d => { out += d; });
  const code = await new Promise(r => child.on('exit', r));
  assert.equal(code, 0, out);
  assert.match(out, /alive/);
});
