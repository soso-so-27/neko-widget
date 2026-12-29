import { createHash } from 'node:crypto';
import { appendFile, mkdir, readFile, writeFile } from 'node:fs/promises';
import { dirname, resolve, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const repository = fileURLToPath(new URL('../../../', import.meta.url));
export const applicationIdentifier = 'FF96XYPPH2.jp.nekowidget.app';
export const invitationPaths = ['/join', '/family-join'];
// 12/28 (お店・団体のまど): one page per public window, the link a shop posts.
// A page, not a universal link: the site association stays as it is.
export const windowPaths = ['/w/black-cats'];
export const policyPaths = ['/', '/privacy/', '/support/', '/community/', '/guide/', '/tokushoho/'];
// These pages live on the official static host only. Keep legacy GitHub redirects unchanged.
export const readingPaths = ['/guide/first-week/', '/guide/vet-visit/', '/guide/first-apps/', '/guide/choosing-photos/', '/guide/cat-care-note/', '/guide/adoption-update/', '/guide/cat-id-photos/', '/guide/two-cats/', '/guide/family-meals/', '/guide/cat-documents/', '/guide/photo-widget/', '/guide/lost-cat-first-steps/', '/guide/cat-emergency-kit/', '/guide/cat-sitter-handover/', '/guide/cat-weight-record/'];
export const englishPaths = ['/en/', '/en/support/', '/en/plus/', '/en/privacy/', '/en/community/', '/en/guide/lost-cat-first-steps/', '/en/guide/cat-emergency-kit/', '/en/guide/cat-sitter-handover/', '/en/guide/cat-weight-record/'];
const pressPath = '/press/';
// Like LP photos, only the explicitly listed exports from outside Git belong in the full package.
const pressImages = ['nekonomado-icon.png', 'nekonomado-widget.jpg', 'nekonomado-family.jpg', 'nekonomado-photos.jpg'];
export const policyFile = path => path === '/' ? 'index.html' : path.slice(1) + 'index.html';
// Keep the verified HTML intact in transit. Invitation secrets are fragments,
// so only the static page is served and it must be revalidated on every visit.
// Every public page carries it: without no-transform the CDN adds its analytics
// script to the HTML, which the page policy then blocks.
const verifiedCache = "  Cache-Control: public, max-age=0, must-revalidate, no-transform\n";
const baseHeaders = `/*
  Referrer-Policy: no-referrer
  Content-Security-Policy: default-src 'none'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'
  X-Content-Type-Options: nosniff
/.well-known/apple-app-site-association
  Content-Type: application/json
  Cache-Control: public, max-age=300
`;

// Also used by the public policy/invitation comparison in CI, which has no photos.
export async function preparePublicDocuments(output) {
  const aasa = (await readFile(join(repository, 'docs/.well-known/apple-app-site-association'), 'utf8')).replace(/\r\n/g, '\n');
  const expected = {applinks:{details:[{appIDs:[applicationIdentifier],components:invitationPaths.map(path=>({'/':path}))}]}};
  if (JSON.stringify(JSON.parse(aasa)) !== JSON.stringify(expected)) throw Error('Unexpected invitation application or path');
  const css = (await readFile(join(repository, 'docs/assets/site.css'), 'utf8')).replace(/\r\n/g, '\n');
  if (/@import|url\s*\(/iu.test(css)) throw Error('Invitation CSS must not load external resources');
  const pages = await Promise.all(invitationPaths.map(async path => {
    const html = (await readFile(join(repository, 'docs', path.slice(1)+'.html'), 'utf8')).replace(/\r\n/g, '\n');
    if (!html.includes('<link rel="stylesheet" href="assets/site.css">')) throw Error('Expected shared stylesheet');
    if (/<(?:form|input|iframe|img)\b|<script[^>]+src|\bon\w+\s*=/iu.test(html)) throw Error('Unexpected active content');
    if (!html.includes('nekowidget://' + path.slice(1)) || !html.includes('class="button primary" href="https://apps.apple.com/app/id6801962436"')) throw Error('Invitation target missing');
    // No Smart App Banner: its 「開く」 cannot carry the fragment, so it would open the app without the invitation (11/24).
    if (html.includes('apple-itunes-app')) throw Error('Smart App Banner would drop the invitation');
    return html.replace('<link rel="stylesheet" href="assets/site.css">', '<style>' + css + '</style>');
  }));
  const windowPages = await Promise.all(windowPaths.map(async path => {
    const id = /^\/w\/([a-z0-9-]{1,64})$/u.exec(path)?.[1];
    if (!id) throw Error('Unexpected window path');
    const html = (await readFile(join(repository, 'docs', path.slice(1)+'.html'), 'utf8')).replace(/\r\n/g, '\n');
    if (!html.includes('<link rel="stylesheet" href="../assets/site.css">')) throw Error('Expected shared stylesheet');
    if (/<(?:form|input|iframe)\b|<script[^>]+src|\bon\w+\s*=|\b(?:fetch|XMLHttpRequest|sendBeacon)\b/iu.test(html)) throw Error('Unexpected active content');
    // One picture of what the window delivers, from this site only.
    const pictures = [...html.matchAll(/<img\b[^>]*>/giu)].map(m => m[0]);
    if (pictures.length !== 1 || !/^<img src="\/w\/images\/[a-z0-9-]+\.jpg" alt="[^"<>]+" width="720" height="720">$/u.test(pictures[0])
        || !pictures[0].startsWith('<img src="/w/images/' + id + '.jpg"')
        || !html.includes('<meta property="og:image" content="https://nekonomado.com/w/images/' + id + '.jpg">')) throw Error('Unapproved window picture');
    if (!html.includes('id="open-app" href="nekowidget://public-window?window=' + id + '"') || !html.includes('class="button primary" href="https://apps.apple.com/app/id6801962436"')) throw Error('Window target missing');
    if (!html.includes('<link rel="canonical" href="https://nekonomado.com' + path + '">')) throw Error('Window page names another address');
    return html.replace('<link rel="stylesheet" href="../assets/site.css">', '<style>' + css + '</style>');
  }));
  const hash = text => "'sha256-" + createHash('sha256').update(text).digest('base64') + "'";
  let headers = baseHeaders;
  for (let i = 0; i < windowPages.length; i++) {
    const hashes = tag => [...windowPages[i].matchAll(new RegExp('<' + tag + '>([\\s\\S]*?)</' + tag + '>', 'g'))].map(m => hash(m[1])).join(' ');
    headers += windowPaths[i] + "\n" + verifiedCache + "  Content-Type: text/html; charset=utf-8\n  ! Content-Security-Policy\n  Content-Security-Policy: default-src 'none'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'; img-src 'self'; script-src " + hashes('script') + "; style-src 'self' " + hashes('style') + "\n";
  }
  for (let i = 0; i < pages.length; i++) {
    const hashes = tag => [...pages[i].matchAll(new RegExp('<' + tag + '>([\\s\\S]*?)</' + tag + '>', 'g'))].map(m => hash(m[1])).join(' ');
    // Override, rather than append to, the restrictive wildcard CSP.
    headers += invitationPaths[i] + "\n" + verifiedCache + "  Content-Type: text/html; charset=utf-8\n  ! Content-Security-Policy\n  Content-Security-Policy: default-src 'none'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'; script-src " + hashes('script') + "; style-src 'self' " + hashes('style') + "\n";
  }
  await mkdir(output); // Refuse existing output; never erase a prior deployment.
  await mkdir(join(output, '.well-known'));
  await writeFile(join(output, '.well-known/apple-app-site-association'), aasa);
  for (let i=0;i<pages.length;i++) await writeFile(join(output, invitationPaths[i].slice(1)), pages[i]);
  await mkdir(join(output, 'w'));
  for (let i=0;i<windowPages.length;i++) await writeFile(join(output, windowPaths[i].slice(1)), windowPages[i]);
  let redirects = '';
  for (const path of [...policyPaths, ...readingPaths, pressPath, ...englishPaths]) {
    const home = path === '/' || path === '/en/';
    const reading = readingPaths.includes(path);
    const press = path === pressPath;
    const file = policyFile(path);
    const html = (await readFile(join(repository, 'docs', file), 'utf8')).replace(/\r\n/g, '\n');
    if (/<(?:script|form|input|iframe|style)\b|\bon\w+\s*=/iu.test(html) || (!home && !reading && !press && /<img\b/iu.test(html))) {
      throw Error('Unexpected active policy content');
    }
    if (press) {
      for (const [tag] of html.matchAll(/<img\b[^>]*>/giu)) {
        const name = /^<img src="images\/([\w.-]+)"/u.exec(tag)?.[1];
        if (!pressImages.includes(name) || /\bsrcset\s*=/iu.test(tag)) throw Error('Unapproved press image');
      }
    }
    // Only reference the public, already packaged images; never read new photo files.
    if (home || reading) {
      const allowed = new Set(storeImages.map(name => '/app/images/store/' + name));
      if (path === '/guide/first-apps/') {
        for (const name of ['nekonomado-photos.jpg', 'nekonomado-family.jpg']) {
          if (pressImages.includes(name)) allowed.add('/press/images/' + name);
        }
      }
      if (home) {
        for (const name of pressImages) allowed.add('/press/images/' + name);
        allowed.add('/app/images/app-icon-180.png');
        allowed.add('/app/images/app-store-badge-black.svg');
      }
      for (const [tag] of html.matchAll(/<img\b[^>]*>/giu)) {
        const src = /^<img src="([^"]+)"/u.exec(tag)?.[1];
        if (!allowed.has(src) || /\bsrcset\s*=/iu.test(tag)) throw Error('Unapproved site image');
      }
    }
    if (path !== '/') await mkdir(join(output, path.slice(1)), { recursive: true });
    await writeFile(join(output, file), html);
    redirects += path + ' /' + file + ' 200\n';
    if (path !== '/') redirects += path.slice(0, -1) + ' ' + path + ' 301\n';
    // The deployed rules map sorts "/" before "/*", so a path-only root
    // detach runs too early. A host-qualified root sorts after the wildcard.
    for (const target of [path === '/' ? 'https://nekonomado.com/' : path, '/' + file]) headers += target + "\n" + verifiedCache + "  Content-Type: text/html; charset=utf-8\n  ! Content-Security-Policy\n  Content-Security-Policy: default-src 'none'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'; style-src 'self'" + (home || reading || press ? "; img-src 'self'" : "") + "\n";
  }
  await mkdir(join(output, 'assets'));
  await writeFile(join(output, 'assets/site.css'), css);
  for (const file of ['assets/en.css', 'assets/home.css', 'assets/reading.css', 'press/press.css', 'sitemap.xml', 'robots.txt']) {
    const text = await readFile(join(repository, 'docs', file), 'utf8');
    await writeFile(join(output, file), text.replace(/\r\n/g, '\n'));
  }
  headers += "/sitemap.xml\n  Content-Type: application/xml; charset=utf-8\n";
  headers += "/robots.txt\n  Content-Type: text/plain; charset=utf-8\n";
  await writeFile(join(output, '_redirects'), redirects);
  await writeFile(join(output, '_headers'), headers);
}

// Only these existing LP exports may leave the private photo directory.
// It also contains unused images, so never copy that directory recursively.
const storeImages = [
  'NYXC6588.webp', 'IMG_7671.webp', 'IMG_7855.webp', 'IMG_9423.webp',
  'flyer.webp', 'konoko_full.webp', 'og.png', 'months/m10.webp', 'months/p2.webp',
  'nowa_peek_wink.png', 'nowa_loaf.webp', 'nowa_sit_up.webp',
  'device/iphone16pro_black.webp', 'device/paper_tile.webp',
  // 12/29: the top page's home screen. Drawings made for this site (a phone body, six icons, three more poses of Nowa), not photos.
  'device/iphone_silver.webp', 'nowa_peek_down.webp', 'nowa_joy.webp', 'nowa_point_down.webp',
  ...['clock', 'notes', 'messages', 'music', 'camera', 'weather'].map(name => 'home/' + name + '.webp'),
  ...Array.from({length: 28}, (_, i) => 'wall/w' + String(i + 1).padStart(2, '0') + '.webp'),
];

// The quiz uses only the twenty reviewed, metadata-free WebP exports.
// Keep original filenames, the owner's draft, and private photos out of Git.
const playImages = Array.from({length: 10}, (_, i) => ['cat', 'fur'].map(kind => kind + (i + 1) + '.webp')).flat();

async function readPlayPages(storeDirectory) {
  const pages = [];
  for (const route of ['/play/', '/play/white/']) {
    const file = policyFile(route);
    let html = (await readFile(join(repository, 'docs', file), 'utf8')).replace(/\r\n/g, '\n');
    if (route === '/play/white/') {
      // One request keeps the reveal instant in the in-app browser.
      for (const name of playImages) {
        const mark = '"photos/' + name + '"';
        if (html.split(mark).length !== 2) throw Error('Unexpected quiz reference ' + name);
        const img = await readFile(join(storeDirectory, 'play-white', name));
        if (img.length > 120000 || img.toString('ascii', 0, 4) !== 'RIFF' || img.toString('ascii', 8, 12) !== 'WEBP'
            || img.includes('EXIF') || img.includes('XMP ')) throw Error('Invalid quiz export ' + name);
        html = html.replace(mark, '"data:image/webp;base64,' + img.toString('base64') + '"');
      }
    }
    if (/<(?:form|iframe|input)\b|<script\s|<[^>]*\son\w+\s*=|https?:\/\/(?!nekonomado\.com\/)/i.test(html)) throw Error('Unexpected play content');
    const hashes = tag => [...html.matchAll(new RegExp('<' + tag + '>([\\s\\S]*?)</' + tag + '>', 'g'))]
      .map(m => "'sha256-" + createHash('sha256').update(m[1]).digest('base64') + "'").join(' ');
    const policy = "default-src 'none'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'; img-src 'self'"
      + (route === '/play/white/' ? " data:" : "") + "; style-src " + hashes('style') + "; script-src " + hashes('script');
    pages.push({route, file, html, policy});
  }
  return pages;
}

// Only the notebook and cat tools accept a local photo. Both use an offline document export.
// Storage is only for reading or removing existing tab drafts. No network calls or analytics.
// One address per tool, so each can be found by its own words. A tool's page is the
// list page of its language with its own head and opening lines, and it opens that tool.
export const toolKinds = ['lost', 'vet', 'care', 'kit', 'profile'];
export async function readToolWords() {
  const table = JSON.parse(await readFile(join(repository, 'docs/tools/pages.json'), 'utf8'));
  if (Object.keys(table).join() !== toolKinds.join()) throw Error('Unexpected tool pages');
  return toolKinds.flatMap(kind => ['ja', 'en'].map(lang => {
    const {slug} = table[kind], words = table[kind][lang];
    if (!/^[a-z]+(?:-[a-z]+)+$/u.test(slug) || Object.keys(words).join() !== 'title,description,heading,lead'
        || Object.values(words).some(text => typeof text !== 'string' || !text.trim() || /[<>]|https?:/u.test(text))) throw Error('Unexpected tool page words');
    return {route: (lang === 'en' ? '/en' : '') + '/tools/' + slug + '/', kind, lang, slug, words};
  }));
}

function toolPage(html, {kind, lang, slug, words}) {
  const text = value => value.replace(/&/g, '&amp;').replace(/"/g, '&quot;');
  const swap = (from, to, count = 1) => {
    const parts = html.split(from);
    if (parts.length !== count + 1) throw Error('Unexpected tool page source');
    html = parts.join(to);
  };
  // The script sends older #links to the same address, so the two lists of names must agree.
  swap(kind + ":'" + slug + "'", kind + ":'" + slug + "'");
  swap('<html lang="' + lang + '">', '<html lang="' + lang + '" data-tool="' + kind + '">');
  swap('href="https://nekonomado.com/tools/"', 'href="https://nekonomado.com/tools/' + slug + '/"', lang === 'en' ? 1 : 2);
  swap('href="https://nekonomado.com/en/tools/"', 'href="https://nekonomado.com/en/tools/' + slug + '/"', lang === 'en' ? 3 : 2);
  for (const [pattern, to] of [
    [/<meta name="description" content="[^"]*">/gu, '<meta name="description" content="' + text(words.description) + '">'],
    [/<title>[^<]*<\/title>/gu, '<title>' + text(words.title) + '</title>'],
  ]) {
    if ((html.match(pattern) || []).length !== 1) throw Error('Unexpected tool page head');
    html = html.replace(pattern, () => to);
  }
  swap('<section id="hub">', '<section id="hub" hidden>');
  swap('<section id="entry" hidden><h1 id="subject"></h1><small id="caption"></small>',
    '<section id="entry"><h1 id="subject">' + text(words.heading) + '</h1><p id="lead">' + text(words.lead) + '</p><small id="caption"></small>');
  return html;
}

async function readToolPage(assets, route, tool) {
  const file = policyFile(route);
  const list = tool ? (tool.lang === 'en' ? '/en/tools/' : '/tools/') : route;
  let html = (await readFile(join(repository, 'docs', policyFile(list)), 'utf8')).replace(/\r\n/g, '\n');
  if (list === '/en/tools/') {
    // The English page has its own words. Its styles and script are the Japanese page's, so the two cannot drift.
    const source = (await readFile(join(repository, 'docs/tools/index.html'), 'utf8')).replace(/\r\n/g, '\n');
    for (const tag of ['style', 'script']) {
      const marker = '\n/* TOOLS_' + (tag === 'style' ? 'CSS' : 'JS') + ' */\n';
      const parts = source.split('<' + tag + '>');
      if (html.split(marker).length !== 2 || parts.length !== 2 || parts[1].split('</' + tag + '>').length !== 2) throw Error('Missing shared tool block');
      html = html.replace(marker, () => parts[1].split('</' + tag + '>')[0]);
    }
  }
  if (tool) html = toolPage(html, tool);
  if (/<(?:form|iframe|object|embed|script\s|style\s)|<[^>]*\son\w+\s*=|\b(?:fetch|XMLHttpRequest|sendBeacon|localStorage|indexedDB|WebSocket|document\.cookie|EventSource)\b|https?:\/\/(?!nekonomado\.com\/(?:report|(?:en\/)?tools(?:\/[a-z]+(?:-[a-z]+)+)?)\/"|apps\.apple\.com\/jp\/app\/id6801962436"|apps\.apple\.com\/jp\/app\/apple-store\/id6801962436\?pt=129316169&amp;ct=web_tools&amp;mt=8"|apps\.apple\.com\/app\/apple-store\/id6801962436\?pt=129316169&amp;ct=web_tools_en&amp;mt=8"|www\.w3\.org\/2000\/svg")/i.test(html)
      || [...html.matchAll(/<input\b[^>]*type="file"/ig)].length !== 1) {
    throw Error('Unexpected report content');
  }
  // Inline only these already-published exports. The example works offline once loaded.
  for (const [path, type] of [['images/app-icon-180.png','png'], ['images/store/nowa_peek_wink.png','png'], ['images/store/IMG_7855.webp','webp']]) {
    if (route !== '/report/' && type === 'webp') continue;
    const mark = '/app/' + path;
    if (html.split(mark).length !== 2) throw Error('Missing report image ' + path);
    html = html.replace(mark, 'data:image/' + type + ';base64,' + assets.get(path).toString('base64'));
  }
  const hash = tag => {
    const block = html.split('<' + tag + '>');
    if (block.length !== 2 || block[1].split('</' + tag + '>').length !== 2) throw Error('Unexpected report ' + tag);
    return "'sha256-" + createHash('sha256').update(block[1].split('</' + tag + '>')[0]).digest('base64') + "'";
  };
  const policy = "default-src 'none'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'; connect-src 'none'; img-src data: blob:; style-src "
    + hash('style') + '; script-src ' + hash('script');
  return {route, file, html, policy};
}

async function writeInteractivePages(output, pages) {
  const sharedPolicies = new Map();
  for (const {route, file, html, policy} of pages) {
    await mkdir(dirname(join(output, file)), {recursive:true});
    await writeFile(join(output, file), html);
    await appendFile(join(output, '_redirects'), route + ' /' + file + ' 200\n' + route.slice(0, -1) + ' ' + route + ' 301\n');
    // Cloudflare accepts at most 100 header rules. The tool pages of one
    // language share one policy and are the only files in their directory, so
    // each directory takes one rule instead of two per page.
    const shared = sharedHeaderDirectories.find(directory => route.startsWith(directory));
    if (shared) {
      if (!sharedPolicies.has(shared)) {
        sharedPolicies.set(shared, policy);
        await appendFile(join(output, '_headers'), shared + '*' + interactiveHeaders(policy));
      } else if (sharedPolicies.get(shared) !== policy) throw Error('Tool pages need one shared policy: ' + route);
      continue;
    }
    for (const target of [route, '/' + file]) {
      await appendFile(join(output, '_headers'), target + interactiveHeaders(policy));
    }
  }
}

const sharedHeaderDirectories = ['/tools/', '/en/tools/'];
const interactiveHeaders = policy => "\n  Content-Type: text/html; charset=utf-8\n"
  + "  Cache-Control: public, max-age=0, must-revalidate, no-transform\n"
  + "  ! Content-Security-Policy\n  Content-Security-Policy: " + policy + "\n";

export async function prepareInvitationAssets(output, storeDirectory = join(repository, 'lp/images/store')) {
  const source = join(repository, 'docs/app');
  const html = (await readFile(join(source, 'index.html'), 'utf8')).replace(/\r\n/g, '\n');
  const [script] = html.matchAll(/<script>([\s\S]*?)<\/script>/g);
  const scriptHash = createHash('sha256').update(script[1]).digest('base64');
  const csp = "default-src 'none'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'; "
    + "img-src 'self'; style-src 'self'; style-src-attr 'unsafe-inline'; script-src 'sha256-" + scriptHash + "'";
  const files = [
    'assets/lp.css', 'assets/v32.css', 'assets/mock.css',
    'images/app-icon-180.png', 'images/app-store-badge-black.svg',
  ];
  // Read every input before creating a package. A clean checkout requires the
  // approved out-of-repository exports, even if only one photo is missing.
  const assets = await Promise.all([
    ...files.map(async file => [file, await readFile(join(source, file))]),
    ...storeImages.map(async file => ['images/store/' + file, await readFile(join(storeDirectory, file))]),
  ]);
  const press = await Promise.all(pressImages.map(async name =>
    [name, await readFile(join(storeDirectory, 'press', name))]));
  const windowPictures = await Promise.all(windowPaths.map(async path => {
    const name = path.slice(3) + '.jpg';
    const picture = await readFile(join(storeDirectory, 'windows', name));
    // A plain JPEG without the camera's or an editor's record.
    if (picture.length > 200000 || picture.readUInt16BE(0) !== 0xffd8 || picture.includes('Exif') || picture.includes('http://ns.adobe.com')) throw Error('Invalid window picture ' + name);
    return [name, picture];
  }));
  const play = await readPlayPages(storeDirectory);
  const tools = await Promise.all([
    ...['/report/', '/tools/', '/en/tools/'].map(route => readToolPage(new Map(assets), route)),
    ...(await readToolWords()).map(tool => readToolPage(new Map(assets), tool.route, tool)),
  ]);
  await preparePublicDocuments(output);
  await writeInteractivePages(output, [...play, ...tools]);
  await mkdir(join(output, 'w/images'));
  for (const [name, content] of windowPictures) await writeFile(join(output, 'w/images', name), content);
  const pressDir = join(output, 'press/images');
  await mkdir(pressDir);
  for (const [name, content] of press) await writeFile(join(pressDir, name), content);
  for (const [file, content] of [['index.html', html], ...assets]) {
    const target = join(output, 'app', file);
    await mkdir(dirname(target), {recursive: true});
    await writeFile(target, content);
  }
  await appendFile(join(output, '_redirects'), '/app/ /app/index.html 200\n/app /app/ 301\n');
  for (const path of ['/app/', '/app/index.html']) {
    await appendFile(join(output, '_headers'), path + "\n  Content-Type: text/html; charset=utf-8\n"
      + "  Cache-Control: public, max-age=0, must-revalidate, no-transform\n"
      + "  ! Content-Security-Policy\n  Content-Security-Policy: " + csp + "\n");
  }
  const rules = (await readFile(join(output, '_headers'), 'utf8')).split('\n').filter(line => /^\S/u.test(line));
  if (rules.length > 100) throw Error('Cloudflare accepts at most 100 header rules; this package has ' + rules.length);
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  if (![3, 4].includes(process.argv.length)) throw Error('Usage: node scripts/invitation-assets.mjs NEW_OUTPUT_DIRECTORY [LP_STORE_IMAGES]');
  await prepareInvitationAssets(resolve(process.argv[2]), process.argv[3]);
  console.log('Prepared invitations, policy pages, AASA and the landing page.');
}
