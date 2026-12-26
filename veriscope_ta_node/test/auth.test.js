'use strict';
const test = require('node:test');
const assert = require('node:assert');
const express = require('express');
const jwt = require('jsonwebtoken');
const { installAuth, API_AUDIENCE, ARENA_AUDIENCE } = require('../lib/auth');

const SECRET = 'test-secret-0123456789abcdef0123';
const sign = (aud, opts = { expiresIn: 60 }, secret = SECRET) => jwt.sign({ aud }, secret, opts);

async function withServer(fn) {
  const app = express();
  installAuth(app, SECRET);
  app.use((req, res) => res.send('reached ' + req.path));
  const server = app.listen(0, '127.0.0.1');
  await new Promise(r => server.once('listening', r));
  try { await fn('http://127.0.0.1:' + server.address().port); } finally { server.closeAllConnections(); server.close(); }
}
const get = (url, headers = {}, method = 'GET') => fetch(url, { headers, method, redirect: 'manual' });
const bearer = t => ({ Authorization: 'Bearer ' + t });

test('refuses to start without a secret', () => {
  assert.throws(() => installAuth(express(), ''));
});

test('signing endpoints reject missing, wrong, expired and undated tokens', () => withServer(async base => {
  const url = base + '/ta-set-key-value-pair';
  const none = await get(url);
  assert.equal(none.status, 401);
  assert.equal((await get(url, bearer(sign(API_AUDIENCE, {}, 'other-secret')))).status, 401);
  assert.equal((await get(url, bearer(sign(ARENA_AUDIENCE)))).status, 401);
  assert.equal((await get(url, bearer(sign(API_AUDIENCE, { expiresIn: -120 })))).status, 401);
  assert.equal((await get(url, bearer(sign(API_AUDIENCE, { noTimestamp: true })))).status, 401);
  assert.equal((await get(url + '?token=' + sign(API_AUDIENCE))).status, 401);
  assert.equal((await get(url, { 'Access-Control-Request-Headers': 'authorization' }, 'OPTIONS')).status, 405);
  assert.equal((await get(base + '/Arena/')).status, 401);
}));

test('signing endpoints accept a valid API token, health check is open', () => withServer(async base => {
  assert.equal((await get(base + '/ta-set-key-value-pair', bearer(sign(API_AUDIENCE)))).status, 200);
  assert.equal((await get(base + '/')).status, 200);
}));

test('arena swaps a token for a session that cannot reach the API', () => withServer(async base => {
  assert.equal((await get(base + '/arena/')).status, 401);
  assert.equal((await get(base + '/arena/?token=' + sign(API_AUDIENCE))).status, 401);
  assert.equal((await get(base + '/ARENA/', { authorization: 'Bearer ' + sign(API_AUDIENCE) })).status, 401);
  const login = await get(base + '/arena/?token=' + sign(ARENA_AUDIENCE));
  assert.equal(login.status, 302);
  assert.equal(login.headers.get('location'), '/arena');
  const cookie = login.headers.get('set-cookie').split(';')[0];
  assert.equal((await get(base + '/arena/main', { cookie })).status, 200);
  assert.equal((await get(base + '/ta-set-key-value-pair', { cookie })).status, 401);
}));
