'use strict';
// Authentication for the TA node HTTP API. The API signs transactions with the
// trust anchor keys, so everything except the health check requires a token
// minted by the dashboard with WEBHOOK_CLIENT_SECRET (see TaNodeClient.php).
const session = require('express-session');
const { expressjwt } = require('express-jwt');

const API_AUDIENCE = 'ta-node-api';
const ARENA_AUDIENCE = 'ta-node-arena';
const ARENA_SESSION_MS = 60 * 60 * 1000;

function verifier(secret, audience, getToken) {
  // maxAge also rejects tokens that were issued without an expiry
  return expressjwt({ secret, algorithms: ['HS256'], audience, maxAge: '5m', clockTolerance: 30, getToken });
}

function bearerToken(req) {
  const match = /^Bearer (\S+)$/i.exec(req.headers.authorization || '');
  return match ? match[1] : undefined;
}

function installAuth(app, secret) {
  if (!secret) {
    throw new Error('WEBHOOK_CLIENT_SECRET is not set; refusing to start an unauthenticated signing API');
  }

  const requireApi = verifier(secret, API_AUDIENCE, bearerToken);
  const verifyArena = verifier(secret, ARENA_AUDIENCE, req => req.query.token);
  const arenaSession = session({
    name: 'arena.sid',
    secret,
    resave: false,
    saveUninitialized: false,
    cookie: { httpOnly: true, sameSite: 'lax', secure: 'auto', path: '/arena', maxAge: ARENA_SESSION_MS }
  });

  function requireArena(req, res, next) {
    arenaSession(req, res, err => {
      if (err) return next(err);
      if (req.session.arena) return next();

      verifyArena(req, res, err => {
        if (err) return next(err);
        req.session.regenerate(err => {
          if (err) return next(err);
          req.session.arena = true;
          // Drop the token from the address bar and history
          res.redirect('/arena');
        });
      });
    });
  }

  // nginx terminates TLS in front of the Arena UI
  app.set('trust proxy', 1);

  app.get('/', (req, res) => res.sendStatus(200));

  app.use((req, res, next) => {
    // express-jwt waves CORS preflights through; nothing here needs them
    if (req.method === 'OPTIONS') return res.sendStatus(405);
    if (/^\/arena(\/|$)/.test(req.path)) return requireArena(req, res, next);
    // Express also routes /ARENA to the queue UI, where an API token must not work
    if (/^\/arena(\/|$)/i.test(req.path)) return res.sendStatus(401);
    return requireApi(req, res, next);
  });

  // Never fall through to a route after a failed check
  app.use((err, req, res, next) => {
    res.status(err.name === 'UnauthorizedError' ? 401 : 500).send(err.name === 'UnauthorizedError' ? 'Unauthorized' : 'Error');
  });
}

module.exports = { installAuth, API_AUDIENCE, ARENA_AUDIENCE };
