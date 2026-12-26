// Web → app handoff.
// A person finishes one item on nekonomado.com/tools, signs in with Apple and
// leaves it here. The app takes it with the same Apple Account and removes it.
// Nothing stays past 30 days. No raw Apple user identifier is stored: the
// storage key is a keyed hash of it. This Worker shares no storage or secret
// with the sharing, billing or preservation services.

export const APPLE_ISSUER = 'https://appleid.apple.com';
export const APPLE_KEYS_URL = APPLE_ISSUER + '/auth/keys';
export const FORMAT = 'jp.nekowidget.web-record';
export const KEEP_SECONDS = 30 * 86400;
export const MAX_ITEMS = 10;
export const MAX_JPEG_BYTES = 3_000_000;
// One record: the JPEG as base64, up to seven fields of 8,192 bytes, the token and the nonce.
export const MAX_BODY_BYTES = 4_200_000;
const TOKEN_AGE_MS = 600_000, NONCE_AGE_MS = 600_000, CLOCK_SKEW_MS = 60_000;
const MAX_TOKEN = 16_384, MAX_KEYS_BYTES = 65_536, KEYS_FRESH_MS = 600_000, KEYS_COOLDOWN_MS = 30_000;

// The same kinds and field names as docs/tools/index.html and the app's WebCatRecord.
export const kinds = {
  report: ['period', 'question', 'story', 'food', 'urine', 'stool', 'water', 'medicine', 'other'],
  lost: ['location', 'when', 'features', 'collar', 'advice', 'contact'],
  vet: ['symptoms', 'onset', 'changes', 'medicine', 'question'],
  care: ['period', 'food', 'water', 'litter', 'medicine', 'other', 'contact'],
  kit: ['carrier', 'supplies', 'toilet', 'medicine', 'papers', 'other'],
  profile: ['about', 'features', 'story', 'likes', 'other'],
};

class Refusal extends Error {
  constructor(status, code) { super(code); this.status = status; this.code = code; }
}
const refuse = (status, code) => { throw new Refusal(status, code); };
const object = x => x !== null && typeof x === 'object' && !Array.isArray(x);
const encoder = new TextEncoder();
const utf8Length = s => encoder.encode(s).length;
const points = s => Array.from(s).length;
const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const wellFormed = s => !/[\uD800-\uDBFF](?![\uDC00-\uDFFF])|(?<![\uD800-\uDBFF])[\uDC00-\uDFFF]/u.test(s) && !s.includes('\u0000');

// Returns the record with nothing but the known members, or throws.
export function validateRecord(x) {
  const members = ['format', 'version', 'id', 'kind', 'name', 'day', 'fields', 'jpeg'];
  if (!object(x) || Object.keys(x).some(key => !members.includes(key))) refuse(400, 'RECORD_INVALID');
  const { format, version, id, kind, name, day, fields, jpeg } = x;
  if (format !== FORMAT || version !== 1 || typeof id !== 'string' || !uuid.test(id)
      || typeof kind !== 'string' || !Object.hasOwn(kinds, kind)) refuse(400, 'RECORD_INVALID');
  if (typeof name !== 'string' || !wellFormed(name) || points(name) > 24 || utf8Length(name) > 512
      || /[\n\r\u000B\u000C\u0085\u2028\u2029]/u.test(name)) refuse(400, 'RECORD_INVALID');
  if (typeof day !== 'string' || !/^\d{4}-\d{2}-\d{2}$/.test(day) || day < '0001-01-01') refuse(400, 'RECORD_INVALID');
  const date = new Date(day + 'T00:00:00Z');
  if (Number.isNaN(date.getTime()) || date.toISOString().slice(0, 10) !== day) refuse(400, 'RECORD_INVALID');
  if (!object(fields)) refuse(400, 'RECORD_INVALID');
  const kept = {};
  for (const key of kinds[kind]) {
    if (!Object.hasOwn(fields, key)) continue;
    const value = fields[key];
    if (typeof value !== 'string' || !wellFormed(value) || !value.trim() || points(value) > 256
        || utf8Length(value) > 8192) refuse(400, 'RECORD_INVALID');
    kept[key] = value;
  }
  if (Object.keys(fields).length !== Object.keys(kept).length) refuse(400, 'RECORD_INVALID');
  const record = { format, version, id: id.toUpperCase(), kind, name, day, fields: kept };
  if (jpeg !== undefined) {
    // Standard base64, as Swift's JSONDecoder reads Data. Only the size and the JPEG
    // start marker are checked here; the app decodes and bounds the image itself.
    if (typeof jpeg !== 'string' || jpeg.length < 8 || jpeg.length % 4 !== 0
        || !/^[A-Za-z0-9+/]+={0,2}$/.test(jpeg) || !jpeg.startsWith('/9j/')) refuse(400, 'RECORD_INVALID');
    const bytes = jpeg.length / 4 * 3 - (jpeg.endsWith('==') ? 2 : jpeg.endsWith('=') ? 1 : 0);
    if (bytes > MAX_JPEG_BYTES) refuse(413, 'RECORD_TOO_LARGE');
    record.jpeg = jpeg;
  }
  if (record.jpeg === undefined && !Object.keys(kept).length) refuse(400, 'RECORD_INVALID');
  return record;
}

const base64url = bytes => btoa(String.fromCharCode(...new Uint8Array(bytes))).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
function fromBase64url(text) {
  if (typeof text !== 'string' || !/^[A-Za-z0-9_-]+$/.test(text) || text.length % 4 === 1) throw Error('base64url');
  const binary = atob(text.replace(/-/g, '+').replace(/_/g, '/') + '='.repeat((4 - text.length % 4) % 4));
  return Uint8Array.from(binary, c => c.charCodeAt(0));
}
const hmacKey = secret => crypto.subtle.importKey('raw', encoder.encode(secret), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign', 'verify']);

// A nonce proves that the sign-in began through this service within ten minutes.
// It is not kept: the signature and the expiry are inside it.
export async function issueNonce(secret, now = Date.now()) {
  const expires = (now + NONCE_AGE_MS).toString(36), random = base64url(crypto.getRandomValues(new Uint8Array(16)));
  const mac = await crypto.subtle.sign('HMAC', await hmacKey(secret), encoder.encode('handoff-nonce-v1\n' + expires + '\n' + random));
  return expires + '.' + random + '.' + base64url(mac);
}
export async function nonceValid(secret, nonce, now = Date.now()) {
  if (typeof nonce !== 'string' || nonce.length > 128) return false;
  const parts = nonce.split('.');
  if (parts.length !== 3 || !/^[0-9a-z]{1,11}$/.test(parts[0]) || !/^[A-Za-z0-9_-]{22}$/.test(parts[1])) return false;
  const expires = parseInt(parts[0], 36);
  if (!Number.isSafeInteger(expires) || expires <= now || expires > now + NONCE_AGE_MS + CLOCK_SKEW_MS) return false;
  let mac;
  try { mac = fromBase64url(parts[2]); } catch { return false; }
  return crypto.subtle.verify('HMAC', await hmacKey(secret), mac, encoder.encode('handoff-nonce-v1\n' + parts[0] + '\n' + parts[1]));
}
export async function ownerKey(secret, subject) {
  const mac = await crypto.subtle.sign('HMAC', await hmacKey(secret), encoder.encode('handoff-owner-v1\n' + subject));
  return [...new Uint8Array(mac)].map(b => b.toString(16).padStart(2, '0')).join('');
}

// Apple's public keys, from the fixed address only. A redirect is an error.
export function appleKeys(fetchImpl = (url, init) => fetch(url, init), clock = () => Date.now()) {
  let cached = null, read = 0;
  async function load() {
    const response = await fetchImpl(APPLE_KEYS_URL, { redirect: 'manual', headers: { accept: 'application/json' } });
    if (response.status !== 200) throw new Refusal(503, 'APPLE_UNAVAILABLE');
    const text = await response.text();
    if (text.length > MAX_KEYS_BYTES) throw new Refusal(503, 'APPLE_UNAVAILABLE');
    const value = JSON.parse(text);
    if (!object(value) || !Array.isArray(value.keys)) throw new Refusal(503, 'APPLE_UNAVAILABLE');
    return value.keys.filter(object);
  }
  return async kid => {
    const find = () => cached?.find(key => key.kid === kid) ?? null;
    const now = clock();
    if (cached && now - read < KEYS_FRESH_MS && find()) return find();
    if (cached && now - read < KEYS_COOLDOWN_MS) return find();
    try { cached = await load(); read = now; }
    catch (error) { if (error instanceof Refusal) throw error; throw new Refusal(503, 'APPLE_UNAVAILABLE'); }
    return find();
  };
}

// RS256 only, the audience this route expects, a fresh token and the nonce we issued.
export async function verifyIdentity(token, { audience, nonce, keyFor, now = Date.now() }) {
  const no = () => refuse(401, 'IDENTITY_UNCONFIRMED');
  if (typeof token !== 'string' || !token.length || token.length > MAX_TOKEN) no();
  const parts = token.split('.');
  if (parts.length !== 3) no();
  let header, payload, signature;
  try {
    const decoder = new TextDecoder('utf-8', { fatal: true });
    header = JSON.parse(decoder.decode(fromBase64url(parts[0])));
    payload = JSON.parse(decoder.decode(fromBase64url(parts[1])));
    signature = fromBase64url(parts[2]);
  } catch { no(); }
  if (!object(header) || header.alg !== 'RS256' || typeof header.kid !== 'string' || !header.kid || header.kid.length > 64
      || !object(payload)) no();
  const jwk = await keyFor(header.kid);
  if (!jwk || jwk.kty !== 'RSA' || typeof jwk.n !== 'string' || typeof jwk.e !== 'string'
      || (jwk.alg !== undefined && jwk.alg !== 'RS256') || (jwk.use !== undefined && jwk.use !== 'sig')) no();
  let verified = false;
  try {
    const key = await crypto.subtle.importKey('jwk', { kty: 'RSA', n: jwk.n, e: jwk.e, alg: 'RS256', ext: true },
      { name: 'RSASSA-PKCS1-v1_5', hash: 'SHA-256' }, false, ['verify']);
    if (key.algorithm.modulusLength < 2048) no();
    verified = await crypto.subtle.verify('RSASSA-PKCS1-v1_5', key, signature, encoder.encode(parts[0] + '.' + parts[1]));
  } catch { no(); }
  if (!verified) no();
  const { iss, aud, sub, exp, iat } = payload;
  if (iss !== APPLE_ISSUER || typeof aud !== 'string' || aud !== audience
      || typeof sub !== 'string' || !sub.trim() || sub.length > 255
      || !Number.isSafeInteger(exp) || !Number.isSafeInteger(iat) || exp <= iat
      || exp * 1000 <= now || iat * 1000 > now + CLOCK_SKEW_MS || now - iat * 1000 > TOKEN_AGE_MS
      || typeof payload.nonce !== 'string' || payload.nonce !== nonce) no();
  return sub;
}

async function boundedJSON(request, limit) {
  if (request.headers.get('content-type')?.split(';')[0].trim().toLowerCase() !== 'application/json') refuse(415, 'JSON_REQUIRED');
  if (Number(request.headers.get('content-length') || 0) > limit) refuse(413, 'RECORD_TOO_LARGE');
  const reader = request.body?.getReader();
  if (!reader) refuse(400, 'REQUEST_INVALID');
  const chunks = []; let size = 0;
  while (true) {
    const { done, value } = await reader.read();
    if (done) break;
    size += value.length;
    if (size > limit) { await reader.cancel(); refuse(413, 'RECORD_TOO_LARGE'); }
    chunks.push(value);
  }
  const bytes = new Uint8Array(size); let offset = 0;
  for (const chunk of chunks) { bytes.set(chunk, offset); offset += chunk.length; }
  try { return JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(bytes)); }
  catch { return refuse(400, 'REQUEST_INVALID'); }
}

const clientID = value => typeof value === 'string' && /^[A-Za-z0-9][A-Za-z0-9.-]{2,254}$/.test(value);
const configured = env => env.HANDOFF_ENABLED === 'YES' && clientID(env.WEB_CLIENT_ID) && clientID(env.APP_BUNDLE_ID)
  && env.WEB_CLIENT_ID !== env.APP_BUNDLE_ID && typeof env.HANDOFF_KEY === 'string' && env.HANDOFF_KEY.length >= 43
  && typeof env.WEB_ORIGIN === 'string' && /^https:\/\/[a-z0-9.-]+$/.test(env.WEB_ORIGIN)
  && env.DRAFTS && env.LIMIT_ALL && env.LIMIT_OWNER;

export function createHandler({ keyFor = appleKeys(), clock = () => Date.now() } = {}) {
  const itemKey = (owner, id) => 'd:' + owner + ':' + id.toLowerCase();

  async function owner(env, token, nonce, audience) {
    const now = clock();
    if (!await nonceValid(env.HANDOFF_KEY, nonce, now)) refuse(401, 'IDENTITY_UNCONFIRMED');
    const subject = await verifyIdentity(token, { audience, nonce, keyFor, now });
    const key = await ownerKey(env.HANDOFF_KEY, subject);
    if (!(await env.LIMIT_OWNER.limit({ key })).success) refuse(429, 'TOO_MANY_REQUESTS');
    return key;
  }
  // The app sends the token as a bearer credential and the nonce beside it.
  function appOwner(request, env) {
    const header = request.headers.get('authorization') || '';
    if (!header.startsWith('Bearer ')) refuse(401, 'IDENTITY_UNCONFIRMED');
    return owner(env, header.slice(7), request.headers.get('x-handoff-nonce'), env.APP_BUNDLE_ID);
  }
  async function listing(env, prefix) {
    const names = []; let cursor;
    do {
      const page = await env.DRAFTS.list({ prefix, cursor, limit: 100 });
      for (const key of page.keys) names.push(key);
      cursor = page.list_complete ? undefined : page.cursor;
    } while (cursor && names.length < 1000);
    return names;
  }

  async function route(request, env) {
    const url = new URL(request.url), path = url.pathname, method = request.method;
    if (url.search) refuse(404, 'NOT_FOUND');
    const one = /^\/v1\/drafts\/([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})$/i.exec(path);
    if (path !== '/v1/nonce' && path !== '/v1/drafts' && !one) refuse(404, 'NOT_FOUND');
    const allowed = path === '/v1/nonce' ? ['GET'] : one ? ['GET', 'DELETE'] : ['GET', 'POST', 'DELETE'];
    if (method === 'OPTIONS') return { status: 204 };
    if (!allowed.includes(method)) refuse(405, 'METHOD_NOT_ALLOWED');
    if (!(await env.LIMIT_ALL.limit({ key: 'all' })).success) refuse(429, 'TOO_MANY_REQUESTS');

    if (path === '/v1/nonce') {
      const now = clock();
      return { status: 200, body: { nonce: await issueNonce(env.HANDOFF_KEY, now), expires: now + NONCE_AGE_MS } };
    }
    if (method === 'POST') {
      // From the web page: the token's audience must be the web sign-in identifier.
      const body = await boundedJSON(request, MAX_BODY_BYTES);
      if (!object(body) || Object.keys(body).some(key => !['identityToken', 'nonce', 'record'].includes(key))) refuse(400, 'REQUEST_INVALID');
      const record = validateRecord(body.record);
      const who = await owner(env, body.identityToken, body.nonce, env.WEB_CLIENT_ID);
      const key = itemKey(who, record.id), prefix = 'd:' + who + ':';
      const held = await listing(env, prefix);
      if (held.length >= MAX_ITEMS && !held.some(entry => entry.name === key)) refuse(409, 'TOO_MANY_ITEMS');
      const text = JSON.stringify(record), expires = clock() + KEEP_SECONDS * 1000;
      await env.DRAFTS.put(key, text, { expirationTtl: KEEP_SECONDS, metadata: { bytes: utf8Length(text), expires } });
      return { status: 201, body: { id: record.id, expires } };
    }
    // From the app: the token's audience must be the app's bundle identifier.
    const who = await appOwner(request, env), prefix = 'd:' + who + ':';
    if (one) {
      const key = itemKey(who, one[1]);
      if (method === 'DELETE') { await env.DRAFTS.delete(key); return { status: 204 }; }
      const text = await env.DRAFTS.get(key);
      if (text === null) refuse(404, 'NOT_FOUND');
      return { status: 200, text };
    }
    const held = await listing(env, prefix);
    if (method === 'DELETE') {
      for (const entry of held) await env.DRAFTS.delete(entry.name);
      return { status: 204 };
    }
    const now = clock();
    return { status: 200, body: { items: held
      .filter(entry => !(entry.metadata?.expires <= now))
      .map(entry => ({ id: entry.name.slice(prefix.length).toUpperCase(),
        bytes: entry.metadata?.bytes ?? null, expires: entry.metadata?.expires ?? null })) } };
  }

  return async function fetch(request, env) {
    const headers = { 'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff', 'Vary': 'Origin' };
    // Only the tools pages may call this from a browser; the app sends no Origin.
    if (env.WEB_ORIGIN && request.headers.get('origin') === env.WEB_ORIGIN) {
      headers['Access-Control-Allow-Origin'] = env.WEB_ORIGIN;
      if (request.method === 'OPTIONS') {
        headers['Access-Control-Allow-Methods'] = 'GET, POST';
        headers['Access-Control-Allow-Headers'] = 'content-type';
        headers['Access-Control-Max-Age'] = '600';
      }
    }
    const answer = (status, body, text) => {
      if (body !== undefined || text !== undefined) headers['Content-Type'] = 'application/json; charset=utf-8';
      return new Response(text ?? (body === undefined ? null : JSON.stringify(body)), { status, headers });
    };
    if (!configured(env)) return answer(503, { error: 'HANDOFF_UNAVAILABLE' });
    try {
      const result = await route(request, env);
      return answer(result.status, result.body, result.text);
    } catch (error) {
      if (error instanceof Refusal) return answer(error.status, { error: error.code });
      return answer(503, { error: 'HANDOFF_UNAVAILABLE' });
    }
  };
}

export default { fetch: createHandler() };
