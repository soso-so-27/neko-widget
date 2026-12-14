import worker from './index.js';
import { instant } from './scheduled.js';

export const BLACK_CAT_NAME = 'のわ';
export const BLACK_CAT_CREDIT = 'ねこのまど（AI で作った画像）';
export const LOOP_IMAGES_PATH = '/__program/images/';
const DAY = 86400000, HASH = /^[a-f0-9]{64}$/;
const exact = (v, names) => v && typeof v === 'object' && !Array.isArray(v)
  && Object.keys(v).length === names.length && names.every(k => Object.hasOwn(v, k));
const require = value => { if (!value) throw new Error('Invalid black-cat loop'); };
const stamp = value => new Date(value).toISOString().replace('.000Z', 'Z');
const dayStart = at => Math.floor((at + 9 * 3600000) / DAY) * DAY - 9 * 3600000;
const midnight = value => { const at = instant(value); require(dayStart(at) === at); return at; };

export function loopPosition(epoch, at) {
  const days = Math.floor((dayStart(at) - instant(epoch.cycleStartsAt)) / DAY);
  require(days >= 0 && Number.isSafeInteger(days));
  return days % epoch.order.length;
}

export function validBlackCatCaption(value) {
  return typeof value === 'string' && value.trim() === value && value.length > 0
    && [...value].length <= 100 && !/[\u0000-\u001f\u007f-\u009f\u2028\u2029\ud800-\udfff]/u.test(value);
}

export const isBlackCatLoop = index => index?.schemaVersion === 3 || index?.schemaVersion === 4;

export function validateBlackCatLoop(index) {
  require(exact(index, ['schemaVersion', 'credit', 'images', 'epochs', ...(Object.hasOwn(index ?? {}, 'updatedAt') ? ['updatedAt'] : [])]) && isBlackCatLoop(index)
    && index.credit === BLACK_CAT_CREDIT && Array.isArray(index.images) && index.images.length >= 1 && index.images.length <= 600
    && Array.isArray(index.epochs) && index.epochs.length >= 1 && index.epochs.length <= 64);
  const hashes = new Set();
  if (index.updatedAt !== undefined) require(Number.isFinite(instant(index.updatedAt)));
  for (const image of index.images) {
    const hasCaption = index.schemaVersion === 4 && Object.hasOwn(image ?? {}, 'caption');
    require(exact(image, ['sha256', 'width', 'height', ...(hasCaption ? ['caption'] : [])])
      && (!hasCaption || validBlackCatCaption(image.caption)) && HASH.test(image.sha256) && !hashes.has(image.sha256)
      && Number.isInteger(image.width) && image.width >= 1 && image.width <= 2048
      && Number.isInteger(image.height) && image.height >= 1 && image.height <= 2048);
    hashes.add(image.sha256);
  }
  const referenced = new Set();
  for (const [i, epoch] of index.epochs.entries()) {
    require(exact(epoch, ['action', 'startsAt', 'cycleStartsAt', 'order'])
      && Array.isArray(epoch.order) && epoch.order.length >= 1 && epoch.order.length <= 60
      && new Set(epoch.order).size === epoch.order.length && epoch.order.every(hash => hashes.has(hash)));
    epoch.order.forEach(hash => referenced.add(hash));
    const start = midnight(epoch.startsAt), cycle = midnight(epoch.cycleStartsAt);
    require(cycle <= start);
    if (i === 0) { require(epoch.action === 'create' && cycle === start); continue; }
    const previous = index.epochs[i - 1];
    require(start > instant(previous.startsAt));
    if (epoch.action === 'append') {
      require(epoch.order.length > previous.order.length && previous.order.every((hash, n) => epoch.order[n] === hash));
      // Continue the prior cycle, including newly appended slots before 001.
      const nextPosition = loopPosition(previous, start - DAY) + 1;
      require(cycle === start - nextPosition * DAY);
    } else { require(epoch.action === 'reset' && cycle === start); }
  }
  require(referenced.size === hashes.size);
  return index;
}

export function blackCatDay(index, now) {
  require(Number.isFinite(now));
  const epoch = index.epochs.findLast(value => instant(value.startsAt) <= now);
  if (!epoch) return null;
  const start = dayStart(now), end = start + DAY;
  const photos = [start, end].map(at => {
    const dayEpoch = index.epochs.findLast(value => instant(value.startsAt) <= at);
    const selected = dayEpoch.order[loopPosition(dayEpoch, at)];
    const image = index.images.find(value => value.sha256 === selected);
    require(image);
    const date = stamp(at + 9 * 3600000).slice(0, 10);
    return {
      id: 'black-' + date.replaceAll('-', ''), catID: 'generated-black-cat', catName: BLACK_CAT_NAME, credit: index.credit,
      publishedAt: stamp(at), expiresAt: stamp(at + DAY), imageFilename: selected + '.jpg', ...image,
    };
  });
  return { start, end, epoch, catalog: { schemaVersion: 1, channelID: 'black-cats', enabled: true,
    generatedAt: stamp(Math.max(start, index.updatedAt === undefined ? start : instant(index.updatedAt))),
    validUntil: stamp(end + DAY), photos } };
}

// The program labels its rotation by the Japanese calendar date. Keep that
// order, but publish each label during the recipient’s actual civil day.
export function localBlackCatDay(index, now, timeZone) {
  const date = new Intl.DateTimeFormat('en-US', { timeZone, calendar: 'gregory',
    year: 'numeric', month: '2-digit', day: '2-digit' });
  function dateIndex(at) {
    const parts = Object.fromEntries(date.formatToParts(at).map(part => [part.type, part.value]));
    return Date.UTC(+parts.year, +parts.month - 1, +parts.day) / DAY;
  }
  // Find the first second with this civil date, including DST at midnight.
  function nextMidnight(at) {
    const today = dateIndex(at);
    let lo = Math.floor(at / 1000), hi = lo + 48 * 3600;
    while (lo + 1 < hi) {
      const mid = Math.floor((lo + hi) / 2);
      if (dateIndex(mid * 1000) === today) lo = mid;
      else hi = mid;
    }
    return hi * 1000;
  }
  const end = nextMidnight(now);
  let previous = now - DAY;
  while (dateIndex(previous) === dateIndex(now)) previous -= DAY;
  // Search backwards from now (a 23-hour day may skip over the previous date at -24h).
  let lo = Math.floor(previous / 1000), hi = Math.floor(now / 1000);
  const today = dateIndex(now);
  while (lo + 1 < hi) {
    const mid = Math.floor((lo + hi) / 2);
    if (dateIndex(mid * 1000) === today) hi = mid;
    else lo = mid;
  }
  const start = hi * 1000;
  const nominal = at => dateIndex(at) * DAY - 9 * 3600000;
  const selected = blackCatDay(index, nominal(start));
  if (!selected || now < instant(index.epochs[0].startsAt)) return null;
  const generated = Math.max(start, Math.floor(now / 1000) * 1000,
    index.updatedAt === undefined ? start : instant(index.updatedAt));
  const after = nextMidnight(end);
  const photos = [start, end].filter(at => at <= generated + DAY).map(at => {
    const template = blackCatDay(index, nominal(at)).catalog.photos[0];
    return { ...template, publishedAt: stamp(at), expiresAt: stamp(at === start ? end : after) };
  });
  return { ...selected, start, end, catalog: { ...selected.catalog, generatedAt: stamp(generated),
    validUntil: stamp(Math.min(after, generated + 2 * DAY)), photos } };
}

const response = (status, head) => new Response(head ? null : status === 404 ? 'Not found' : 'Feed temporarily unavailable', {
  status, headers: { 'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff', 'Referrer-Policy': 'no-referrer' },
});

export async function serveBlackCatLoop(request, env, index) {
  const url = new URL(request.url), head = request.method === 'HEAD';
  const route = /^\/windows\/black-cats\/(catalog\.json|[a-f0-9]{64}\.jpg)$/.exec(url.pathname);
  if (url.search || !route) return response(404, head);
  const zone = request.headers.get('X-Window-Time-Zone');
  let selected;
  try {
    selected = zone ? localBlackCatDay(index, Date.now(), zone) : blackCatDay(index, Date.now());
  } catch { return response(503, head); }
  if (!selected) return response(503, head);
  if (instant(selected.catalog.generatedAt) > Date.now()) return response(503, head);
  const filenames = new Set(selected.catalog.photos.map(photo => photo.imageFilename));
  // Only today and the explicitly listed next day are eligible for preloading.
  if (route[1] !== 'catalog.json' && !filenames.has(route[1])) return response(404, head);
  const binding = { async fetch(input) {
    const requested = new URL(input.url);
    if (requested.pathname === '/windows/black-cats/catalog.json') return new Response(JSON.stringify(selected.catalog));
    const filename = requested.pathname.slice('/windows/black-cats/'.length);
    if (!filenames.has(filename)) return new Response(null, { status: 404 });
    return env.OFFICIAL_ASSETS.fetch(new Request(new URL(LOOP_IMAGES_PATH + filename, url), { redirect: 'manual' }));
  } };
  // Reuse the existing bounded reader and image digest validation. It also
  // rechecks expiry after I/O. The outer check covers catalog I/O as well.
  const result = await worker.fetch(request, { OFFICIAL_ASSETS: binding });
  if (Date.now() < selected.start || Date.now() >= selected.end) return response(503, head);
  return result;
}
