// みんなに公開するまど。作った人だけが写真を出し、リンクを知っている人が受け取る。
// 家族のまど（暗号化・名簿あり）とも、運営が出す公式のまど（事前に点検した束）とも
// 別のサービス。受け取る人の名前は持たない。持つのは、照合用の符号の人数だけ。
const SLUG = /^[a-z0-9-]{1,64}$/;
const HASH = /^[a-f0-9]{64}$/;
const KEY = /^[A-Za-z0-9_-]{43}$/;
const IMAGE_BYTES = 1536 * 1024;
const JSON_BYTES = 8 * 1024;
const DAY = 86400_000;
// 12/30: 写真は日数では消さない。新しい順に、まどごとの枚数（無料は30枚）まで残す。
// catalog の expiresAt は形のために要るので、遠い先の日付を入れる。
const PHOTO_LIFETIME = 3650 * DAY;
const FREE_PHOTOS = 30;
const CATALOG_PHOTOS = 60;
const POSTS_PER_DAY = 3;
const REPORTERS_TO_PAUSE = 3;
const FREE_RECEIVERS = 50;
const REASONS = new Set(['not-cat', 'inappropriate', 'privacy', 'other']);

class Refusal extends Error {
  constructor(status, code) { super(code); this.status = status; this.code = code; }
}
const refuse = (status, code) => { throw new Refusal(status, code); };

function reply(body, status = 200, type = 'application/json; charset=utf-8', head = false, extra = {}) {
  return new Response(head ? null : (typeof body === 'string' || body instanceof Uint8Array ? body : JSON.stringify(body)), {
    status,
    headers: { 'Content-Type': type, 'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff', 'Referrer-Policy': 'no-referrer', ...extra },
  });
}

// 公式のまどの catalog と同じ文字の決まり（制御文字・前後の空白・改行を拒む）。
function text(value, maximum, lines = 1) {
  return typeof value === 'string' && [...value].length > 0 && [...value].length <= maximum
    && value.trim() === value && !/[\u0000-\u0009\u000b-\u001f\u007f-\u009f\u2028\u2029\ud800-\udfff]/u.test(value)
    && value.split('\n').length <= lines;
}
// 12/30: 人が手で打つので、末尾の / の有無や大文字のホスト名は受け取り、整えた形で持つ。
function link(value) {
  if (typeof value !== 'string' || value.length > 200) return null;
  try {
    const url = new URL(value);
    return url.protocol === 'https:' && !url.username && !url.password && url.href.length <= 200
      && /^[a-z0-9.-]+\.[a-z]{2,}$/.test(url.hostname) && /^https:\/\//i.test(value) ? url.href : null;
  } catch { return null; }
}
const stamp = at => new Date(Math.floor(at / 1000) * 1000).toISOString().replace('.000Z', 'Z');
const hex = bytes => [...new Uint8Array(bytes)].map(byte => byte.toString(16).padStart(2, '0')).join('');
const digest = async value => hex(await crypto.subtle.digest('SHA-256', typeof value === 'string' ? new TextEncoder().encode(value) : value));
function random(bytes) {
  const value = crypto.getRandomValues(new Uint8Array(bytes));
  return btoa(String.fromCharCode(...value)).replaceAll('+', '-').replaceAll('/', '_').replaceAll('=', '');
}

async function readBody(request, maximum) {
  const declared = Number(request.headers.get('Content-Length') ?? '0');
  if (!request.body || (Number.isFinite(declared) && declared > maximum)) refuse(request.body ? 413 : 400, request.body ? 'too_large' : 'empty');
  const reader = request.body.getReader(), chunks = [];
  let size = 0;
  while (true) {
    const { done, value } = await reader.read();
    if (done) break;
    size += value.byteLength;
    if (size > maximum) { await reader.cancel().catch(() => {}); refuse(413, 'too_large'); }
    chunks.push(value);
  }
  if (size === 0) refuse(400, 'empty');
  const bytes = new Uint8Array(size);
  let offset = 0;
  for (const chunk of chunks) { bytes.set(chunk, offset); offset += chunk.byteLength; }
  return bytes;
}
async function readJSON(request, names, optional = []) {
  let value;
  try { value = JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(await readBody(request, JSON_BYTES))); }
  catch (error) { if (error instanceof Refusal) throw error; refuse(400, 'invalid_json'); }
  if (!value || typeof value !== 'object' || Array.isArray(value)
      || Object.keys(value).some(key => !names.includes(key) && !optional.includes(key))
      || names.some(key => !Object.hasOwn(value, key))) refuse(400, 'invalid_fields');
  return value;
}

// 位置や機種などの付帯データが残った JPEG は受け取らない。大きさは SOF から読む。
export function inspectJPEG(bytes) {
  const bad = () => refuse(422, 'invalid_image');
  if (bytes.length < 4 || bytes[0] !== 0xff || bytes[1] !== 0xd8 || bytes[bytes.length - 2] !== 0xff || bytes[bytes.length - 1] !== 0xd9) bad();
  let at = 2, size = null;
  while (at + 4 <= bytes.length) {
    if (bytes[at] !== 0xff) bad();
    const marker = bytes[at + 1];
    if (marker === 0xff) { at += 1; continue; }
    if (marker === 0xda) break;
    const length = (bytes[at + 2] << 8) | bytes[at + 3];
    if (length < 2 || at + 2 + length > bytes.length) bad();
    // APP1（Exif・XMP）と APP13（IPTC）は付帯データ。APP2 は色の定義なので通す。
    if (marker === 0xe1 || marker === 0xed) refuse(422, 'image_has_metadata');
    if (marker >= 0xc0 && marker <= 0xcf && marker !== 0xc4 && marker !== 0xc8 && marker !== 0xcc) {
      if (length < 7) bad();
      size = { height: (bytes[at + 5] << 8) | bytes[at + 6], width: (bytes[at + 7] << 8) | bytes[at + 8] };
    }
    at += 2 + length;
  }
  if (!size || size.width < 1 || size.height < 1 || size.width > 2048 || size.height > 2048) bad();
  return size;
}

async function ownedWindow(env, id, request) {
  const match = /^Bearer ([A-Za-z0-9_-]{43})$/.exec(request.headers.get('Authorization') ?? '');
  const row = await env.DB.prepare('SELECT * FROM windows WHERE id = ?').bind(id).first();
  // まどの有無を、鍵を持たない相手に教えない。
  if (!match || !row || row.status === 'removed' || row.owner_key_hash !== await digest(match[1])) refuse(404, 'not_found');
  return row;
}
const receiverCount = async (env, id) => (await env.DB.prepare('SELECT COUNT(*) AS n FROM receivers WHERE window_id = ?').bind(id).first()).n;
// 日本の1日で数える（「きょうの1枚」の区切り）。
const dayStart = now => Math.floor((now + 9 * 3600_000) / DAY) * DAY - 9 * 3600_000;

async function createWindow(request, env, now) {
  // 12/30: 作るときは申し込み。公開している場所のリンクを1つ入れてもらい、運営が1回見て通す。
  // 通るまでは写真を出せない（家族に送るだけの人が、こちらを選ばないようにするため）。
  const body = await readJSON(request, ['name', 'subtitle', 'link'], ['place']);
  if (!text(body.name, 30) || !text(body.subtitle, 60)
      || (body.place !== undefined && !text(body.place, 40)) || !link(body.link)) refuse(422, 'invalid_window');
  const place = link(body.link);
  const day = stamp(dayStart(now)).slice(0, 10), limit = Number(env.DAILY_CREATIONS ?? '20');
  const counted = await env.DB.prepare(
    'INSERT INTO creations (day, count) VALUES (?, 1) ON CONFLICT(day) DO UPDATE SET count = count + 1 WHERE count < ? RETURNING count',
  ).bind(day, limit).first();
  if (!counted) refuse(429, 'try_tomorrow');
  const id = 'w-' + hex(crypto.getRandomValues(new Uint8Array(8))), ownerKey = random(32);
  await env.DB.prepare(
    'INSERT INTO windows (id, owner_key_hash, name, subtitle, place, link, status, verified, receiver_limit, photo_limit, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, 0, ?, ?, ?)',
  ).bind(id, await digest(ownerKey), body.name, body.subtitle, body.place ?? null, place, 'pending', FREE_RECEIVERS, FREE_PHOTOS, now).run();
  return reply({ windowID: id, ownerKey, status: 'pending' }, 201);
}

async function postPhoto(request, env, id, now) {
  const row = await ownedWindow(env, id, request);
  if (row.status !== 'active') refuse(409, row.status === 'pending' ? 'window_pending' : 'window_paused');
  if (request.headers.get('Content-Type') !== 'image/jpeg') refuse(415, 'jpeg_only');
  let meta;
  try { meta = JSON.parse(decodeURIComponent(request.headers.get('X-Photo-Meta') ?? '')); } catch { refuse(400, 'invalid_meta'); }
  if (!meta || typeof meta !== 'object' || Array.isArray(meta) || Object.keys(meta).some(key => key !== 'catName' && key !== 'caption')
      || !text(meta.catName, 30) || (meta.caption !== undefined && !text(meta.caption, 100, 3))) refuse(422, 'invalid_meta');
  const today = await env.DB.prepare('SELECT COUNT(*) AS n FROM photos WHERE window_id = ? AND published_at >= ?').bind(id, dayStart(now)).first();
  if (today.n >= POSTS_PER_DAY) refuse(429, 'daily_limit');
  const bytes = await readBody(request, IMAGE_BYTES), size = inspectJPEG(bytes), sha256 = await digest(bytes);
  const photoID = 'p-' + hex(crypto.getRandomValues(new Uint8Array(8)));
  await env.PHOTOS.put(`windows/${id}/${sha256}.jpg`, bytes, { httpMetadata: { contentType: 'image/jpeg' } });
  await env.DB.prepare(
    'INSERT INTO photos (window_id, id, sha256, width, height, cat_name, caption, published_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
  ).bind(id, photoID, sha256, size.width, size.height, meta.catName, meta.caption ?? null, now).run();
  // 枚数を超えた古い写真は、配信から外し、画像の実体も消す。
  const old = await env.DB.prepare(
    'SELECT id, sha256 FROM photos WHERE window_id = ? AND withdrawn_at IS NULL ORDER BY published_at DESC, id LIMIT -1 OFFSET ?',
  ).bind(id, row.photo_limit).all();
  for (const gone of old.results) {
    await env.DB.prepare('UPDATE photos SET withdrawn_at = ? WHERE window_id = ? AND id = ?').bind(now, id, gone.id).run();
    const stillUsed = await env.DB.prepare('SELECT 1 AS used FROM photos WHERE window_id = ? AND sha256 = ? AND withdrawn_at IS NULL').bind(id, gone.sha256).first();
    if (!stillUsed) await env.PHOTOS.delete(`windows/${id}/${gone.sha256}.jpg`);
  }
  return reply({ photoID }, 201);
}

async function withdrawPhoto(request, env, id, photoID, now) {
  await ownedWindow(env, id, request);
  const photo = await env.DB.prepare('SELECT sha256 FROM photos WHERE window_id = ? AND id = ? AND withdrawn_at IS NULL').bind(id, photoID).first();
  if (!photo) refuse(404, 'not_found');
  await env.DB.prepare('UPDATE photos SET withdrawn_at = ? WHERE window_id = ? AND id = ?').bind(now, id, photoID).run();
  const stillUsed = await env.DB.prepare('SELECT 1 AS used FROM photos WHERE window_id = ? AND sha256 = ? AND withdrawn_at IS NULL').bind(id, photo.sha256).first();
  if (!stillUsed) await env.PHOTOS.delete(`windows/${id}/${photo.sha256}.jpg`);
  return reply({ withdrawn: true });
}

// まどを閉じる。写真の実体と受け取っている人の符号を消し、以後は配信もページも出さない。
// 運営が消すときと、作った本人が閉じるときの両方で使う。
async function removeWindow(env, id, now) {
  await env.DB.prepare("UPDATE windows SET status = 'removed' WHERE id = ?").bind(id).run();
  const photos = await env.DB.prepare('SELECT DISTINCT sha256 FROM photos WHERE window_id = ?').bind(id).all();
  for (const photo of photos.results) await env.PHOTOS.delete(`windows/${id}/${photo.sha256}.jpg`);
  await env.DB.batch([
    env.DB.prepare('UPDATE photos SET withdrawn_at = COALESCE(withdrawn_at, ?) WHERE window_id = ?').bind(now, id),
    env.DB.prepare('DELETE FROM receivers WHERE window_id = ?').bind(id),
  ]);
}

// 12/31: 作った本人が、アプリの中で自分のまどを閉じる（写真の取り消しと同じ鍵で確かめる）。
// 申し込み中・止まっているまども閉じられる。元には戻せない。閉じたあとは、鍵を持っていても 404。
async function closeWindow(request, env, id, now) {
  await ownedWindow(env, id, request);
  await removeWindow(env, id, now);
  return reply({ closed: true });
}

async function activePhotos(env, id) {
  const rows = await env.DB.prepare(
    'SELECT * FROM photos WHERE window_id = ? AND withdrawn_at IS NULL ORDER BY published_at DESC, id LIMIT ?',
  ).bind(id, CATALOG_PHOTOS).all();
  return rows.results;
}

// 受け取る側のアプリは、公式のまどと同じ catalog を読む。止まっているまどは空で返し、
// 端末に残った写真を消させる。
async function catalog(env, row, now) {
  const active = row.status === 'active', photos = [];
  for (const photo of active ? await activePhotos(env, row.id) : []) {
    photos.push({
      id: photo.id, catID: 'c-' + (await digest(photo.cat_name)).slice(0, 12), catName: photo.cat_name, credit: row.name,
      ...(photo.caption === null ? {} : { caption: photo.caption }),
      publishedAt: stamp(photo.published_at), expiresAt: stamp(photo.published_at + PHOTO_LIFETIME),
      imageFilename: `${photo.sha256}.jpg`, sha256: photo.sha256, width: photo.width, height: photo.height,
    });
  }
  return { schemaVersion: 1, channelID: row.id, enabled: active, generatedAt: stamp(now), validUntil: stamp(now + DAY), photos };
}

async function publicRead(env, id, file, head, now) {
  const row = await env.DB.prepare('SELECT * FROM windows WHERE id = ?').bind(id).first();
  if (!row || row.status === 'removed') return reply('Not found', 404, 'text/plain; charset=utf-8', head);
  if (file === 'catalog.json') return reply(await catalog(env, row, now), 200, undefined, head);
  if (file === 'window.json') {
    const receivers = await receiverCount(env, id);
    return reply({
      schemaVersion: 1, windowID: id, name: row.name, subtitle: row.subtitle,
      ...(row.place === null ? {} : { place: row.place }),
      // 作った人が入れたリンクは、運営が見て確認済みにするまで外に出さない
      // （まどを開いた人を、誰も確かめていないページへ送らないため）。
      ...(row.link === null || row.verified !== 1 ? {} : { link: row.link }),
      verified: row.verified === 1, paused: row.status !== 'active', pending: row.status === 'pending',
      receivers, receiverLimit: row.receiver_limit, photoLimit: row.photo_limit, full: receivers >= row.receiver_limit,
    }, 200, undefined, head);
  }
  const sha256 = file.slice(0, 64);
  const listed = row.status === 'active' && (await activePhotos(env, id)).some(photo => photo.sha256 === sha256);
  const object = listed ? await env.PHOTOS.get(`windows/${id}/${sha256}.jpg`) : null;
  if (!object) return reply('Not found', 404, 'text/plain; charset=utf-8', head);
  const bytes = new Uint8Array(await object.arrayBuffer());
  if (await digest(bytes) !== sha256) return reply('Feed temporarily unavailable', 503, 'text/plain; charset=utf-8', head);
  return reply(bytes, 200, 'image/jpeg', head);
}

// 12/29: リンクや QR コードを開いた人が見るページ。アプリを入れていない人には入れ方を、
// 入れてある人には「アプリで開く」を出す。スクリプトは使わず、言語と端末はここで見分ける。
// 止まっているまど・消えたまどは、名前も写真も出さない。
const HTML = 'text/html; charset=utf-8';
const PAGE_HEADERS = {
  'Content-Security-Policy': "default-src 'none'; img-src 'self'; style-src 'self' 'unsafe-inline'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'",
  Vary: 'User-Agent, Accept-Language',
};
const esc = value => value.replace(/[&<>"']/g, mark => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[mark]);
const WORDS = {
  ja: {
    app: 'ねこのまど', privacy: ['/privacy/', 'プライバシーポリシー'], sample: 'こんな1枚が届きます',
    lead: name => `「${name}」の写真が、ねこのまどに届きます。`,
    maker: 'このまどは、ねこのまどを使っている人が作りました。',
    android: 'ねこのまどは、いまはiPhoneだけで使えます。', desktop: 'iPhoneでこのページを開いてください。',
    store: 'App Store で入れる', after: '入れたら、このページをもう一度開いて「アプリで開く」を押してください。',
    between: '入れてあるときは', open: 'アプリで開く',
    inApp: 'うまく開かないときは、右上のメニューから「Safariで開く」を選んでください。',
    gone: 'このまどは、いま開けません。', photoOf: cat => `${cat}の写真`,
  },
  en: {
    app: 'Whisker Window', privacy: ['/en/privacy/', 'Privacy Policy'], sample: 'One like this arrives',
    lead: name => `Photos from “${name}” arrive in Whisker Window.`,
    maker: 'This window was made by a person who uses Whisker Window.',
    android: 'Whisker Window is available on iPhone only.', desktop: 'Open this page on your iPhone.',
    store: 'Get it on the App Store', after: 'After installing Whisker Window, open this page again and tap Open in Whisker Window.',
    between: 'Already installed?', open: 'Open in Whisker Window',
    inApp: 'If the app doesn’t open, choose Open in Safari from the browser menu.',
    gone: 'This window can’t be opened right now.', photoOf: cat => `A photo of ${cat}`,
  },
};
const PAGE_STYLE = `[hidden]{display:none!important}.stage{background:var(--bg);border-radius:22px;padding:28px 16px 18px;text-align:center;margin-bottom:24px}`
  + `.stage img{width:min(300px,100%);height:auto;display:block;margin:0 auto;border-radius:24px}.stage p{margin:14px auto 0;color:var(--muted);font-size:.92rem}`
  + `.button{display:block;text-align:center;text-decoration:none;font-weight:600;border-radius:14px;padding:14px 18px;border:1px solid var(--border);margin-top:8px}`
  + `.button.primary{background:var(--accent);color:#fff;border-color:var(--accent);margin-top:20px}.between{text-align:center;margin:14px 0 0}`;

function shell(language, words, title, head, main) {
  return `<!doctype html>\n<html lang="${language}">\n<head>\n<meta charset="utf-8">\n<meta name="viewport" content="width=device-width, initial-scale=1">\n`
    + `<meta name="referrer" content="no-referrer">\n<meta name="robots" content="noindex">\n${head}<title>${title}</title>\n`
    + `<link rel="stylesheet" href="/assets/site.css">\n<style>${PAGE_STYLE}</style>\n</head>\n<body>\n<header><p class="eyebrow">${words.app}</p></header>\n`
    + `<main>\n${main}<p class="updated"><a href="${words.privacy[0]}">${words.privacy[1]}</a></p>\n</main>\n</body>\n</html>\n`;
}

async function page(request, env, id, head, now) {
  const language = /^\s*en\b/i.test(request.headers.get('Accept-Language') ?? '') ? 'en' : 'ja', words = WORDS[language];
  const row = await env.DB.prepare('SELECT * FROM windows WHERE id = ?').bind(id).first();
  if (!row || row.status !== 'active') {
    return reply(shell(language, words, esc(words.app), '', `<h1>${esc(words.gone)}</h1>\n`), 404, HTML, head, PAGE_HEADERS);
  }
  const origin = new URL(request.url).origin, address = `${origin}/w/${id}`, name = esc(row.name), lead = esc(words.lead(row.name));
  const [latest] = await activePhotos(env, id);
  const agent = request.headers.get('User-Agent') ?? '';
  const device = /Android/i.test(agent) ? 'android' : !/iPhone|iPad|iPod/.test(agent) ? 'desktop'
    : /\bLine\/|Instagram|FBAN|FBAV|FB_IAB|MicroMessenger/.test(agent) ? 'in-app' : 'iphone';
  const meta = `<meta name="description" content="${lead}">\n<link rel="canonical" href="${address}">\n<meta property="og:type" content="website">\n`
    + `<meta property="og:site_name" content="${words.app}">\n<meta property="og:url" content="${address}">\n<meta property="og:title" content="${name}">\n`
    + `<meta property="og:description" content="${lead}">\n` + (latest ? `<meta property="og:image" content="${address}/photo.jpg">\n` : '');
  const stage = latest
    ? `<div class="stage"><img src="/w/${id}/photo.jpg" alt="${esc(words.photoOf(latest.cat_name))}" width="${latest.width}" height="${latest.height}"><p>${words.sample}</p></div>\n` : '';
  const steps = device === 'android' ? `<p class="updated">${words.android}</p>\n`
    : device === 'desktop' ? `<p>${words.desktop}</p>\n`
      : `<div id="steps"><a class="button primary" href="https://apps.apple.com/app/id6801962436">${words.store}</a>\n<p class="updated">${esc(words.after)}</p>\n`
        + `<p class="updated between">${words.between}</p>\n<a class="button" id="open-app" href="nekowidget://public-window?window=${id}">${words.open}</a></div>\n`
        + (device === 'in-app' ? `<p class="updated">${esc(words.inApp)}</p>\n` : '');
  const main = `${stage}<h1>${name}</h1>\n<p id="lead">${esc(row.subtitle)}</p>\n<p class="updated">${lead}</p>\n${steps}<p class="updated">${esc(words.maker)}</p>\n`;
  return reply(shell(language, words, `${name} — ${words.app}`, meta, main), 200, HTML, head, PAGE_HEADERS);
}

// ページとリンクの見出し画像に使う、いちばん新しい1枚。
async function pagePhoto(env, id, head, now) {
  const row = await env.DB.prepare('SELECT status FROM windows WHERE id = ?').bind(id).first();
  const [latest] = row?.status === 'active' ? await activePhotos(env, id) : [];
  const object = latest ? await env.PHOTOS.get(`windows/${id}/${latest.sha256}.jpg`) : null;
  if (!object) return reply('Not found', 404, 'text/plain; charset=utf-8', head);
  const bytes = new Uint8Array(await object.arrayBuffer());
  if (await digest(bytes) !== latest.sha256) return reply('Feed temporarily unavailable', 503, 'text/plain; charset=utf-8', head);
  return reply(bytes, 200, 'image/jpeg', head);
}

async function receive(request, env, id, now) {
  const { token } = await readJSON(request, ['token']);
  if (typeof token !== 'string' || !KEY.test(token)) refuse(422, 'invalid_token');
  const row = await env.DB.prepare('SELECT status, receiver_limit FROM windows WHERE id = ?').bind(id).first();
  if (!row || row.status === 'removed') refuse(404, 'not_found');
  const hash = await digest(`${id}:${token}`);
  if (request.method === 'DELETE') {
    await env.DB.prepare('DELETE FROM receivers WHERE window_id = ? AND token_hash = ?').bind(id, hash).run();
    return reply({ receiving: false });
  }
  if (await env.DB.prepare('SELECT 1 AS found FROM receivers WHERE window_id = ? AND token_hash = ?').bind(id, hash).first()) return reply({ receiving: true });
  // 人数の上限は、数えるのと足すのを1つの文で行う（同時に来ても超えない）。
  const added = await env.DB.prepare(
    'INSERT INTO receivers (window_id, token_hash, created_at) SELECT ?, ?, ? WHERE (SELECT COUNT(*) FROM receivers WHERE window_id = ?) < ?',
  ).bind(id, hash, now, id, row.receiver_limit).run();
  if (!added.meta.changes) refuse(409, 'window_full');
  return reply({ receiving: true }, 201);
}

async function report(request, env, id, now) {
  const body = await readJSON(request, ['reason', 'token'], ['photoID']);
  if (!REASONS.has(body.reason) || typeof body.token !== 'string' || !KEY.test(body.token)
      || (body.photoID !== undefined && (typeof body.photoID !== 'string' || !SLUG.test(body.photoID)))) refuse(422, 'invalid_report');
  const row = await env.DB.prepare('SELECT status FROM windows WHERE id = ?').bind(id).first();
  if (!row || row.status === 'removed') refuse(404, 'not_found');
  const reporter = await digest(`report:${id}:${body.token}`);
  await env.DB.prepare(
    'INSERT OR IGNORE INTO reports (window_id, photo_id, reason, reporter_hash, created_at) VALUES (?, ?, ?, ?, ?)',
  ).bind(id, body.photoID ?? '', body.reason, reporter, now).run();
  // 別々の人から通報が重なったら、運営が見るまで止める。
  const reporters = await env.DB.prepare('SELECT COUNT(DISTINCT reporter_hash) AS n FROM reports WHERE window_id = ? AND resolved_at IS NULL').bind(id).first();
  if (reporters.n >= REPORTERS_TO_PAUSE && row.status === 'active') {
    await env.DB.prepare("UPDATE windows SET status = 'paused' WHERE id = ? AND status = 'active'").bind(id).run();
  }
  return reply({ received: true }, 202);
}

async function operator(request, env) {
  const key = typeof env.OPERATOR_KEY === 'string' && env.OPERATOR_KEY.length >= 32 ? env.OPERATOR_KEY : null;
  const given = /^Bearer (.{32,200})$/.exec(request.headers.get('Authorization') ?? '');
  if (!key || !given || await digest(given[1]) !== await digest(key)) refuse(404, 'not_found');
}

// 運営が見る、申し込みの一覧（古い順）。通すときは、まどごとの操作で status を active にする。
async function applications(request, env) {
  await operator(request, env);
  const rows = await env.DB.prepare(
    "SELECT id, name, subtitle, place, link, created_at FROM windows WHERE status = 'pending' ORDER BY created_at, id LIMIT 100",
  ).all();
  return reply({ applications: rows.results.map(row => ({
    windowID: row.id, name: row.name, subtitle: row.subtitle, ...(row.place === null ? {} : { place: row.place }), link: row.link, appliedAt: stamp(row.created_at),
  })) });
}

async function operate(request, env, id, now) {
  await operator(request, env);
  const body = await readJSON(request, [], ['status', 'verified', 'receiverLimit', 'photoLimit', 'resolveReports']);
  if ((body.status !== undefined && !['active', 'paused', 'removed'].includes(body.status))
      || (body.verified !== undefined && typeof body.verified !== 'boolean')
      || (body.receiverLimit !== undefined && (!Number.isInteger(body.receiverLimit) || body.receiverLimit < 1 || body.receiverLimit > 1_000_000))
      || (body.photoLimit !== undefined && (!Number.isInteger(body.photoLimit) || body.photoLimit < 1 || body.photoLimit > 1_000_000))
      || (body.resolveReports !== undefined && body.resolveReports !== true)) refuse(422, 'invalid_change');
  if (!await env.DB.prepare('SELECT 1 AS found FROM windows WHERE id = ?').bind(id).first()) refuse(404, 'not_found');
  if (body.resolveReports) await env.DB.prepare('UPDATE reports SET resolved_at = ? WHERE window_id = ? AND resolved_at IS NULL').bind(now, id).run();
  if (body.status !== undefined && body.status !== 'removed') await env.DB.prepare('UPDATE windows SET status = ? WHERE id = ?').bind(body.status, id).run();
  if (body.verified !== undefined) await env.DB.prepare('UPDATE windows SET verified = ? WHERE id = ?').bind(body.verified ? 1 : 0, id).run();
  if (body.receiverLimit !== undefined) await env.DB.prepare('UPDATE windows SET receiver_limit = ? WHERE id = ?').bind(body.receiverLimit, id).run();
  if (body.photoLimit !== undefined) await env.DB.prepare('UPDATE windows SET photo_limit = ? WHERE id = ?').bind(body.photoLimit, id).run();
  if (body.status === 'removed') await removeWindow(env, id, now);
  const row = await env.DB.prepare('SELECT status, verified, receiver_limit, photo_limit FROM windows WHERE id = ?').bind(id).first();
  const open = await env.DB.prepare('SELECT COUNT(*) AS n FROM reports WHERE window_id = ? AND resolved_at IS NULL').bind(id).first();
  return reply({ status: row.status, verified: row.verified === 1, receiverLimit: row.receiver_limit, photoLimit: row.photo_limit, openReports: open.n });
}

// 運営が申し込みを見て通す画面。画面そのものは何も持たず、鍵を入れたあとに上の API を呼ぶ。
// 鍵は入力欄にあるあいだだけ使い、保存しない。運営の鍵を設定していないあいだは、画面も出さない。
const OPERATOR_HEADERS = {
  'Content-Security-Policy': "default-src 'none'; script-src 'self'; connect-src 'self'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'",
  'X-Frame-Options': 'DENY', 'X-Robots-Tag': 'noindex',
};
const OPERATOR_PAGE = `<!doctype html>
<html lang="ja">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="referrer" content="no-referrer">
<meta name="robots" content="noindex">
<title>公開のまどの申し込み</title>
<style>
body{font:16px/1.6 -apple-system,BlinkMacSystemFont,"Hiragino Sans",sans-serif;margin:0;padding:20px 16px 48px;background:#f2f2f7;color:#1c1c1e}
main{max-width:560px;margin:0 auto}h1{font-size:20px;margin:0 0 16px}
form{display:flex;gap:8px}input{flex:1;min-width:0;font:inherit;padding:12px;border:1px solid #c7c7cc;border-radius:12px}
button{font:inherit;font-weight:600;padding:12px 16px;border-radius:12px;border:1px solid #c7c7cc;background:#fff;color:#1c1c1e}
button.go{background:#007aff;border-color:#007aff;color:#fff}button:disabled{opacity:.4}
#note{color:#636366;margin:14px 2px}
article{background:#fff;border-radius:16px;padding:16px;margin:12px 0}article h2{font-size:17px;margin:0}
article p{margin:4px 0;color:#3a3a3c;overflow-wrap:anywhere}article small{color:#8e8e93}
article div{display:flex;gap:8px;margin-top:12px}article div button{flex:1}
</style>
</head>
<body>
<main>
<h1>公開のまどの申し込み</h1>
<form id="door"><input id="key" type="password" autocomplete="off" placeholder="運営の鍵" aria-label="運営の鍵"><button class="go">見る</button></form>
<p id="note" role="status"></p>
<div id="list"></div>
</main>
<script src="/operator.js"></script>
</body>
</html>
`;
const OPERATOR_SCRIPT = `'use strict';
const door = document.getElementById('door'), field = document.getElementById('key');
const note = document.getElementById('note'), list = document.getElementById('list');
const element = (name, text, parent) => { const made = document.createElement(name); if (text) made.textContent = text; parent.append(made); return made; };
async function ask(path, body) {
  const answer = await fetch(path, {
    method: body ? 'POST' : 'GET', cache: 'no-store', credentials: 'omit', referrerPolicy: 'no-referrer',
    headers: { Authorization: 'Bearer ' + field.value, ...(body ? { 'Content-Type': 'application/json' } : {}) },
    body: body ? JSON.stringify(body) : undefined,
  });
  if (!answer.ok) throw new Error(String(answer.status));
  return answer.json();
}
async function show() {
  list.replaceChildren();
  note.textContent = '読み込んでいます。';
  let found;
  try { found = (await ask('/v1/operator/windows')).applications; }
  catch { note.textContent = '開けませんでした。鍵を確かめてください。'; return; }
  note.textContent = found.length ? '申し込みは ' + found.length + ' 件です。リンクを開いて、猫の写真を公開している場所かを見てください。' : 'いま、申し込みはありません。';
  for (const item of found) {
    const card = element('article', '', list);
    element('h2', item.name, card);
    element('p', item.subtitle, card);
    const line = element('p', '', card);
    if (/^https:\\/\\//.test(item.link)) {
      const anchor = element('a', item.link, line);
      anchor.href = item.link; anchor.target = '_blank'; anchor.rel = 'noopener noreferrer';
    } else line.textContent = item.link;
    element('small', '申し込み ' + new Date(item.appliedAt).toLocaleString('ja-JP'), card);
    const row = element('div', '', card);
    const pass = element('button', '通す', row), decline = element('button', '断る', row);
    pass.className = 'go';
    const settle = (status, done) => async () => {
      if (status === 'removed' && !confirm('「' + item.name + '」を断ります。元には戻せません。')) return;
      pass.disabled = decline.disabled = true;
      try { await ask('/v1/operator/windows/' + item.windowID, status === 'active' ? { status, verified: true } : { status }); row.replaceChildren(); element('small', done, row); }
      catch { pass.disabled = decline.disabled = false; note.textContent = '変更できませんでした。もう一度お試しください。'; }
    };
    pass.addEventListener('click', settle('active', '通しました。'));
    decline.addEventListener('click', settle('removed', '断りました。'));
  }
}
door.addEventListener('submit', event => { event.preventDefault(); if (field.value.length >= 32) show(); else note.textContent = '鍵を入れてください。'; });
`;
function operatorScreen(env, path, head) {
  if (typeof env.OPERATOR_KEY !== 'string' || env.OPERATOR_KEY.length < 32) return reply('Not found', 404, 'text/plain; charset=utf-8', head);
  return path === '/operator' ? reply(OPERATOR_PAGE, 200, HTML, head, OPERATOR_HEADERS)
    : reply(OPERATOR_SCRIPT, 200, 'text/javascript; charset=utf-8', head, { 'X-Robots-Tag': 'noindex' });
}

export default {
  async fetch(request, env, _context, now = Date.now()) {
    const head = request.method === 'HEAD';
    // 入口の門。持ち主が開けると決めるまで、何も受け取らず、何も返さない。
    if (env.PUBLIC_WINDOWS_ENABLED !== 'YES') return reply('Public windows are closed', 503, 'text/plain; charset=utf-8', head);
    const url = new URL(request.url), method = request.method;
    try {
      // ページだけは、リンクを開くアプリが足す ?… を読まずに通す。
      const shown = /^\/w\/(w-[a-f0-9]{16})(\/photo\.jpg)?\/?$/.exec(url.pathname);
      if (shown && !(shown[2] && url.pathname.endsWith('/'))) {
        if (method !== 'GET' && !head) return reply('Method not allowed', 405, 'text/plain; charset=utf-8', false, { Allow: 'GET, HEAD' });
        return shown[2] ? await pagePhoto(env, shown[1], head, now) : await page(request, env, shown[1], head, now);
      }
      if (url.search) return reply('Not found', 404, 'text/plain; charset=utf-8', head);
      const read = /^\/windows\/(w-[a-f0-9]{16})\/(catalog\.json|window\.json|[a-f0-9]{64}\.jpg)$/.exec(url.pathname);
      if (read) {
        if (method !== 'GET' && !head) return reply('Method not allowed', 405, 'text/plain; charset=utf-8', false, { Allow: 'GET, HEAD' });
        return await publicRead(env, read[1], read[2], head, now);
      }
      if (url.pathname === '/v1/windows' && method === 'POST') return await createWindow(request, env, now);
      const owned = /^\/v1\/windows\/(w-[a-f0-9]{16})$/.exec(url.pathname);
      if (owned && method === 'DELETE') return await closeWindow(request, env, owned[1], now);
      const scoped = /^\/v1\/windows\/(w-[a-f0-9]{16})\/(photos|receivers|reports)(?:\/(p-[a-f0-9]{16}))?$/.exec(url.pathname);
      if (scoped) {
        const [, id, kind, photoID] = scoped;
        if (kind === 'photos' && !photoID && method === 'POST') return await postPhoto(request, env, id, now);
        if (kind === 'photos' && photoID && method === 'DELETE') return await withdrawPhoto(request, env, id, photoID, now);
        if (kind === 'receivers' && !photoID && (method === 'POST' || method === 'DELETE')) return await receive(request, env, id, now);
        if (kind === 'reports' && !photoID && method === 'POST') return await report(request, env, id, now);
      }
      if ((url.pathname === '/operator' || url.pathname === '/operator.js') && (method === 'GET' || head)) return operatorScreen(env, url.pathname, head);
      if (url.pathname === '/v1/operator/windows' && method === 'GET') return await applications(request, env);
      const operated = /^\/v1\/operator\/windows\/(w-[a-f0-9]{16})$/.exec(url.pathname);
      if (operated && method === 'POST') return await operate(request, env, operated[1], now);
      return reply('Not found', 404, 'text/plain; charset=utf-8', head);
    } catch (error) {
      if (error instanceof Refusal) return reply({ error: error.code }, error.status);
      return reply({ error: 'unavailable' }, 503, undefined, false, { 'Retry-After': '300' });
    }
  },
};
