import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { DatabaseSync } from 'node:sqlite';
import worker, { inspectJPEG } from '../src/index.js';
import { activeFiles } from '../../OfficialWindowService/src/index.js';

// D1 と R2 の代わり。SQL は本物の SQLite で動かす。
function setup(vars = {}) {
  const sqlite = new DatabaseSync(':memory:');
  sqlite.exec(readFileSync(new URL('../migrations/0001_public_windows.sql', import.meta.url), 'utf8'));
  const prepare = sql => {
    let args = [];
    const statement = {
      bind(...values) { args = values; return statement; },
      async first() { return sqlite.prepare(sql).get(...args) ?? null; },
      async all() { return { results: sqlite.prepare(sql).all(...args) }; },
      async run() { const result = sqlite.prepare(sql).run(...args); return { meta: { changes: Number(result.changes) } }; },
    };
    return statement;
  };
  const objects = new Map();
  const env = {
    PUBLIC_WINDOWS_ENABLED: 'YES', OPERATOR_KEY: 'operator-key-for-tests-0123456789abcdef',
    DB: { prepare, async batch(statements) { const out = []; for (const s of statements) out.push(await s.run()); return out; } },
    PHOTOS: {
      async put(key, bytes) { objects.set(key, Uint8Array.from(bytes)); },
      async get(key) { const bytes = objects.get(key); return bytes ? { async arrayBuffer() { return bytes.buffer.slice(0); } } : null; },
      async delete(key) { objects.delete(key); },
    },
    ...vars,
  };
  return { env, objects, sqlite };
}
const base = 'https://public.example';
const call = (f, path, init = {}, now = Date.parse('2026-12-28T03:00:00Z')) => worker.fetch(new Request(base + path, init), f.env, {}, now);
const json = (method, body, headers = {}) => ({ method, body: JSON.stringify(body), headers: { 'Content-Type': 'application/json', ...headers } });
const token = letter => letter.repeat(43);

// 付帯データのない最小の JPEG（幅・高さだけ本物の位置に入れる）。
function jpeg(width = 640, height = 480, extra = []) {
  const sof = [0xff, 0xc0, 0x00, 0x11, 0x08, height >> 8, height & 255, width >> 8, width & 255, 0x03, 1, 0x11, 0, 2, 0x11, 1, 3, 0x11, 1];
  return Uint8Array.from([0xff, 0xd8, 0xff, 0xe0, 0x00, 0x04, 0x4a, 0x46, ...extra, ...sof, 0xff, 0xda, 0x00, 0x02, 0x12, 0x34, 0xff, 0xd9]);
}
const photo = (key, bytes = jpeg(), meta = { catName: 'むぎ', caption: 'ひなたで寝ています' }) => ({
  method: 'POST', body: bytes,
  headers: { 'Content-Type': 'image/jpeg', Authorization: `Bearer ${key}`, 'X-Photo-Meta': encodeURIComponent(JSON.stringify(meta)) },
});
// 申し込みのリンクを足して作り、運営が通した所まで進める（approve が false なら申し込み中のまま）。
const PLACE = 'https://www.instagram.com/example/';
async function created(f, body = { name: 'むぎとあめのまど', subtitle: '1日1枚、きょうのふたり' }, approve = true) {
  const response = await call(f, '/v1/windows', json('POST', { link: PLACE, ...body }));
  assert.equal(response.status, 201);
  const made = await response.json();
  // 運営の鍵が無い設定のテストでは、通す操作の代わりに直接書き換える。
  if (approve) f.sqlite.prepare("UPDATE windows SET status = 'active' WHERE id = ?").run(made.windowID);
  return made;
}

test('the gate is closed unless it is switched on exactly', async () => {
  for (const value of [undefined, 'NO', 'yes', 'true']) {
    const f = setup({ PUBLIC_WINDOWS_ENABLED: value });
    assert.equal((await call(f, '/v1/windows', json('POST', { name: 'a', subtitle: 'b', link: PLACE }))).status, 503);
    assert.equal(f.sqlite.prepare('SELECT COUNT(*) AS n FROM windows').get().n, 0);
  }
});

test('an owner creates a window, posts a photo, and a receiver reads the same catalog shape as an official window', async () => {
  const f = setup(), { windowID, ownerKey } = await created(f, { name: 'むぎとあめのまど', subtitle: 'きょうのふたり', place: '東京', link: 'https://www.instagram.com/example/' });
  assert.match(windowID, /^w-[a-f0-9]{16}$/);
  assert.match(ownerKey, /^[A-Za-z0-9_-]{43}$/);
  assert.equal(f.sqlite.prepare('SELECT owner_key_hash FROM windows').get().owner_key_hash.includes(ownerKey), false);
  const posted = await call(f, `/v1/windows/${windowID}/photos`, photo(ownerKey));
  assert.equal(posted.status, 201);
  const catalog = await (await call(f, `/windows/${windowID}/catalog.json`)).json();
  assert.deepEqual(Object.keys(catalog), ['schemaVersion', 'channelID', 'enabled', 'generatedAt', 'validUntil', 'photos']);
  assert.equal(catalog.channelID, windowID);
  assert.equal(catalog.enabled, true);
  assert.equal(Date.parse(catalog.validUntil) - Date.parse(catalog.generatedAt), 86400_000);
  const [item] = catalog.photos;
  assert.equal(item.catName, 'むぎ');
  assert.equal(item.credit, 'むぎとあめのまど');
  assert.equal(item.caption, 'ひなたで寝ています');
  assert.equal(item.imageFilename, `${item.sha256}.jpg`);
  assert.deepEqual([item.width, item.height], [640, 480]);
  // 日数では消さないので、expiresAt は形のための遠い日付（アプリは w- のまどに限って長い期間を受け付ける）。
  assert.equal(Date.parse(item.expiresAt) - Date.parse(item.publishedAt), 3650 * 86400_000);
  assert.match(item.catID, /^c-[a-f0-9]{12}$/);
  const image = await call(f, `/windows/${windowID}/${item.imageFilename}`);
  assert.equal(image.status, 200);
  assert.equal(image.headers.get('Content-Type'), 'image/jpeg');
  assert.deepEqual(new Uint8Array(await image.arrayBuffer()), jpeg());
  const about = await (await call(f, `/windows/${windowID}/window.json`)).json();
  // リンクは、運営が確認済みにするまで外に出ない。
  assert.deepEqual(about, { schemaVersion: 1, windowID, name: 'むぎとあめのまど', subtitle: 'きょうのふたり', place: '東京', verified: false, paused: false, pending: false, receivers: 0, receiverLimit: 50, photoLimit: 30, full: false });
  await call(f, `/v1/operator/windows/${windowID}`, json('POST', { verified: true }, { Authorization: `Bearer ${f.env.OPERATOR_KEY}` }));
  const checked = await (await call(f, `/windows/${windowID}/window.json`)).json();
  assert.deepEqual([checked.verified, checked.link], [true, 'https://www.instagram.com/example/']);
});

test('the catalog passes the official window validator the app already trusts', async () => {
  const f = setup(), { windowID, ownerKey } = await created(f);
  const at = Date.parse('2026-12-28T03:00:00Z');
  await call(f, `/v1/windows/${windowID}/photos`, photo(ownerKey), at);
  await call(f, `/v1/windows/${windowID}/photos`, photo(ownerKey, jpeg(800, 600), { catName: 'あめ' }), at + 60_000);
  const catalog = await (await call(f, `/windows/${windowID}/catalog.json`, {}, at + 120_000)).json();
  // 公式のまどの検査は「写真は14日まで」を見る。人が作ったまどは日数で消さないので、そこだけ合わせてから、残りの形を確かめる。
  const official = { ...catalog, photos: catalog.photos.map(item => ({ ...item, expiresAt: new Date(Date.parse(item.publishedAt) + 14 * 86400_000).toISOString().replace('.000Z', 'Z') })) };
  const files = activeFiles(official, at + 120_000, windowID);
  assert.equal(files.size, 2);
  assert.deepEqual(catalog.photos.map(item => item.catName), ['あめ', 'むぎ']);
  assert.equal('caption' in catalog.photos[0], false);
  await call(f, `/v1/operator/windows/${windowID}`, json('POST', { status: 'paused' }, { Authorization: `Bearer ${f.env.OPERATOR_KEY}` }));
  const paused = await (await call(f, `/windows/${windowID}/catalog.json`, {}, at + 180_000)).json();
  assert.equal(activeFiles(paused, at + 180_000, windowID).size, 0);
});

test('only the owner key can post or withdraw, and a wrong key learns nothing', async () => {
  const f = setup(), { windowID, ownerKey } = await created(f);
  for (const key of [token('x'), 'short']) {
    const response = await call(f, `/v1/windows/${windowID}/photos`, photo(key));
    assert.equal(response.status, 404);
  }
  assert.equal((await call(f, `/v1/windows/w-0000000000000000/photos`, photo(ownerKey))).status, 404);
  const { photoID } = await (await call(f, `/v1/windows/${windowID}/photos`, photo(ownerKey))).json();
  assert.equal((await call(f, `/v1/windows/${windowID}/photos/${photoID}`, { method: 'DELETE', headers: { Authorization: `Bearer ${token('x')}` } })).status, 404);
  assert.equal(f.objects.size, 1);
  assert.equal((await call(f, `/v1/windows/${windowID}/photos/${photoID}`, { method: 'DELETE', headers: { Authorization: `Bearer ${ownerKey}` } })).status, 200);
  assert.equal(f.objects.size, 0);
  const catalog = await (await call(f, `/windows/${windowID}/catalog.json`)).json();
  assert.deepEqual(catalog.photos, []);
});

test('photos that carry location or camera data, or are not plain JPEG, are refused before storage', async () => {
  const f = setup(), { windowID, ownerKey } = await created(f);
  const exif = [0xff, 0xe1, 0x00, 0x08, 0x45, 0x78, 0x69, 0x66, 0x00, 0x00];
  const cases = [
    [jpeg(640, 480, exif), 422, 'image_has_metadata'],
    [jpeg(4000, 3000), 422, 'invalid_image'],
    [Uint8Array.from([0x89, 0x50, 0x4e, 0x47, 1, 2, 3, 4]), 422, 'invalid_image'],
    [new Uint8Array(1536 * 1024 + 1), 413, 'too_large'],
  ];
  for (const [bytes, status, code] of cases) {
    const response = await call(f, `/v1/windows/${windowID}/photos`, photo(ownerKey, bytes));
    assert.equal(response.status, status);
    assert.equal((await response.json()).error, code);
  }
  const wrongType = photo(ownerKey); wrongType.headers['Content-Type'] = 'image/png';
  assert.equal((await call(f, `/v1/windows/${windowID}/photos`, wrongType)).status, 415);
  for (const meta of [{ catName: '' }, { catName: 'むぎ', caption: 'a\nb\nc\nd' }, { catName: 'むぎ', extra: 1 }, { catName: ' むぎ' }]) {
    assert.equal((await call(f, `/v1/windows/${windowID}/photos`, photo(ownerKey, jpeg(), meta))).status, 422);
  }
  assert.equal(f.objects.size, 0);
  assert.throws(() => inspectJPEG(Uint8Array.from([0xff, 0xd8, 0xff, 0xd9])));
});

test('a window takes three photos a day, counted on the Japan day', async () => {
  const f = setup(), { windowID, ownerKey } = await created(f);
  const at = Date.parse('2026-12-28T03:00:00Z');
  for (let i = 0; i < 3; i += 1) assert.equal((await call(f, `/v1/windows/${windowID}/photos`, photo(ownerKey, jpeg(640 + i)), at + i * 1000)).status, 201);
  const refused = await call(f, `/v1/windows/${windowID}/photos`, photo(ownerKey, jpeg(700)), at + 5000);
  assert.equal(refused.status, 429);
  // 日本の日付が変わったら（15:00Z）また出せる。
  assert.equal((await call(f, `/v1/windows/${windowID}/photos`, photo(ownerKey, jpeg(701)), Date.parse('2026-12-28T15:00:01Z'))).status, 201);
});

test('photos do not expire by date; the newest ones up to the window limit stay and older ones are deleted', async () => {
  const f = setup(), { windowID, ownerKey } = await created(f);
  assert.equal(f.sqlite.prepare('SELECT photo_limit FROM windows').get().photo_limit, 30);
  f.sqlite.prepare('UPDATE windows SET photo_limit = 2').run();
  const day = 86400_000, at = Date.parse('2026-12-01T03:00:00Z'), files = [];
  for (let n = 0; n < 3; n += 1) {
    assert.equal((await call(f, `/v1/windows/${windowID}/photos`, photo(ownerKey, jpeg(640 + n, 480)), at + n * day)).status, 201);
    files.push((await (await call(f, `/windows/${windowID}/catalog.json`, {}, at + n * day)).json()).photos[0].imageFilename);
  }
  // 1年たっても、新しい2枚は残る。いちばん古い1枚は、配信からも画像の URL からも消える。
  const later = at + 365 * day, feed = await (await call(f, `/windows/${windowID}/catalog.json`, {}, later)).json();
  assert.deepEqual(feed.photos.map(item => item.imageFilename), [files[2], files[1]]);
  assert.equal(feed.photos.every(item => Date.parse(item.expiresAt) > later), true);
  assert.equal((await call(f, `/windows/${windowID}/${files[1]}`, {}, later)).status, 200);
  assert.equal((await call(f, `/windows/${windowID}/${files[0]}`, {}, later)).status, 404);
  assert.equal(f.objects.size, 2);
  // 運営が枚数を上げると（有料の分）、そこから先は多く残る。
  const raised = await call(f, `/v1/operator/windows/${windowID}`, json('POST', { photoLimit: 1000 }, { Authorization: `Bearer ${f.env.OPERATOR_KEY}` }));
  assert.equal((await raised.json()).photoLimit, 1000);
  await call(f, `/v1/windows/${windowID}/photos`, photo(ownerKey, jpeg(700, 480)), later);
  assert.equal((await (await call(f, `/windows/${windowID}/catalog.json`, {}, later)).json()).photos.length, 3);
});

test('a new window is an application: it cannot post until the operator has looked at its link', async () => {
  const f = setup(), operator = { Authorization: `Bearer ${f.env.OPERATOR_KEY}` };
  const missing = await call(f, '/v1/windows', json('POST', { name: 'a', subtitle: 'b' }));
  assert.equal(missing.status, 400);
  // 手で打った形（末尾の / なし、大文字のホスト名）は受け取り、整えた形で持つ。
  const typed = await created(f, { name: 'a', subtitle: 'b', link: 'https://Example.com' }, false);
  assert.equal(f.sqlite.prepare('SELECT link FROM windows WHERE id = ?').get(typed.windowID).link, 'https://example.com/');
  f.sqlite.prepare('DELETE FROM windows').run();
  const made = await created(f, { name: 'ねこカフェ ひなた', subtitle: 'きょうの店番', place: '東京' }, false);
  assert.equal(made.status, 'pending');
  const refused = await call(f, `/v1/windows/${made.windowID}/photos`, photo(made.ownerKey));
  assert.deepEqual([refused.status, (await refused.json()).error], [409, 'window_pending']);
  // 申し込み中は、ページも配信も出さない。作った人のアプリには、申し込み中だと伝える。
  assert.equal((await call(f, `/w/${made.windowID}`)).status, 404);
  const about = await (await call(f, `/windows/${made.windowID}/window.json`)).json();
  assert.deepEqual([about.pending, about.paused, about.link, about.receiverLimit, about.photoLimit], [true, true, undefined, 50, 30]);
  assert.deepEqual((await (await call(f, `/windows/${made.windowID}/catalog.json`)).json()).photos, []);
  // 運営だけが一覧を見られる。
  assert.equal((await call(f, '/v1/operator/windows', { headers: { Authorization: 'Bearer ' + 'z'.repeat(40) } })).status, 404);
  const list = await (await call(f, '/v1/operator/windows', { headers: operator })).json();
  assert.deepEqual(list.applications.map(item => [item.windowID, item.name, item.place, item.link]), [[made.windowID, 'ねこカフェ ひなた', '東京', PLACE]]);
  // 通すと、出せるようになり、一覧から消える。
  await call(f, `/v1/operator/windows/${made.windowID}`, json('POST', { status: 'active', verified: true }, operator));
  assert.equal((await call(f, `/v1/windows/${made.windowID}/photos`, photo(made.ownerKey))).status, 201);
  assert.deepEqual((await (await call(f, '/v1/operator/windows', { headers: operator })).json()).applications, []);
  const open = await (await call(f, `/windows/${made.windowID}/window.json`)).json();
  assert.deepEqual([open.pending, open.paused, open.link], [false, false, PLACE]);
});

test('receivers are counted without identity and stop at the free limit', async () => {
  const f = setup(), { windowID } = await created(f);
  f.sqlite.prepare('UPDATE windows SET receiver_limit = 2').run();
  const path = `/v1/windows/${windowID}/receivers`;
  assert.equal((await call(f, path, json('POST', { token: token('a') }))).status, 201);
  assert.equal((await call(f, path, json('POST', { token: token('a') }))).status, 200);
  assert.equal((await call(f, path, json('POST', { token: token('b') }))).status, 201);
  const full = await call(f, path, json('POST', { token: token('c') }));
  assert.equal(full.status, 409);
  assert.equal((await full.json()).error, 'window_full');
  const stored = f.sqlite.prepare('SELECT token_hash FROM receivers').all().map(row => row.token_hash);
  assert.equal(stored.some(hash => hash.includes('a'.repeat(10))), false);
  let about = await (await call(f, `/windows/${windowID}/window.json`)).json();
  assert.deepEqual([about.receivers, about.full], [2, true]);
  assert.equal((await call(f, path, json('DELETE', { token: token('a') }))).status, 200);
  assert.equal((await call(f, path, json('POST', { token: token('c') }))).status, 201);
  assert.equal((await call(f, path, json('POST', { token: 'short' }))).status, 422);
});

test('new windows start with fifty free receivers', async () => {
  const f = setup(); await created(f);
  assert.equal(f.sqlite.prepare('SELECT receiver_limit FROM windows').get().receiver_limit, 50);
});

test('three different reporters pause a window until the operator looks', async () => {
  const f = setup(), { windowID, ownerKey } = await created(f);
  await call(f, `/v1/windows/${windowID}/photos`, photo(ownerKey));
  const path = `/v1/windows/${windowID}/reports`;
  for (const letter of ['a', 'a', 'b']) assert.equal((await call(f, path, json('POST', { reason: 'inappropriate', token: token(letter) }))).status, 202);
  assert.equal((await (await call(f, `/windows/${windowID}/catalog.json`)).json()).enabled, true);
  assert.equal((await call(f, path, json('POST', { reason: 'bogus', token: token('c') }))).status, 422);
  await call(f, path, json('POST', { reason: 'privacy', token: token('c') }));
  const paused = await (await call(f, `/windows/${windowID}/catalog.json`)).json();
  assert.deepEqual([paused.enabled, paused.photos], [false, []]);
  assert.equal((await call(f, `/v1/windows/${windowID}/photos`, photo(ownerKey, jpeg(650)))).status, 409);
  const operator = { Authorization: `Bearer ${f.env.OPERATOR_KEY}` };
  assert.equal((await call(f, `/v1/operator/windows/${windowID}`, json('POST', { status: 'active' }, { Authorization: 'Bearer ' + 'z'.repeat(40) }))).status, 404);
  const resumed = await call(f, `/v1/operator/windows/${windowID}`, json('POST', { status: 'active', resolveReports: true, verified: true, receiverLimit: 5000 }, operator));
  assert.deepEqual(await resumed.json(), { status: 'active', verified: true, receiverLimit: 5000, photoLimit: 30, openReports: 0 });
  assert.equal((await (await call(f, `/windows/${windowID}/catalog.json`)).json()).photos.length, 1);
});

test('the operator sees one or two reports before the window pauses itself, with counts but no reporter', async () => {
  const f = setup(), operator = { headers: { Authorization: `Bearer ${f.env.OPERATOR_KEY}` } };
  const quiet = await created(f, { name: 'しずかなまど', subtitle: '通報なし' });
  const { windowID, ownerKey } = await created(f, { name: 'むぎのまど', subtitle: 'きょうのむぎ', place: '東京' });
  const waiting = await created(f, { name: '申し込み中のまど', subtitle: 'まだ' }, false);
  const { photoID } = await (await call(f, `/v1/windows/${windowID}/photos`, photo(ownerKey))).json();
  const at = Date.parse('2026-12-28T03:00:00Z'), path = `/v1/windows/${windowID}/reports`;
  // 鍵が無い・違うときは、受け口があることも教えない。
  for (const target of ['/v1/operator/reports', '/v1/operator/summary']) {
    assert.equal((await call(f, target)).status, 404);
    assert.equal((await call(f, target, { headers: { Authorization: 'Bearer ' + 'z'.repeat(40) } })).status, 404);
    assert.equal((await call(f, target, { method: 'POST', ...operator })).status, 404);
  }
  assert.deepEqual(await (await call(f, '/v1/operator/reports', operator)).json(), { reports: [] });
  assert.deepEqual(await (await call(f, '/v1/operator/summary', operator)).json(), { pendingApplications: 1, openReports: 0, reportedWindows: 0 });
  await call(f, path, json('POST', { reason: 'inappropriate', token: token('a') }), at + 1000);
  await call(f, path, json('POST', { reason: 'privacy', token: token('b'), photoID }), at + 61_000);
  // 同じ人が同じ写真をもう一度通報しても、件数は増えない。
  await call(f, path, json('POST', { reason: 'privacy', token: token('b'), photoID }), at + 90_000);
  const answer = await call(f, '/v1/operator/reports', operator);
  const text = await answer.text(), { reports } = JSON.parse(text);
  assert.deepEqual(reports, [{
    windowID, name: 'むぎのまど', subtitle: 'きょうのむぎ', place: '東京', link: PLACE, status: 'active', verified: false,
    openReports: 2, reporters: 2, lastReportedAt: '2026-12-28T03:01:01Z', reasons: { 'not-cat': 0, inappropriate: 1, privacy: 1, other: 0 },
  }]);
  for (const row of f.sqlite.prepare('SELECT reporter_hash FROM reports').all()) assert.equal(text.includes(row.reporter_hash), false);
  assert.deepEqual(await (await call(f, '/v1/operator/summary', operator)).json(), { pendingApplications: 1, openReports: 2, reportedWindows: 1 });
  // まだ自動では止まっていない（3人から）。運営が一覧から止められる。
  assert.equal((await (await call(f, `/windows/${windowID}/catalog.json`)).json()).enabled, true);
  await call(f, `/v1/operator/windows/${windowID}`, json('POST', { status: 'paused' }, operator.headers));
  assert.equal((await (await call(f, '/v1/operator/reports', operator)).json()).reports[0].status, 'paused');
  // 止めたまま通報を片づけても、戻すために一覧に残る。件数からは外れる。
  await call(f, `/v1/operator/windows/${windowID}`, json('POST', { resolveReports: true }, operator.headers));
  const kept = (await (await call(f, '/v1/operator/reports', operator)).json()).reports;
  assert.deepEqual(kept.map(item => [item.windowID, item.status, item.openReports, item.reporters, item.lastReportedAt]), [[windowID, 'paused', 0, 0, undefined]]);
  assert.deepEqual(await (await call(f, '/v1/operator/summary', operator)).json(), { pendingApplications: 1, openReports: 0, reportedWindows: 0 });
  // 新しい通報のあるまどが上、通報のない止まっているまどが下。
  await call(f, `/v1/windows/${quiet.windowID}/reports`, json('POST', { reason: 'not-cat', token: token('c') }), at + 120_000);
  await call(f, `/v1/windows/${waiting.windowID}/reports`, json('POST', { reason: 'other', token: token('c') }), at + 180_000);
  const order = (await (await call(f, '/v1/operator/reports', operator)).json()).reports;
  assert.deepEqual(order.map(item => [item.windowID, item.status, item.openReports]), [[waiting.windowID, 'pending', 1], [quiet.windowID, 'active', 1], [windowID, 'paused', 0]]);
  // 戻すと一覧から消える。消したまどの通報は、一覧にも件数にも出ない。
  await call(f, `/v1/operator/windows/${windowID}`, json('POST', { status: 'active', resolveReports: true }, operator.headers));
  await call(f, `/v1/operator/windows/${quiet.windowID}`, json('POST', { status: 'removed' }, operator.headers));
  assert.deepEqual((await (await call(f, '/v1/operator/reports', operator)).json()).reports.map(item => item.windowID), [waiting.windowID]);
  assert.deepEqual(await (await call(f, '/v1/operator/summary', operator)).json(), { pendingApplications: 1, openReports: 1, reportedWindows: 1 });
});

test('a window paused by three reporters is listed, and only the operator can still read its photos', async () => {
  const f = setup(), operator = { headers: { Authorization: `Bearer ${f.env.OPERATOR_KEY}` } };
  const { windowID, ownerKey } = await created(f);
  const at = Date.parse('2026-12-28T03:00:00Z');
  const first = await (await call(f, `/v1/windows/${windowID}/photos`, photo(ownerKey), at)).json();
  const second = await (await call(f, `/v1/windows/${windowID}/photos`, photo(ownerKey, jpeg(800, 600), { catName: 'あめ' }), at + 60_000)).json();
  const gone = await (await call(f, `/v1/windows/${windowID}/photos`, photo(ownerKey, jpeg(700, 500), { catName: 'そら' }), at + 120_000)).json();
  const files = (await (await call(f, `/windows/${windowID}/catalog.json`, {}, at + 130_000)).json()).photos.map(item => item.imageFilename);
  await call(f, `/v1/windows/${windowID}/photos/${gone.photoID}`, { method: 'DELETE', headers: { Authorization: `Bearer ${ownerKey}` } });
  for (const [letter, photoID] of [['a', second.photoID], ['b', second.photoID], ['c', undefined]]) {
    await call(f, `/v1/windows/${windowID}/reports`, json('POST', { reason: 'inappropriate', token: token(letter), ...(photoID ? { photoID } : {}) }), at + 200_000);
  }
  const [listed] = (await (await call(f, '/v1/operator/reports', operator)).json()).reports;
  assert.deepEqual([listed.status, listed.openReports, listed.reporters, listed.reasons.inappropriate], ['paused', 3, 3, 3]);
  // 止まっているあいだ、外からは写真を読めない。
  assert.equal((await call(f, `/windows/${windowID}/${files[1]}`)).status, 404);
  const list = `/v1/operator/windows/${windowID}/photos`;
  assert.equal((await call(f, list)).status, 404);
  assert.equal((await call(f, list, { headers: { Authorization: `Bearer ${ownerKey}` } })).status, 404);
  const { photos } = await (await call(f, list, operator)).json();
  assert.deepEqual(photos.map(item => [item.photoID, item.catName, item.caption, item.imageFilename, item.width, item.openReports]), [
    [second.photoID, 'あめ', undefined, files[1], 800, 2], [first.photoID, 'むぎ', 'ひなたで寝ています', files[2], 640, 0],
  ]);
  const image = await call(f, `/v1/operator/windows/${windowID}/${files[1]}`, operator);
  assert.deepEqual([image.status, image.headers.get('Content-Type'), image.headers.get('Cache-Control')], [200, 'image/jpeg', 'no-store']);
  assert.deepEqual(new Uint8Array(await image.arrayBuffer()), jpeg(800, 600));
  assert.equal((await call(f, `/v1/operator/windows/${windowID}/${files[1]}`)).status, 404);
  // 取り消した写真、ほかのまどの写真、消したまどの写真は、運営にも出さない。
  assert.equal((await call(f, `/v1/operator/windows/${windowID}/${files[0]}`, operator)).status, 404);
  assert.equal((await call(f, `/v1/operator/windows/w-0000000000000000/${files[1]}`, operator)).status, 404);
  assert.equal((await call(f, `${list}?x=1`, operator)).status, 404);
  await call(f, `/v1/operator/windows/${windowID}`, json('POST', { status: 'removed' }, operator.headers));
  assert.equal((await call(f, list, operator)).status, 404);
  assert.equal((await call(f, `/v1/operator/windows/${windowID}/${files[1]}`, operator)).status, 404);
});

test('removing a window deletes its photos and receivers and it stops answering', async () => {
  const f = setup(), { windowID, ownerKey } = await created(f);
  await call(f, `/v1/windows/${windowID}/photos`, photo(ownerKey));
  await call(f, `/v1/windows/${windowID}/receivers`, json('POST', { token: token('a') }));
  await call(f, `/v1/operator/windows/${windowID}`, json('POST', { status: 'removed' }, { Authorization: `Bearer ${f.env.OPERATOR_KEY}` }));
  assert.equal(f.objects.size, 0);
  assert.equal(f.sqlite.prepare('SELECT COUNT(*) AS n FROM receivers').get().n, 0);
  assert.equal((await call(f, `/windows/${windowID}/catalog.json`)).status, 404);
  assert.equal((await call(f, `/v1/windows/${windowID}/photos`, photo(ownerKey))).status, 404);
});

test('the owner closes their own window: photos and receivers go, it stops answering, and the key no longer works', async () => {
  const f = setup(), { windowID, ownerKey } = await created(f), other = await created(f, { name: 'べつのまど', subtitle: 'そのまま残る' });
  await call(f, `/v1/windows/${windowID}/photos`, photo(ownerKey));
  await call(f, `/v1/windows/${other.windowID}/photos`, photo(other.ownerKey));
  await call(f, `/v1/windows/${windowID}/receivers`, json('POST', { token: token('a') }));
  await call(f, `/v1/windows/${other.windowID}/receivers`, json('POST', { token: token('a') }));
  const close = key => call(f, `/v1/windows/${windowID}`, { method: 'DELETE', headers: key ? { Authorization: `Bearer ${key}` } : {} });
  // 鍵が無い・違う・ほかのまどの鍵では閉じられず、まどの有無も分からない。
  for (const key of [null, token('x'), 'short', other.ownerKey]) assert.equal((await close(key)).status, 404);
  assert.equal((await call(f, '/v1/windows/w-0000000000000000', { method: 'DELETE', headers: { Authorization: `Bearer ${ownerKey}` } })).status, 404);
  assert.equal(f.sqlite.prepare('SELECT status FROM windows WHERE id = ?').get(windowID).status, 'active');
  assert.equal(f.objects.size, 2);
  const closed = await close(ownerKey);
  assert.equal(closed.status, 200);
  assert.deepEqual(await closed.json(), { closed: true });
  assert.equal(f.sqlite.prepare('SELECT status FROM windows WHERE id = ?').get(windowID).status, 'removed');
  assert.deepEqual([...f.objects.keys()].map(key => key.split('/')[1]), [other.windowID]);
  assert.equal(f.sqlite.prepare('SELECT COUNT(*) AS n FROM receivers WHERE window_id = ?').get(windowID).n, 0);
  assert.equal(f.sqlite.prepare('SELECT COUNT(*) AS n FROM photos WHERE window_id = ? AND withdrawn_at IS NULL').get(windowID).n, 0);
  for (const path of [`/windows/${windowID}/catalog.json`, `/windows/${windowID}/window.json`, `/w/${windowID}`, `/w/${windowID}/photo.jpg`]) {
    assert.equal((await call(f, path)).status, 404);
  }
  // 閉じたあとは、同じ鍵でも出せず、もう一度閉じても 404（アプリは「もう閉じてある」と読む）。
  assert.equal((await call(f, `/v1/windows/${windowID}/photos`, photo(ownerKey))).status, 404);
  assert.equal((await close(ownerKey)).status, 404);
  assert.equal((await call(f, `/v1/windows/${windowID}/receivers`, json('POST', { token: token('b') }))).status, 404);
  // ほかのまどは、そのまま。
  assert.equal((await (await call(f, `/windows/${other.windowID}/catalog.json`)).json()).photos.length, 1);
  assert.equal(f.sqlite.prepare('SELECT COUNT(*) AS n FROM receivers WHERE window_id = ?').get(other.windowID).n, 1);
});

test('an application still being looked at, or a paused window, can be closed by its owner; other methods are not', async () => {
  const f = setup(), pending = await created(f, undefined, false), paused = await created(f);
  f.sqlite.prepare("UPDATE windows SET status = 'paused' WHERE id = ?").run(paused.windowID);
  for (const made of [pending, paused]) {
    assert.equal((await call(f, `/v1/windows/${made.windowID}`, { method: 'DELETE', headers: { Authorization: `Bearer ${made.ownerKey}` } })).status, 200);
    assert.equal(f.sqlite.prepare('SELECT status FROM windows WHERE id = ?').get(made.windowID).status, 'removed');
  }
  // 申し込みの一覧からも消える。
  const list = await (await call(f, '/v1/operator/windows', { headers: { Authorization: `Bearer ${f.env.OPERATOR_KEY}` } })).json();
  assert.deepEqual(list.applications, []);
  const kept = await created(f);
  for (const method of ['GET', 'POST', 'PUT']) {
    assert.equal((await call(f, `/v1/windows/${kept.windowID}`, { method, headers: { Authorization: `Bearer ${kept.ownerKey}` } })).status, 404);
  }
  assert.equal((await call(f, `/v1/windows/${kept.windowID}?x=1`, { method: 'DELETE', headers: { Authorization: `Bearer ${kept.ownerKey}` } })).status, 404);
  assert.equal(f.sqlite.prepare('SELECT status FROM windows WHERE id = ?').get(kept.windowID).status, 'active');
});

test('the operator screen holds no data, runs only its own script, and builds what it shows as text', async () => {
  const f = setup();
  await created(f, { name: '<img src=x onerror=alert(1)>', subtitle: 'ひとこと' }, false);
  const shown = await call(f, '/operator');
  assert.equal(shown.status, 200);
  const policy = shown.headers.get('Content-Security-Policy');
  assert.match(policy, /default-src 'none'/);
  assert.match(policy, /script-src 'self'(;|$)/);
  assert.match(policy, /frame-ancestors 'none'/);
  assert.equal(shown.headers.get('Cache-Control'), 'no-store');
  const html = await shown.text();
  assert.match(html, /<script src="\/operator\.js"><\/script>/);
  assert.doesNotMatch(html, /onerror|w-[a-f0-9]{16}|operator-key/);
  const script = await call(f, '/operator.js');
  assert.equal(script.headers.get('Content-Type'), 'text/javascript; charset=utf-8');
  const code = await script.text();
  assert.doesNotMatch(code, /innerHTML|insertAdjacentHTML|document\.write|localStorage|sessionStorage|cookie|eval\(/);
  assert.match(code, /\/v1\/operator\/windows/);
  // 通報の一覧・件数・写真も、同じ鍵で同じ場所から読む。写真は鍵を付けて読んだものだけを出す。
  for (const path of ['/v1/operator/reports', '/v1/operator/summary']) assert.ok(code.includes(`'${path}'`));
  assert.match(policy, /img-src blob:(;|$)/);
  assert.match(policy, /connect-src 'self'(;|$)/);
  assert.doesNotMatch(code, /\.src = (?!address;)/);
  new Function(code.replace("'use strict';", "'use strict'; return;"));
  assert.equal((await call(f, '/operator?x=1')).status, 404);
  assert.equal((await call(f, '/operator', { method: 'POST' })).status, 404);
  const shut = setup({ OPERATOR_KEY: undefined });
  assert.equal((await call(shut, '/operator')).status, 404);
  assert.equal((await call(shut, '/operator.js')).status, 404);
});

test('the operator door stays shut without a configured key', async () => {
  const f = setup({ OPERATOR_KEY: undefined }), { windowID } = await created(f);
  assert.equal((await call(f, `/v1/operator/windows/${windowID}`, json('POST', { status: 'paused' }, { Authorization: 'Bearer ' + 'k'.repeat(40) }))).status, 404);
});

test('window names and links are held to the same text rules, and creations stop at the daily limit', async () => {
  const f = setup({ DAILY_CREATIONS: '2' });
  for (const body of [
    { name: '', subtitle: 'a' }, { name: 'a'.repeat(31), subtitle: 'a' }, { name: 'a', subtitle: 'a\nb' }, { name: 'a' },
    { name: 'a', subtitle: 'b', link: 'http://example.com/' }, { name: 'a', subtitle: 'b', link: 'https://user:pw@example.com/' },
    { name: 'a', subtitle: 'b', link: 'javascript:alert(1)' }, { name: 'a', subtitle: 'b', extra: true },
  ]) {
    const response = await call(f, '/v1/windows', json('POST', { link: PLACE, ...body }));
    assert.ok([400, 422].includes(response.status), JSON.stringify(body));
  }
  assert.equal(f.sqlite.prepare('SELECT COUNT(*) AS n FROM windows').get().n, 0);
  await created(f); await created(f);
  assert.equal((await call(f, '/v1/windows', json('POST', { name: 'a', subtitle: 'b', link: PLACE }))).status, 429);
  assert.equal((await call(f, '/v1/windows', json('POST', { name: 'a', subtitle: 'b', link: PLACE }), Date.parse('2026-12-29T03:00:00Z'))).status, 201);
});

test('unknown paths, query strings and wrong methods are refused', async () => {
  const f = setup(), { windowID } = await created(f);
  assert.equal((await call(f, `/windows/${windowID}/catalog.json?x=1`)).status, 404);
  assert.equal((await call(f, `/windows/${windowID}/catalog.json`, { method: 'POST', body: 'x' })).status, 405);
  assert.equal((await call(f, '/windows/black-cats/catalog.json')).status, 404);
  assert.equal((await call(f, '/v1/windows', { method: 'GET' })).status, 404);
  const head = await call(f, `/windows/${windowID}/window.json`, { method: 'HEAD' });
  assert.equal(head.status, 200);
  assert.equal(await head.text(), '');
});

const iphone = 'Mozilla/5.0 (iPhone; CPU iPhone OS 26_0 like Mac OS X) AppleWebKit/605.1.15 Version/26.0 Mobile/15E148 Safari/604.1';
const browse = (agent, language = 'ja-JP') => ({ headers: { 'User-Agent': agent, 'Accept-Language': language } });

test('the link opens a page with the window name, its latest photo, and both ways into the app', async () => {
  const f = setup(), { windowID, ownerKey } = await created(f, { name: 'むぎ<と>あめ', subtitle: 'きょうの"ふたり"' });
  const at = Date.parse('2026-12-28T03:00:00Z');
  await call(f, `/v1/windows/${windowID}/photos`, photo(ownerKey), at);
  await call(f, `/v1/windows/${windowID}/photos`, photo(ownerKey, jpeg(800, 600), { catName: 'あめ' }), at + 60_000);
  // リンクを開くアプリが足す ?… があっても開く。
  const response = await call(f, `/w/${windowID}?fbclid=abc`, browse(iphone), at + 120_000);
  assert.equal(response.status, 200);
  assert.equal(response.headers.get('Content-Type'), 'text/html; charset=utf-8');
  assert.match(response.headers.get('Content-Security-Policy'), /^default-src 'none'/);
  const html = await response.text();
  assert.equal(html.includes('<script'), false);
  assert.ok(html.includes('<h1>むぎ&lt;と&gt;あめ</h1>'));
  assert.ok(html.includes('きょうの&quot;ふたり&quot;'));
  assert.equal(html.includes('むぎ<と>'), false);
  assert.ok(html.includes(`<meta property="og:image" content="${base}/w/${windowID}/photo.jpg">`));
  assert.ok(html.includes(`href="nekowidget://public-window?window=${windowID}"`));
  assert.ok(html.includes('href="https://apps.apple.com/app/id6801962436"'));
  assert.ok(html.includes('alt="あめの写真" width="800" height="600"'));
  for (const word of ['無料', '有料', 'お試し', '円']) assert.equal(html.includes(word), false);
  const image = await call(f, `/w/${windowID}/photo.jpg`, {}, at + 120_000);
  assert.equal(image.headers.get('Content-Type'), 'image/jpeg');
  assert.deepEqual(new Uint8Array(await image.arrayBuffer()), jpeg(800, 600));
  assert.equal((await call(f, `/w/${windowID}`, { method: 'POST' })).status, 405);
  const head = await call(f, `/w/${windowID}`, { method: 'HEAD' });
  assert.deepEqual([head.status, await head.text()], [200, '']);
});

test('the page speaks English to an English browser and tells other devices where it works', async () => {
  const f = setup(), { windowID } = await created(f);
  const english = await (await call(f, `/w/${windowID}`, browse(iphone, 'en-US,en;q=0.9'))).text();
  assert.ok(english.includes('<html lang="en">'));
  assert.ok(english.includes('Open in Whisker Window'));
  assert.ok(english.includes('href="/en/privacy/"'));
  // 写真がまだないまどは、見出し画像も写真の枠も出さない。
  assert.equal(english.includes('og:image'), false);
  assert.equal(english.includes('<img'), false);
  assert.equal((await call(f, `/w/${windowID}/photo.jpg`)).status, 404);
  const android = await (await call(f, `/w/${windowID}`, browse('Mozilla/5.0 (Linux; Android 16; Pixel 10)'))).text();
  assert.ok(android.includes('いまはiPhoneだけで使えます'));
  assert.equal(android.includes('nekowidget://'), false);
  const desktop = await (await call(f, `/w/${windowID}`, browse('Mozilla/5.0 (Windows NT 10.0; Win64; x64)'))).text();
  assert.ok(desktop.includes('iPhoneでこのページを開いてください'));
  const line = await (await call(f, `/w/${windowID}`, browse(iphone + ' Line/15.0.0'))).text();
  assert.ok(line.includes('Safariで開く'));
  assert.ok(line.includes('nekowidget://'));
});

test('a paused, removed or unknown window shows neither its name nor its photo', async () => {
  const f = setup(), { windowID, ownerKey } = await created(f);
  await call(f, `/v1/windows/${windowID}/photos`, photo(ownerKey));
  await call(f, `/v1/operator/windows/${windowID}`, json('POST', { status: 'paused' }, { Authorization: `Bearer ${f.env.OPERATOR_KEY}` }));
  for (const id of [windowID, 'w-0000000000000000']) {
    const response = await call(f, `/w/${id}`, browse(iphone));
    assert.equal(response.status, 404);
    const html = await response.text();
    assert.ok(html.includes('このまどは、いま開けません。'));
    assert.equal(html.includes('むぎとあめのまど'), false);
    assert.equal((await call(f, `/w/${id}/photo.jpg`)).status, 404);
  }
  assert.equal((await call(setup({ PUBLIC_WINDOWS_ENABLED: 'NO' }), `/w/${windowID}`)).status, 503);
  assert.equal((await call(f, '/w/black-cats')).status, 404);
});
