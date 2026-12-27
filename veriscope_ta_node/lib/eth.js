'use strict';
// Shared ethers v6 helpers for the TA node.
const { ethers } = require('ethers');

// TRUST_ANCHOR_PK is stored without a 0x prefix (see ta-node-env). ethers v5
// tolerated that; v6 does not, so normalise everywhere a key is used.
function normalizePrivateKey(pk) {
  if (pk === undefined || pk === null) return pk;
  pk = String(pk).trim().replace(/^0x/i, '');
  // ethers would put the value, so nearly the whole key, in its error message
  if (!/^[0-9a-f]{64}$/i.test(pk)) throw new Error('Invalid private key: expected 64 hex characters');
  return '0x' + pk;
}

function addressOfPrivateKey(pk) {
  return new ethers.Wallet(normalizePrivateKey(pk)).address;
}

// Pick the private key whose address matches `address` from the CSV env list.
function privateKeyForAddress(csv, address) {
  const want = String(address || '').toUpperCase();
  return (csv || '').split(',').map(s => s.trim()).filter(Boolean)
    .find(pk => addressOfPrivateKey(pk).toUpperCase() === want);
}

// A JsonRpcProvider for a private Aura chain: skip repeated eth_chainId probes.
function makeProvider(url) {
  return new ethers.JsonRpcProvider(url, undefined, { staticNetwork: true });
}

// Deep-convert bigint / ethers Result / Uint8Array into JSON-serialisable data.
// Jobs are stored in Redis via JSON.stringify and webhooks are sent as JSON, and
// neither can carry a bigint.
function toJsonSafe(value) {
  if (typeof value === 'bigint') return value.toString();
  if (value === null || value === undefined) return value;
  if (value instanceof Uint8Array) return ethers.hexlify(value);
  if (typeof value === 'object' && typeof value.toJSON === 'function' && !(value instanceof Date)) {
    return toJsonSafe(value.toJSON());
  }
  if (typeof value === 'object' && typeof value.toArray === 'function') {
    try {
      const obj = value.toObject();
      // ethers names the only entry of a one-element array "_"
      if (Object.keys(obj).length && Object.keys(obj).join() !== '_') {
        const out = {};
        for (const k of Object.keys(obj)) out[k] = toJsonSafe(obj[k]);
        return out;
      }
    } catch (e) { /* positional-only */ }
    return value.toArray().map(toJsonSafe);
  }
  if (Array.isArray(value)) return value.map(toJsonSafe);
  if (typeof value === 'object') {
    const out = {};
    for (const k of Object.keys(value)) out[k] = toJsonSafe(value[k]);
    return out;
  }
  return value;
}

// web3 1.x utils.hexToAscii / asciiToHex / hexToBytes / bytesToHex equivalents
function hexToAscii(hex) {
  if (hex === undefined || hex === null) return '';
  let h = String(hex);
  if (h.startsWith('0x') || h.startsWith('0X')) h = h.slice(2);
  let out = '';
  for (let i = 0; i < h.length; i += 2) out += String.fromCharCode(parseInt(h.substr(i, 2), 16));
  return out;
}
function asciiToHex(str) {
  if (!str) return '0x00'; // as web3 did; String(undefined) would write the word "undefined" on chain
  let hex = '';
  for (const ch of String(str)) hex += ch.charCodeAt(0).toString(16).padStart(2, '0');
  return '0x' + hex;
}
function bytesToHex(bytes) {
  if (typeof bytes === 'string') return bytes.startsWith('0x') ? bytes : '0x' + bytes;
  return ethers.hexlify(Uint8Array.from(bytes));
}

module.exports = { ethers, normalizePrivateKey, addressOfPrivateKey, privateKeyForAddress, makeProvider, toJsonSafe, hexToAscii, asciiToHex, bytesToHex };
