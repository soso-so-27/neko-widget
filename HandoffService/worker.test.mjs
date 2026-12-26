import { test } from 'node:test';
import assert from 'node:assert/strict';
import worker, { createHandler, validateRecord, issueNonce, nonceValid, ownerKey, appleKeys, verifyIdentity,
  kinds, FORMAT, KEEP_SECONDS, MAX_ITEMS, APPLE_ISSUER, APPLE_KEYS_URL } from './worker.mjs';

const WEB = 'jp.nekowidget.web', APP = 'jp.nekowidget.app', ORIGIN = 'https://nekonomado.com';
const SECRET = 's'.repeat(43);
const b64u = bytes => Buffer.from(bytes).toString('base64url');
const text = value => b64u(Buffer.from(JSON.stringify(value)));

async function signer(kid = 'key-1', bits = 2048) {
  const pair = await crypto.subtle.generateKey({ name: 'RSASSA-PKCS1-v1_5', modulusLength: bits,
    publicExponent: new Uint8Array([1, 0, 1]), hash: 'SHA-256' }, true, ['sign', 'verify']);
  const jwk = { ...await crypto.subtle.exportKey('jwk', pair.publicKey), kid, use: 'sig', alg: 'RS256' };
  const sign = async (payload, header = { alg: 'RS256', kid }) => {
    const head = text(header) + '.' + text(payload);
    return head + '.' + b64u(await crypto.subtle.sign('RSASSA-PKCS1-v1_5', pair.privateKey, Buffer.from(head)));
  };
  return { jwk, sign };
}
const apple = await signer();

function store() {
  const items = new Map(), writes = [];
  return { items, writes,
    async put(key, value, options) { writes.push({ key, options }); items.set(key, { value, metadata: options?.metadata }); },
    async get(key) { return items.get(key)?.value ?? null; },
    async delete(key) { items.delete(key); },
    async list({ prefix }) {
      return { list_complete: true, keys: [...items].filter(([key]) => key.startsWith(prefix))
        .map(([name, item]) => ({ name, metadata: item.metadata })) };
    } };
}
const limiter = (allow = () => true) => ({ seen: [], async limit({ key }) { this.seen.push(key); return { success: allow(key) }; } });
function setup(change = {}) {
  let now = Date.UTC(2026, 11, 26, 3, 0, 0);
  const env = { HANDOFF_ENABLED: 'YES', WEB_CLIENT_ID: WEB, APP_BUNDLE_ID: APP, HANDOFF_KEY: SECRET, WEB_ORIGIN: ORIGIN,
    DRAFTS: store(), LIMIT_ALL: limiter(), LIMIT_OWNER: limiter(), ...change };
  const handle = createHandler({ keyFor: async kid => kid === apple.jwk.kid ? apple.jwk : null, clock: () => now });
  const call = (path, init = {}) => handle(new Request('https://handoff.example' + path, init), env);
  const token = async (aud, nonce, sub = 'apple-user-1', more = {}) => apple.sign({ iss: APPLE_ISSUER, aud, sub,
    iat: Math.floor(now / 1000), exp: Math.floor(now / 1000) + 600, nonce, ...more });
  const nonce = async () => (await (await call('/v1/nonce')).json()).nonce;
  const leave = async (record, sub = 'apple-user-1', change = {}) => {
    const value = await nonce();
    return call('/v1/drafts', { method: 'POST', headers: { 'content-type': 'application/json', origin: ORIGIN },
      body: JSON.stringify({ identityToken: await token(WEB, value, sub), nonce: value, record, ...change }) });
  };
  const app = async (path, method = 'GET', sub = 'apple-user-1', aud = APP) => {
    const value = await nonce();
    return call(path, { method, headers: { authorization: 'Bearer ' + await token(aud, value, sub), 'x-handoff-nonce': value } });
  };
  return { env, call, token, nonce, leave, app, advance: ms => { now += ms; }, now: () => now };
}
const jpeg = bytes => { const data = Buffer.alloc(bytes); data.set([0xff, 0xd8, 0xff, 0xe0]); return data.toString('base64'); };
const sample = (change = {}) => ({ format: FORMAT, version: 1, id: crypto.randomUUID(), kind: 'vet', name: 'むぎ',
  day: '2026-12-26', fields: { symptoms: '朝から食欲がない', question: '様子を見てよいか' }, jpeg: jpeg(2048), ...change });

test('closed unless every setting is present, and the default export is the same handler', async () => {
  const { env } = setup();
  for (const change of [{ HANDOFF_ENABLED: 'NO' }, { HANDOFF_ENABLED: undefined }, { HANDOFF_KEY: 'short' }, { WEB_CLIENT_ID: '' },
    { APP_BUNDLE_ID: WEB }, { WEB_ORIGIN: 'http://nekonomado.com' }, { WEB_ORIGIN: 'https://nekonomado.com/' },
    { DRAFTS: undefined }, { LIMIT_ALL: undefined }, { LIMIT_OWNER: undefined }]) {
    const response = await worker.fetch(new Request('https://handoff.example/v1/nonce'), { ...env, ...change });
    assert.equal(response.status, 503);
    assert.deepEqual(await response.json(), { error: 'HANDOFF_UNAVAILABLE' });
    assert.equal(response.headers.get('cache-control'), 'no-store');
  }
  assert.equal(env.DRAFTS.items.size, 0);
});

test('a nonce is signed, short-lived and cannot be altered', async () => {
  const now = 1_800_000_000_000, nonce = await issueNonce(SECRET, now);
  assert.match(nonce, /^[0-9a-z]+\.[A-Za-z0-9_-]{22}\.[A-Za-z0-9_-]{43}$/);
  assert.equal(await nonceValid(SECRET, nonce, now), true);
  assert.equal(await nonceValid(SECRET, nonce, now + 599_000), true);
  assert.equal(await nonceValid(SECRET, nonce, now + 600_000), false);
  assert.equal(await nonceValid('t'.repeat(43), nonce, now), false);
  const [expires, random, mac] = nonce.split('.');
  assert.equal(await nonceValid(SECRET, [(now + 3_600_000).toString(36), random, mac].join('.'), now), false);
  assert.equal(await nonceValid(SECRET, [expires, random.replace(/.$/, c => c === 'A' ? 'B' : 'A'), mac].join('.'), now), false);
  for (const bad of [undefined, null, 7, '', 'a.b', expires + '.' + random + '.!!!', 'x'.repeat(200)]) {
    assert.equal(await nonceValid(SECRET, bad, now), false);
  }
  assert.notEqual(await issueNonce(SECRET, now), nonce);
});

test('the web leaves one record and the app, with the same Apple Account, takes and removes it', async () => {
  const { env, leave, app, now } = setup();
  const record = sample();
  const left = await leave(record);
  assert.equal(left.status, 201);
  assert.equal(left.headers.get('access-control-allow-origin'), ORIGIN);
  assert.deepEqual(await left.json(), { id: record.id.toUpperCase(), expires: now() + KEEP_SECONDS * 1000 });

  // Stored under a keyed hash; the Apple user identifier itself is nowhere.
  const owner = await ownerKey(SECRET, 'apple-user-1');
  assert.deepEqual([...env.DRAFTS.items.keys()], ['d:' + owner + ':' + record.id.toLowerCase()]);
  assert.equal(JSON.stringify([...env.DRAFTS.items]).includes('apple-user-1'), false);
  assert.equal(env.DRAFTS.writes[0].options.expirationTtl, 30 * 86400);
  assert.deepEqual(env.LIMIT_OWNER.seen, [owner]);

  const list = await app('/v1/drafts');
  assert.equal(list.status, 200);
  assert.equal(list.headers.get('access-control-allow-origin'), null);
  const { items } = await list.json();
  assert.equal(items.length, 1);
  assert.equal(items[0].id, record.id.toUpperCase());
  assert.equal(items[0].expires, now() + KEEP_SECONDS * 1000);

  const taken = await app('/v1/drafts/' + record.id);
  assert.equal(taken.status, 200);
  assert.deepEqual(await taken.json(), { ...record, id: record.id.toUpperCase() });

  assert.equal((await app('/v1/drafts/' + record.id, 'DELETE')).status, 204);
  assert.equal(env.DRAFTS.items.size, 0);
  assert.equal((await app('/v1/drafts/' + record.id)).status, 404);
  assert.deepEqual(await (await app('/v1/drafts')).json(), { items: [] });
});

test('another Apple Account can neither see, read nor remove it', async () => {
  const { env, leave, app } = setup();
  const record = sample();
  assert.equal((await leave(record)).status, 201);
  assert.deepEqual(await (await app('/v1/drafts', 'GET', 'apple-user-2')).json(), { items: [] });
  assert.equal((await app('/v1/drafts/' + record.id, 'GET', 'apple-user-2')).status, 404);
  assert.equal((await app('/v1/drafts/' + record.id, 'DELETE', 'apple-user-2')).status, 204);
  assert.equal((await app('/v1/drafts', 'DELETE', 'apple-user-2')).status, 204);
  assert.equal(env.DRAFTS.items.size, 1);
  assert.equal((await app('/v1/drafts', 'DELETE')).status, 204);
  assert.equal(env.DRAFTS.items.size, 0);
});

test('a web sign-in cannot read, and an app sign-in cannot leave', async () => {
  const { env, call, token, nonce, leave, app } = setup();
  assert.equal((await leave(sample())).status, 201);
  for (const [path, method] of [['/v1/drafts', 'GET'], ['/v1/drafts', 'DELETE']]) {
    assert.equal((await app(path, method, 'apple-user-1', WEB)).status, 401);
  }
  const value = await nonce();
  const response = await call('/v1/drafts', { method: 'POST', headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ identityToken: await token(APP, value), nonce: value, record: sample() }) });
  assert.equal(response.status, 401);
  assert.deepEqual(await response.json(), { error: 'IDENTITY_UNCONFIRMED' });
  assert.equal(env.DRAFTS.items.size, 1);
});

test('identity tokens: only Apple, RS256, this audience, fresh, and bound to our nonce', async () => {
  const now = 1_800_000_000_000, seconds = now / 1000, nonce = 'n-1';
  const keyFor = async kid => kid === apple.jwk.kid ? apple.jwk : null;
  const claims = { iss: APPLE_ISSUER, aud: WEB, sub: 'user', iat: seconds, exp: seconds + 600, nonce };
  const check = token => verifyIdentity(token, { audience: WEB, nonce, keyFor, now });
  assert.equal(await check(await apple.sign(claims)), 'user');
  assert.equal(await check(await apple.sign({ ...claims, iat: seconds - 599 })), 'user');

  const other = await signer('key-1'), weak = await signer('weak', 1024);
  const hmac = await crypto.subtle.importKey('raw', Buffer.from(JSON.stringify(apple.jwk)), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
  const hsHead = text({ alg: 'HS256', kid: 'key-1' }) + '.' + text(claims);
  const good = await apple.sign(claims), [head, body, signature] = good.split('.');
  const rejected = [
    await apple.sign({ ...claims, iss: 'https://appleid.apple.com.example' }),
    await apple.sign({ ...claims, aud: APP }),
    await apple.sign({ ...claims, aud: [WEB] }),
    await apple.sign({ ...claims, sub: ' ' }),
    await apple.sign({ ...claims, sub: 'x'.repeat(256) }),
    await apple.sign({ ...claims, exp: seconds }),
    await apple.sign({ ...claims, iat: seconds - 601 }),
    await apple.sign({ ...claims, iat: seconds + 61, exp: seconds + 700 }),
    await apple.sign({ ...claims, exp: seconds + 0.5 }),
    await apple.sign({ ...claims, nonce: 'n-2' }),
    await apple.sign({ ...claims, nonce: undefined }),
    await apple.sign(claims, { alg: 'RS256', kid: 'unknown' }),
    await apple.sign(claims, { alg: 'RS256' }),
    await apple.sign(claims, { alg: 'PS256', kid: 'key-1' }),
    await other.sign(claims),
    hsHead + '.' + b64u(await crypto.subtle.sign('HMAC', hmac, Buffer.from(hsHead))),
    text({ alg: 'none', kid: 'key-1' }) + '.' + text(claims) + '.',
    head + '.' + text({ ...claims, sub: 'someone-else' }) + '.' + signature,
    head + '.' + body, good + '.x', good + '=', '', 'x'.repeat(20000), null, undefined,
  ];
  for (const token of rejected) {
    await assert.rejects(check(token), { status: 401, code: 'IDENTITY_UNCONFIRMED' }, String(token).slice(0, 60));
  }
  await assert.rejects(verifyIdentity(await weak.sign(claims), { audience: WEB, nonce, now, keyFor: async () => weak.jwk }), { status: 401 });
  for (const change of [{ kty: 'EC' }, { alg: 'RS512' }, { use: 'enc' }, { n: 7 }]) {
    await assert.rejects(verifyIdentity(good, { audience: WEB, nonce, now, keyFor: async () => ({ ...apple.jwk, ...change }) }), { status: 401 });
  }
});

test('a nonce we did not issue, or an old one, is refused even with a valid token', async () => {
  const { env, call, token, nonce, advance } = setup();
  const post = (identityToken, value) => call('/v1/drafts', { method: 'POST', headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ identityToken, nonce: value, record: sample() }) });
  assert.equal((await post(await token(WEB, 'made-up'), 'made-up')).status, 401);
  const value = await nonce(), signed = await token(WEB, value);
  advance(600_001);
  assert.equal((await post(signed, value)).status, 401);
  assert.equal((await post(await token(WEB, value), value)).status, 401);
  assert.equal(env.DRAFTS.items.size, 0);
  for (const headers of [{}, { authorization: 'Basic abc' }, { authorization: 'Bearer ' }, { authorization: 'Bearer ' + signed }]) {
    assert.equal((await call('/v1/drafts', { headers })).status, 401);
  }
});

test('records: only the known shape, kinds and fields; text and photo are bounded', () => {
  for (const [kind, keys] of Object.entries(kinds)) {
    const fields = Object.fromEntries(keys.map(key => [key, 'あ'.repeat(256)]));
    const record = validateRecord(sample({ kind, fields, name: '猫'.repeat(24) }));
    assert.deepEqual(Object.keys(record.fields), keys);
  }
  assert.deepEqual(Object.keys(validateRecord(sample({ jpeg: undefined }))), ['format', 'version', 'id', 'kind', 'name', 'day', 'fields']);
  assert.equal(validateRecord(sample({ fields: {} })).jpeg.startsWith('/9j/'), true);
  assert.equal(validateRecord(sample({ name: '' })).name, '');
  assert.equal(validateRecord(sample({ jpeg: jpeg(3_000_000) })).jpeg.length, 4_000_000);
  const png = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0, 0, 0, 0, 0]).toString('base64');
  const bad = [null, [], 'x', { ...sample(), extra: 1 }, sample({ format: 'other' }), sample({ version: 2 }), sample({ version: '1' }),
    sample({ id: 'not-a-uuid' }), sample({ id: 7 }), sample({ kind: 'toString' }), sample({ kind: 'photo' }),
    sample({ name: '猫'.repeat(25) }), sample({ name: 'む\nぎ' }), sample({ name: 'む\u2028ぎ' }), sample({ name: '\uD83D' }), sample({ name: 7 }),
    sample({ day: '2026-02-30' }), sample({ day: '2026-2-3' }), sample({ day: '0000-01-01' }), sample({ day: 20261226 }),
    sample({ fields: [] }), sample({ fields: { symptoms: '' } }), sample({ fields: { symptoms: '  \n ' } }),
    sample({ fields: { symptoms: 'あ'.repeat(257) } }), sample({ fields: { symptoms: 7 } }), sample({ fields: { collar: '赤' } }),
    sample({ fields: { symptoms: 'a\u0000b' } }), sample({ fields: { __proto__: 'x', symptoms: 'ok', toString: 'x' } }),
    sample({ fields: {}, jpeg: undefined }), sample({ jpeg: png }), sample({ jpeg: '/9j/4AAQ' + '*'.repeat(4) }),
    sample({ jpeg: jpeg(2048).slice(0, -1) }), sample({ jpeg: 7 }), sample({ jpeg: '' }), sample({ jpeg: null })];
  for (const record of bad) assert.throws(() => validateRecord(record), { status: 400, code: 'RECORD_INVALID' }, JSON.stringify(record)?.slice(0, 90));
  assert.throws(() => validateRecord(sample({ jpeg: jpeg(3_000_001 + 2) })), { status: 413, code: 'RECORD_TOO_LARGE' });
});

test('requests: JSON only, bounded size, no extra members, nothing stored when refused', async () => {
  const { env, call, token, nonce, leave } = setup();
  const value = await nonce(), identityToken = await token(WEB, value);
  const post = (body, headers = { 'content-type': 'application/json' }) => call('/v1/drafts', { method: 'POST', headers, body });
  assert.equal((await post(JSON.stringify({ identityToken, nonce: value, record: sample() }), { 'content-type': 'text/plain' })).status, 415);
  assert.equal((await post('{not json')).status, 400);
  assert.equal((await post(JSON.stringify([1]))).status, 400);
  assert.equal((await post(JSON.stringify({ identityToken, nonce: value, record: sample(), owner: 'x' }))).status, 400);
  assert.equal((await post(JSON.stringify({ identityToken, nonce: value, record: sample({ kind: 'photo' }) }))).status, 400);
  const large = await post(JSON.stringify({ identityToken, nonce: value, record: sample({ fields: { symptoms: 'x'.repeat(4_300_000) } }) }));
  assert.equal(large.status, 413);
  assert.deepEqual(await large.json(), { error: 'RECORD_TOO_LARGE' });
  assert.equal((await leave(sample({ jpeg: jpeg(3_000_000) }))).status, 201);
  assert.equal(env.DRAFTS.items.size, 1);
});

test('at most ten held for one person; leaving the same one again replaces it', async () => {
  const { env, leave, app } = setup();
  const records = Array.from({ length: MAX_ITEMS }, () => sample({ jpeg: undefined }));
  for (const record of records) assert.equal((await leave(record)).status, 201);
  const full = await leave(sample());
  assert.equal(full.status, 409);
  assert.deepEqual(await full.json(), { error: 'TOO_MANY_ITEMS' });
  assert.equal((await leave({ ...records[0], name: 'あめ' })).status, 201);
  assert.equal(env.DRAFTS.items.size, MAX_ITEMS);
  assert.equal((await (await app('/v1/drafts/' + records[0].id)).json()).name, 'あめ');
  assert.equal((await leave(sample(), 'apple-user-2')).status, 201);
  assert.equal((await app('/v1/drafts', 'DELETE')).status, 204);
  assert.equal(env.DRAFTS.items.size, 1);
});

test('routes, methods and browser origins', async () => {
  const { call } = setup();
  for (const path of ['/', '/v1', '/v1/drafts/', '/v1/drafts/not-a-uuid', '/v1/nonce?x=1', '/v1/drafts?owner=x', '/v2/nonce']) {
    assert.equal((await call(path)).status, 404, path);
  }
  assert.equal((await call('/v1/nonce', { method: 'POST' })).status, 405);
  assert.equal((await call('/v1/drafts', { method: 'PUT' })).status, 405);
  assert.equal((await call('/v1/drafts/' + crypto.randomUUID(), { method: 'POST' })).status, 405);

  const allowed = await call('/v1/drafts', { method: 'OPTIONS', headers: { origin: ORIGIN } });
  assert.equal(allowed.status, 204);
  assert.equal(allowed.headers.get('access-control-allow-origin'), ORIGIN);
  assert.equal(allowed.headers.get('access-control-allow-methods'), 'GET, POST');
  assert.equal(allowed.headers.get('access-control-allow-headers'), 'content-type');
  for (const origin of ['https://evil.example', 'https://nekonomado.com.evil.example', 'http://nekonomado.com', 'null']) {
    const response = await call('/v1/nonce', { headers: { origin } });
    assert.equal(response.headers.get('access-control-allow-origin'), null, origin);
    assert.equal(response.headers.get('access-control-allow-methods'), null);
  }
  const nonce = await call('/v1/nonce', { headers: { origin: ORIGIN } });
  assert.equal(nonce.headers.get('access-control-allow-origin'), ORIGIN);
  assert.equal(nonce.headers.get('vary'), 'Origin');
  assert.equal(nonce.headers.get('x-content-type-options'), 'nosniff');
});

test('limits: everything stops at the shared limit, one person at their own', async () => {
  const shared = setup({ LIMIT_ALL: limiter(() => false) });
  assert.equal((await shared.call('/v1/nonce')).status, 429);
  const { env, leave, app } = setup({ LIMIT_OWNER: limiter(() => false) });
  const response = await leave(sample());
  assert.equal(response.status, 429);
  assert.deepEqual(await response.json(), { error: 'TOO_MANY_REQUESTS' });
  assert.equal((await app('/v1/drafts')).status, 429);
  assert.equal(env.DRAFTS.items.size, 0);
});

test('a storage or Apple outage answers 503 without detail', async () => {
  const { leave } = setup({ DRAFTS: { ...store(), async list() { throw Error('internal detail'); } } });
  const response = await leave(sample());
  assert.equal(response.status, 503);
  assert.deepEqual(await response.json(), { error: 'HANDOFF_UNAVAILABLE' });
});

test('Apple keys come from the fixed address, are reused, and a redirect or bad body is an outage', async () => {
  let now = 1_800_000_000_000; const calls = [];
  let reply = () => new Response(JSON.stringify({ keys: [apple.jwk, 'junk'] }), { status: 200 });
  const keyFor = appleKeys(async (url, init) => { calls.push([url, init.redirect]); return reply(); }, () => now);
  assert.equal((await keyFor('key-1')).kid, 'key-1');
  assert.equal((await keyFor('key-1')).kid, 'key-1');
  assert.deepEqual(calls, [[APPLE_KEYS_URL, 'manual']]);
  assert.equal(await keyFor('rotated'), null);
  assert.equal(calls.length, 1);
  now += 30_001;
  assert.equal(await keyFor('rotated'), null);
  assert.equal(calls.length, 2);
  now += 600_001;
  for (const next of [() => new Response(null, { status: 302, headers: { location: 'https://example.com/' } }),
    () => new Response('not json', { status: 200 }), () => new Response('{"keys":7}', { status: 200 }),
    () => new Response('x'.repeat(70_000), { status: 200 }), () => { throw Error('network'); }]) {
    reply = next; now += 30_001;
    await assert.rejects(keyFor('key-1'), { status: 503, code: 'APPLE_UNAVAILABLE' });
  }
});
