import { test } from 'node:test';
import assert from 'node:assert/strict';
import { access, mkdir, mkdtemp, readFile, readdir, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { preparePublicDocuments, prepareInvitationAssets, applicationIdentifier, windowPaths, policyPaths, readingPaths, englishPaths, policyFile, readToolWords } from '../scripts/invitation-assets.mjs';

test('packs both exact invitation paths from docs with hash-scoped active content and unchanged AASA', async () => {
  const parent = await mkdtemp(join(tmpdir(), 'neko-invitation-'));
  const out=join(parent,'assets');
  await preparePublicDocuments(out);
  assert.deepEqual((await readdir(out)).sort(), ['.well-known','_headers','_redirects','assets','community','en','family-join','guide','index.html','join','press','privacy','robots.txt','sitemap.xml','support','tokushoho','w']);
  for (const path of [...policyPaths, ...englishPaths]) {
    const file = policyFile(path);
    const html = await readFile(join(out,file),'utf8');
    assert.equal(html, (await readFile(new URL('../../../docs/'+file,import.meta.url),'utf8')).replace(/\r\n/g,'\n'));
    assert.deepEqual([...html.matchAll(/<link rel="canonical" href="([^"]+)"/gu)].map(m => m[1]), ['https://nekonomado.com' + path]);
  }
  const redirects = await readFile(join(out,'_redirects'),'utf8');
  assert.equal(redirects, '/ /index.html 200\n/privacy/ /privacy/index.html 200\n/privacy /privacy/ 301\n/support/ /support/index.html 200\n/support /support/ 301\n/community/ /community/index.html 200\n/community /community/ 301\n/guide/ /guide/index.html 200\n/guide /guide/ 301\n/tokushoho/ /tokushoho/index.html 200\n/tokushoho /tokushoho/ 301\n/guide/first-week/ /guide/first-week/index.html 200\n/guide/first-week /guide/first-week/ 301\n/guide/vet-visit/ /guide/vet-visit/index.html 200\n/guide/vet-visit /guide/vet-visit/ 301\n/guide/first-apps/ /guide/first-apps/index.html 200\n/guide/first-apps /guide/first-apps/ 301\n/guide/choosing-photos/ /guide/choosing-photos/index.html 200\n/guide/choosing-photos /guide/choosing-photos/ 301\n/guide/cat-care-note/ /guide/cat-care-note/index.html 200\n/guide/cat-care-note /guide/cat-care-note/ 301\n/guide/adoption-update/ /guide/adoption-update/index.html 200\n/guide/adoption-update /guide/adoption-update/ 301\n/guide/cat-id-photos/ /guide/cat-id-photos/index.html 200\n/guide/cat-id-photos /guide/cat-id-photos/ 301\n/guide/two-cats/ /guide/two-cats/index.html 200\n/guide/two-cats /guide/two-cats/ 301\n/guide/family-meals/ /guide/family-meals/index.html 200\n/guide/family-meals /guide/family-meals/ 301\n/guide/cat-documents/ /guide/cat-documents/index.html 200\n/guide/cat-documents /guide/cat-documents/ 301\n/guide/photo-widget/ /guide/photo-widget/index.html 200\n/guide/photo-widget /guide/photo-widget/ 301\n/guide/lost-cat-first-steps/ /guide/lost-cat-first-steps/index.html 200\n/guide/lost-cat-first-steps /guide/lost-cat-first-steps/ 301\n/guide/cat-emergency-kit/ /guide/cat-emergency-kit/index.html 200\n/guide/cat-emergency-kit /guide/cat-emergency-kit/ 301\n/guide/cat-sitter-handover/ /guide/cat-sitter-handover/index.html 200\n/guide/cat-sitter-handover /guide/cat-sitter-handover/ 301\n/guide/cat-weight-record/ /guide/cat-weight-record/index.html 200\n/guide/cat-weight-record /guide/cat-weight-record/ 301\n/press/ /press/index.html 200\n/press /press/ 301\n/en/ /en/index.html 200\n/en /en/ 301\n/en/support/ /en/support/index.html 200\n/en/support /en/support/ 301\n/en/plus/ /en/plus/index.html 200\n/en/plus /en/plus/ 301\n/en/privacy/ /en/privacy/index.html 200\n/en/privacy /en/privacy/ 301\n/en/community/ /en/community/index.html 200\n/en/community /en/community/ 301\n/en/guide/lost-cat-first-steps/ /en/guide/lost-cat-first-steps/index.html 200\n/en/guide/lost-cat-first-steps /en/guide/lost-cat-first-steps/ 301\n/en/guide/cat-emergency-kit/ /en/guide/cat-emergency-kit/index.html 200\n/en/guide/cat-emergency-kit /en/guide/cat-emergency-kit/ 301\n/en/guide/cat-sitter-handover/ /en/guide/cat-sitter-handover/index.html 200\n/en/guide/cat-sitter-handover /en/guide/cat-sitter-handover/ 301\n/en/guide/cat-weight-record/ /en/guide/cat-weight-record/index.html 200\n/en/guide/cat-weight-record /en/guide/cat-weight-record/ 301\n');
  assert.deepEqual(englishPaths, ['/en/','/en/support/','/en/plus/','/en/privacy/','/en/community/','/en/guide/lost-cat-first-steps/','/en/guide/cat-emergency-kit/','/en/guide/cat-sitter-handover/','/en/guide/cat-weight-record/']);
  const headers = await readFile(join(out,'_headers'),'utf8');
  for (const url of ['/join', '/family-join', ...[...policyPaths,...readingPaths,'/press/',...englishPaths].flatMap(path =>
    [path === '/' ? 'https://nekonomado.com/' : path, '/'+policyFile(path)])]) {
    const block = headers.split('\n'+url+'\n')[1].split(/\n(?=\S)/u)[0];
    assert.match(block, /^  Cache-Control: public, max-age=0, must-revalidate, no-transform$/mu);
    assert.doesNotMatch(block, /unsafe-inline|unsafe-eval/u);
  }
  const enCss = await readFile(join(out,'assets/en.css'),'utf8');
  assert.doesNotMatch(enCss, /@import|url\s*\(/iu);
  // The English guides link to the tool each one leads to.
  const toolRoutes = (await readToolWords()).map(tool => tool.route);
  for (const route of englishPaths) {
    const html = await readFile(join(out,policyFile(route)),'utf8');
    assert.match(html, /<html lang="en-US">/u);
    // 12/29: the English home has the same shape as the Japanese one, and its stylesheet.
    assert.ok(html.includes(route === '/en/' ? 'href="/assets/home.css"' : 'href="/assets/en.css"'));
    assert.equal(html.includes('href="/assets/en.css"'), route !== '/en/');
    assert.doesNotMatch(html, /<script|<iframe|<form|US draft|working translation|Neko no Mado/iu);
    for (const url of [route, '/'+policyFile(route)]) {
      const rule = headers.split('\n'+url+'\n')[1].split(/\n(?=\S)/u)[0];
      assert.match(rule, /default-src 'none'.*style-src 'self'/u);
      assert.equal(rule.includes("img-src 'self'"), route === '/en/');
    }
    for (const [, link] of html.matchAll(/href="(\/en\/[^"]*)"/gu)) {
      const [page, id] = link.split('#');
      // The English cat tools are an interactive page, packaged apart from the static English pages.
      assert.ok(englishPaths.includes(page) || page === '/en/tools/' || toolRoutes.includes(page), link);
      if (id) assert.ok((await readFile(join(out,policyFile(page)),'utf8')).includes('id="'+id+'"'));
    }
  }
  const aasa=JSON.parse(await readFile(join(out,'.well-known/apple-app-site-association'),'utf8'));
  assert.deepEqual(aasa.applinks.details,[{appIDs:[applicationIdentifier],components:[{'/':'/join'},{'/':'/family-join'}]}]);
  for (const path of ['join','family-join']) {
    const html=await readFile(join(out,path),'utf8');
    assert.match(html, /<meta name="referrer" content="no-referrer">/u);
    assert.match(html, /App Store で入れる/u);
    assert.match(html, /window.location.hash/u);
    assert.match(html, /class="button primary" href="https:\/\/apps\.apple\.com\/app\/id6801962436"/u);
    // 11/24: no Smart App Banner; its 「開く」 would open the app without the fragment.
    assert.doesNotMatch(html, /apple-itunes-app/u);
    assert.doesNotMatch(html, /<ol\b|招待の鍵は/u);
    assert.match(html, /<a href="\/privacy\/">招待リンクと鍵の扱い<\/a>/u);
    assert.doesNotMatch(html, /<form|<iframe|fetch\(|XMLHttpRequest|sendBeacon|<link/u);
    const source = (await readFile(new URL('../../../docs/' + path + '.html', import.meta.url), 'utf8')).replace(/\r\n/g, '\n');
    const css = (await readFile(new URL('../../../docs/assets/site.css', import.meta.url), 'utf8')).replace(/\r\n/g, '\n');
    assert.equal(html, source.replace('<link rel="stylesheet" href="assets/site.css">', '<style>' + css + '</style>'));
  }
  // 12/28 (お店・団体のまど): a window's page, packed like an invitation page.
  // It is a page with a button, not a universal link: the association above is unchanged.
  assert.deepEqual(windowPaths, ['/w/black-cats']);
  assert.deepEqual(await readdir(join(out,'w')), ['black-cats']);
  for (const path of windowPaths) {
    const html=await readFile(join(out,path.slice(1)),'utf8');
    const source = (await readFile(new URL('../../../docs' + path + '.html', import.meta.url), 'utf8')).replace(/\r\n/g, '\n');
    const css = (await readFile(new URL('../../../docs/assets/site.css', import.meta.url), 'utf8')).replace(/\r\n/g, '\n');
    assert.equal(html, source.replace('<link rel="stylesheet" href="../assets/site.css">', '<style>' + css + '</style>'));
    assert.match(html, /<meta name="referrer" content="no-referrer">/u);
    assert.ok(html.includes('id="open-app" href="nekowidget://public-window?window=' + path.slice(3) + '"'));
    assert.match(html, /class="button primary" href="https:\/\/apps\.apple\.com\/app\/id6801962436"/u);
    assert.deepEqual([...html.matchAll(/<link rel="canonical" href="([^"]+)"/gu)].map(m => m[1]), ['https://nekonomado.com' + path]);
    assert.doesNotMatch(html, /<form|<iframe|fetch\(|XMLHttpRequest|sendBeacon|<link rel="stylesheet"|apple-itunes-app|<svg|ホーム画面|Home Screen/u);
    // 12/28: one picture of what the window delivers, in place of a drawing. Nothing says a widget is needed.
    assert.deepEqual([...html.matchAll(/<img\b[^>]*>/gu)].map(m => m[0].split('"')[1]), ['/w/images/' + path.slice(3) + '.jpg']);
    assert.ok(html.includes('<meta property="og:image" content="https://nekonomado.com/w/images/' + path.slice(3) + '.jpg">'));
    assert.ok(html.includes('<p>こんな1枚が届きます</p>') && html.includes('One like this arrives each day'));
    const block = new RegExp('\\n' + path + "\\n  Cache-Control: public, max-age=0, must-revalidate, no-transform\\n  Content-Type: text/html; charset=utf-8\\n  ! Content-Security-Policy\\n  Content-Security-Policy: default-src 'none'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'; img-src 'self'; script-src 'sha256-[A-Za-z0-9+/=]+'; style-src 'self' 'sha256-[A-Za-z0-9+/=]+' 'sha256-[A-Za-z0-9+/=]+'\\n", 'u');
    assert.match(await readFile(join(out,'_headers'),'utf8'), block);
  }
  const h=await readFile(join(out,'_headers'),'utf8');
  // The deployed rules map orders the path-only root before the wildcard.
  // Host-qualify the root so its restrictive default is removed after it is set.
  assert.match(h, /\nhttps:\/\/nekonomado\.com\/\n/u);
  assert.doesNotMatch(h, /\n\/\n/u);
  const articles = ['/guide/first-week/', '/guide/vet-visit/', '/guide/first-apps/', '/guide/choosing-photos/', '/guide/cat-care-note/', '/guide/adoption-update/', '/guide/cat-id-photos/', '/guide/two-cats/', '/guide/family-meals/', '/guide/cat-documents/', '/guide/photo-widget/', '/guide/lost-cat-first-steps/', '/guide/cat-emergency-kit/', '/guide/cat-sitter-handover/', '/guide/cat-weight-record/'];
  const sitemap = await readFile(join(out, 'sitemap.xml'), 'utf8');
  const robots = await readFile(join(out, 'robots.txt'), 'utf8');
  assert.equal(robots.trim(), 'Sitemap: https://nekonomado.com/sitemap.xml');
  assert.ok(h.includes('/robots.txt\n  Content-Type: text/plain; charset=utf-8\n'));
  const photoStory = await readFile(join(out, 'guide/choosing-photos/index.html'), 'utf8');
  assert.ok(photoStory.includes('href="https://play.nekonomado.com/#shoot"'));
  const urls = [...sitemap.matchAll(/<loc>([^<]+)<\/loc>/gu)].map(m => m[1]);
  const toolPages = await readToolWords();
  assert.deepEqual(urls.sort(), [...policyPaths, ...articles, '/press/', '/tools/', '/en/tools/', ...toolPages.map(tool => tool.route), ...englishPaths].map(p => 'https://nekonomado.com' + p).sort());
  const press = await readFile(join(out, 'press/index.html'), 'utf8');
  assert.ok(press.includes('rel="canonical" href="https://nekonomado.com/press/"'));
  assert.ok((await readFile(join(out, 'index.html'), 'utf8')).includes('href="press/"'));
  assert.ok(press.includes('mailto:support@nekonomado.com'));
  assert.doesNotMatch(press, /<script|<form|<iframe|noindex/iu);
  await access(join(out, 'press/press.css'));
  for (const target of ['/press/', '/press/index.html']) {
    const rules = h.split('\n' + target + '\n')[1].split(/\n(?=\S)/)[0];
    assert.match(rules, /default-src 'none'.*img-src 'self'/);
  }
  const home = await readFile(join(out, 'index.html'), 'utf8');
  await access(join(out, 'assets/home.css'));
  assert.match(home, /href="assets\/home\.css"/);
  assert.ok(home.includes('href="#tools"'));
  assert.match(home, /<details class="box tl" id="tools">[\s\S]*?href="report\/"/u);
  assert.doesNotMatch(home, /<script|<iframe|<form|noindex/iu);
  for (const target of ['https://nekonomado.com/', '/index.html']) {
    const rules = h.split('\n' + target + '\n')[1].split(/\n(?=\S)/)[0];
    assert.match(rules, /default-src 'none'.*img-src 'self'/);
  }
  await access(join(out, 'assets/reading.css'));
  for (const article of articles) {
    assert.ok(home.includes('href="' + article.slice(1) + '"'));
    const html = await readFile(join(out, policyFile(article)), 'utf8');
    assert.ok(html.includes('rel="canonical" href="https://nekonomado.com' + article + '"'));
    assert.ok(html.includes('../../assets/reading.css'));
    const examples = [...html.matchAll(/<img src="(\/press\/images\/[^"]+)"/gu)].map(m => m[1]);
    assert.deepEqual(examples, article === '/guide/first-apps/' ? [
      '/press/images/nekonomado-photos.jpg', '/press/images/nekonomado-family.jpg',
    ] : []);
    assert.doesNotMatch(html, /<script|<form|<iframe|noindex/iu);
    for (const target of [article, '/' + policyFile(article)]) {
      const rules = h.split('\n' + target + '\n')[1].split(/\n(?=\S)/)[0];
      assert.match(rules, /default-src 'none'.*img-src 'self'/);
    }
  }
  assert.match(h, /Content-Type: application\/xml/u);
  assert.match(h, /Content-Type: application\/json/u);
  assert.match(h, /default-src 'none'/u);
  assert.match(h, /script-src 'sha256-/u);
  assert.match(h, /style-src 'self' 'sha256-/u);
  await assert.rejects(preparePublicDocuments(out), {code:'EEXIST'});
});

test('packages exactly the landing page resources, and requires its private exports', async t => {
  const parent = await mkdtemp(join(tmpdir(), 'neko-lp-'));
  t.after(() => rm(parent, {recursive: true, force: true}));
  const out = join(parent, 'assets');
  const store = join(parent, 'store');
  const source = new URL('../../../docs/app/', import.meta.url);
  const html = (await readFile(new URL('index.html', source), 'utf8')).replace(/\r\n/g, '\n');
  const styles = [...html.matchAll(/<link rel="stylesheet" href="([^"]+)"/g)].map(m => m[1]);
  const css = await Promise.all(styles.map(file => readFile(new URL(file, source), 'utf8')));
  const references = new Set([
    ...styles,
    ...[...html.matchAll(/(?:src|href)="(images\/[^"]+)"/g)].map(m => m[1]),
    ...css.flatMap(text => [...text.matchAll(/url\("\.\.\/(images\/[^"]+)"\)/g)].map(m => m[1])),
  ]);
  const og = html.match(/property="og:image" content="https:\/\/nekonomado\.com\/app\/(images\/[^"]+)"/);
  assert.ok(og);
  references.add(og[1]);
  assert.match(html, /name="robots" content="noindex, nofollow"/);
  assert.doesNotMatch(html, /http-equiv=["']refresh|<form\b|<iframe\b|location\s*[.=(]|fetch\(|sendBeacon|<script\s+src=/i);
  assert.ok(Buffer.byteLength(html) <= 256 * 1024);
  // CI uses labelled bytes. Real photos stay outside the repository.
  for (const file of references) {
    if (!file.startsWith('images/store/')) continue;
    const dest = join(store, file.slice('images/store/'.length));
    await mkdir(dirname(dest), {recursive: true});
    await writeFile(dest, file);
  }
  // The top page has drawings of its own (a phone body, icons, Nowa). They come from the same directory.
  const top = await readFile(new URL('../../../docs/index.html', import.meta.url), 'utf8');
  for (const [, file] of top.matchAll(/src="\/app\/(images\/store\/[^"]+)"/g)) {
    const dest = join(store, file.slice('images/store/'.length));
    await mkdir(dirname(dest), {recursive: true});
    await writeFile(dest, file);
  }
  await writeFile(join(store, 'unused.webp'), 'private');
  const pressNames = ['nekonomado-family.jpg', 'nekonomado-icon.png', 'nekonomado-photos.jpg', 'nekonomado-widget.jpg'];
  await mkdir(join(store, 'press'));
  await writeFile(join(store, 'press', 'unused.jpg'), 'private');
  await assert.rejects(prepareInvitationAssets(out, store), {code: 'ENOENT'});
  await assert.rejects(access(out), {code: 'ENOENT'});
  for (const name of pressNames) await writeFile(join(store, 'press', name), name);
  // 12/28: the window's picture comes from the same place, and must be a plain JPEG.
  await assert.rejects(prepareInvitationAssets(out, store), {code: 'ENOENT'});
  await mkdir(join(store, 'windows'));
  const picture = Buffer.concat([Buffer.from([0xff, 0xd8, 0xff, 0xdb]), Buffer.from('window picture')]);
  await writeFile(join(store, 'windows', 'black-cats.jpg'), picture);
  await writeFile(join(store, 'windows', 'unused.jpg'), 'private');
  const play = join(store, 'play-white');
  await mkdir(play);
  const fixture = Buffer.from('RIFF....WEBPtest');
  for (let i = 1; i <= 10; ++i) {
    for (const kind of ['cat','fur']) await writeFile(join(play, kind + i + '.webp'), fixture);
  }
  await writeFile(join(play, 'unused.webp'), 'private');
  await writeFile(join(play, 'fur1.webp'), Buffer.from('RIFF....WEBPEXIF'));
  await assert.rejects(prepareInvitationAssets(out,store), /Invalid quiz export/);
  await assert.rejects(access(out), {code: 'ENOENT'});
  await writeFile(join(play, 'fur1.webp'), fixture);
  await writeFile(join(store, 'windows', 'black-cats.jpg'), Buffer.concat([picture, Buffer.from('Exif')]));
  await assert.rejects(prepareInvitationAssets(out, store), /Invalid window picture/);
  await assert.rejects(access(out), {code: 'ENOENT'});
  await writeFile(join(store, 'windows', 'black-cats.jpg'), picture);
  await prepareInvitationAssets(out, store);
  assert.deepEqual(await readdir(join(out, 'w/images')), ['black-cats.jpg']);
  assert.deepEqual(await readFile(join(out, 'w/images/black-cats.jpg')), picture);
  const routes = await readFile(join(out, '_redirects'), 'utf8');
  const rules = await readFile(join(out, '_headers'), 'utf8');
  const {createHash} = await import('node:crypto');
  for (const route of ['/play/','/play/white/']) {
    const file = policyFile(route);
    const page = await readFile(join(out, file), 'utf8');
    assert.ok(page.includes('href="https://nekonomado.com' + route + '"'));
    assert.ok(routes.includes(route+' /'+file+' 200\n'+route.slice(0,-1)+' '+route+' 301\n'));
    assert.doesNotMatch(page, /<form\b|<iframe\b|fetch\(|sendBeacon|localStorage|下書き|openai|private|photos\/(?:cat|fur)\d|<script\s/i);
    for (const url of [route, '/'+file]) {
      const headers = rules.split('\n'+url+'\n')[1].split(/\n(?=\S)/)[0];
      assert.match(headers, /default-src 'none'.*frame-ancestors 'none'/);
      assert.doesNotMatch(headers, /unsafe-inline|unsafe-eval/);
      for (const [, ,body] of page.matchAll(/<(script|style)>([\s\S]*?)<\/\1>/g)) {
        assert.ok(headers.includes('sha256-'+createHash('sha256').update(body).digest('base64')));
      }
    }
    if (route === '/play/white/') assert.equal(page.split(fixture.toString('base64')).length-1, 20);
    else assert.ok(page.includes('href="/play/white/"'));
  }
  assert.deepEqual((await readdir(join(out, 'play/white'))), ['index.html']);

  const tools = await readFile(join(out, 'tools/index.html'), 'utf8');
  assert.deepEqual((await readdir(join(out, 'tools'))).sort(), ['cat-profile', 'cat-sitter-instructions', 'emergency-packing-list', 'index.html', 'lost-cat-poster', 'vet-visit-notes']);
  assert.ok(routes.includes('/tools/ /tools/index.html 200\n/tools /tools/ 301\n'));
  assert.equal((tools.match(/type="file"/g) || []).length, 1);
  assert.doesNotMatch(tools, /<form\b|<iframe\b|<script\s|fetch\(|localStorage|sessionStorage|indexedDB|sendBeacon|document\.cookie/iu);
  // 12/28: Cloudflare accepts at most 100 header rules, and the site had reached 100.
  // The tool pages of one language share one policy, so each directory takes one rule.
  assert.ok(rules.split('\n').filter(line => /^\S/u.test(line)).length <= 100);
  assert.doesNotMatch(rules, /^\/(?:en\/)?tools\/(?!\*$).*$/mu);
  assert.deepEqual((await readdir(join(out, 'en/tools'))).sort(), (await readdir(join(out, 'tools'))).sort());
  for (const url of ['/tools/*']) {
    const block = rules.split('\n'+url+'\n')[1].split(/\n(?=\S)/)[0];
    assert.match(block, /connect-src 'none'; img-src data: blob:/);
    assert.doesNotMatch(block, /unsafe-inline|unsafe-eval/);
    for (const tag of ['style','script']) {
      const body = tools.split('<'+tag+'>')[1].split('</'+tag+'>')[0];
      assert.ok(block.includes(tag+"-src 'sha256-"+createHash('sha256').update(body).digest('base64')+"'"));
    }
  }
  // 12/25: the tools go out first without the hand-off to the app.
  assert.doesNotMatch(tools, /noindex|keepRecord|web-record|nekomado\b|\/\* RECORD_/u);
  assert.ok(tools.includes('<link rel="canonical" href="https://nekonomado.com/tools/">'));
  assert.ok(tools.includes('href="https://apps.apple.com/jp/app/apple-store/id6801962436?pt=129316169&amp;ct=web_tools&amp;mt=8"'));
  for (const name of ['迷子ポスター', '通院メモ', 'お留守番メモ', '防災持ち物リスト', 'プロフィールカード', '猫の連絡帳']) {
    assert.ok(tools.split('<script>')[0].includes('<b>' + name + '</b>'));
  }
  new Function(tools.split('<script>')[1].split('</script>')[0]);
  // 12/26: one language per address. The English page shares the Japanese page's styles and script.
  const toolsEn = await readFile(join(out, 'en/tools/index.html'), 'utf8');
  assert.ok(routes.includes('/en/tools/ /en/tools/index.html 200\n/en/tools /en/tools/ 301\n'));
  assert.match(tools, /^<!doctype html>\n<html lang="ja">/u);
  assert.match(toolsEn, /^<!doctype html>\n<html lang="en">/u);
  assert.ok(toolsEn.includes('<link rel="canonical" href="https://nekonomado.com/en/tools/">'));
  for (const page of [tools, toolsEn]) {
    assert.ok(page.includes('<link rel="alternate" hreflang="ja" href="https://nekonomado.com/tools/">'));
    assert.ok(page.includes('<link rel="alternate" hreflang="en" href="https://nekonomado.com/en/tools/">'));
    assert.doesNotMatch(page, /navigator\.language|noindex|\/\* TOOLS_/u);
  }
  for (const tag of ['style', 'script']) {
    assert.equal(toolsEn.split('<' + tag + '>')[1].split('</' + tag + '>')[0], tools.split('<' + tag + '>')[1].split('</' + tag + '>')[0]);
  }
  const ids = page => [...page.split('<body>')[1].split('<script>')[0].matchAll(/ id="([^"]+)"/gu)].map(m => m[1]).sort();
  assert.deepEqual(ids(toolsEn), ids(tools));
  const enWords = toolsEn.split('<body>')[1].split('<script>')[0].replace('日本語', '');
  assert.doesNotMatch(enWords, /[\u3040-\u30ff\u4e00-\u9fff]|apps\.apple\.com\/jp\//u);
  // The U.S. release: the English page links to the store without a country, with its own campaign name.
  assert.ok(toolsEn.includes('href="https://apps.apple.com/app/apple-store/id6801962436?pt=129316169&amp;ct=web_tools_en&amp;mt=8"'));
  assert.equal((toolsEn.match(/type="file"/g) || []).length, 1);
  for (const url of ['/en/tools/*']) {
    const block = rules.split('\n'+url+'\n')[1].split(/\n(?=\S)/)[0];
    assert.match(block, /connect-src 'none'; img-src data: blob:/);
  }
  // 12/26: one address per tool. Each is its language's list page with its own head and opening lines.
  const toolPages = await readToolWords();
  assert.deepEqual(toolPages.map(tool => tool.route), ['lost-cat-poster', 'vet-visit-notes', 'cat-sitter-instructions', 'emergency-packing-list', 'cat-profile']
    .flatMap(slug => ['/tools/' + slug + '/', '/en/tools/' + slug + '/']));
  const inner = (page, tag) => page.split('<' + tag + '>')[1].split('</' + tag + '>')[0];
  const escaped = value => value.replace(/&/g, '&amp;').replace(/"/g, '&quot;');
  for (const {route, kind, lang, slug, words} of toolPages) {
    const list = lang === 'en' ? toolsEn : tools;
    const page = await readFile(join(out, policyFile(route)), 'utf8');
    assert.deepEqual(await readdir(join(out, route.slice(1))), ['index.html']);
    assert.ok(routes.includes(route + ' ' + route + 'index.html 200\n' + route.slice(0, -1) + ' ' + route + ' 301\n'));
    assert.ok(page.startsWith('<!doctype html>\n<html lang="' + lang + '" data-tool="' + kind + '">\n'));
    assert.deepEqual([...page.matchAll(/<link rel="(canonical|alternate)"(?: hreflang="([^"]+)")? href="([^"]+)">/gu)].map(m => m.slice(1)), [
      ['canonical', undefined, 'https://nekonomado.com' + route],
      ['alternate', 'ja', 'https://nekonomado.com/tools/' + slug + '/'],
      ['alternate', 'en', 'https://nekonomado.com/en/tools/' + slug + '/'],
      ['alternate', 'x-default', 'https://nekonomado.com/en/tools/' + slug + '/'],
    ]);
    assert.ok(page.includes('<title>' + escaped(words.title) + '</title>'));
    assert.ok(page.includes('<meta name="description" content="' + escaped(words.description) + '">'));
    assert.ok(page.includes('<section id="hub" hidden>'));
    assert.ok(page.includes('<section id="entry"><h1 id="subject">' + escaped(words.heading) + '</h1><p id="lead">' + escaped(words.lead) + '</p><small id="caption"></small>'));
    assert.doesNotMatch(page, /noindex|navigator\.language|\/\* TOOLS_/u);
    assert.equal((page.match(/type="file"/g) || []).length, 1);
    // The same styles and script as the list page, so the tools cannot drift apart.
    for (const tag of ['style', 'script']) assert.equal(inner(page, tag), inner(list, tag));
    assert.ok(inner(page, 'script').includes(kind + ":'" + slug + "'"));
    // The list page links to this address, before and after the script runs.
    assert.ok(list.split('<script>')[0].includes('<a href="' + route + '"><div><b>'));
    if (lang === 'en') assert.doesNotMatch(page.split('<body>')[1].split('<script>')[0].replace('日本語', ''), /[\u3040-\u30ff\u4e00-\u9fff]/u);
    for (const url of [lang === 'en' ? '/en/tools/*' : '/tools/*']) {
      const block = rules.split('\n' + url + '\n')[1].split(/\n(?=\S)/)[0];
      assert.match(block, /Cache-Control: public, max-age=0, must-revalidate, no-transform/);
      assert.match(block, /connect-src 'none'; img-src data: blob:/);
      for (const tag of ['style', 'script']) {
        assert.ok(block.includes(tag + "-src 'sha256-" + createHash('sha256').update(inner(page, tag)).digest('base64') + "'"));
      }
    }
  }
  assert.doesNotMatch(tools + toolsEn, /href="#(?:lost|vet|care|kit|profile)"/u);
  const report = await readFile(join(out, 'report/index.html'), 'utf8');
  assert.deepEqual(await readdir(join(out, 'report')), ['index.html']);
  assert.ok(routes.includes('/report/ /report/index.html 200\n/report /report/ 301\n'));
  assert.ok(report.includes('href="https://nekonomado.com/report/"'));
  assert.ok(report.includes('name="robots" content="noindex"'));
  for (const label of ['ねこのまど', '猫の連絡帳']) {
    assert.ok(report.includes('href="/" target="_blank" rel="noopener noreferrer" aria-label="' + label));
  }
  assert.ok(report.includes('href="https://apps.apple.com/jp/app/id6801962436"'));
  assert.ok(report.includes('navigator.share(data)'));
  assert.ok(report.includes('navigator.clipboard.writeText('));
  assert.equal((report.match(/type="file"/g) || []).length, 1);
  assert.doesNotMatch(report, /<form\b|<iframe\b|<script\s|fetch\(|localStorage|indexedDB|sendBeacon|document\.cookie|@.*\.com/iu);
  assert.doesNotMatch(report, /id="keep"|sessionStorage\s*(?:\.setItem|\[)/);
  assert.ok(report.includes('sessionStorage.getItem(DRAFT_KEY)'));
  assert.ok(report.includes('aria-controls="photoView"'));
  assert.doesNotMatch(report, /動物病院|受診してください|返信を待たず/);
  assert.doesNotMatch(report.match(/<button id="pick"[\s\S]*?<\/button>/)[0], /<img/);
  assert.ok(report.includes('sessionStorage.removeItem(DRAFT_KEY)'));
  assert.equal((report.match(/data:image\/\w+;base64,[a-zA-Z0-9+/=]+/g) || []).length, 3);
  assert.ok(report.includes('data:image/png;base64,' + Buffer.from('images/store/nowa_peek_wink.png').toString('base64')));
  assert.doesNotMatch(report, /ひとことでも、写真だけでも/);
  assert.ok(report.includes('data:image/webp;base64,' + Buffer.from('images/store/IMG_7855.webp').toString('base64')));
  assert.ok(report.includes('data:image/png;base64,' + (await readFile(new URL('images/app-icon-180.png', source))).toString('base64')));
  for (const url of ['/report/', '/report/index.html']) {
    const block = rules.split('\n'+url+'\n')[1].split(/\n(?=\S)/)[0];
    assert.match(block, /default-src 'none'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'; connect-src 'none'; img-src data: blob:;/);
    assert.doesNotMatch(block,/unsafe-inline|unsafe-eval/);
    for (const tag of ['style','script']) {
      const content = report.split('<'+tag+'>')[1].split('</'+tag+'>')[0];
      assert.ok(block.includes(tag+"-src 'sha256-"+createHash('sha256').update(content).digest('base64')+"'"));
    }
  }

  assert.deepEqual((await readdir(join(out, 'press/images'))).sort(), pressNames);
  const press = await readFile(join(out, 'press/index.html'), 'utf8');
  const downloads = [...press.matchAll(/<a download href="images\/([^"]+)"/g)].map(match => match[1]);
  assert.deepEqual(downloads.sort(), pressNames);
  for (const name of pressNames) {
    assert.equal(await readFile(join(out, 'press/images', name), 'utf8'), name);
    assert.ok(press.includes('<img src="images/' + name + '"'));
  }
  assert.equal(await readFile(join(out, 'app/index.html'), 'utf8'), html);
  for (const file of references) {
    const expected = file.startsWith('images/store/') ? Buffer.from(file) : await readFile(new URL(file, source));
    assert.deepEqual(await readFile(join(out, 'app', file)), expected);
  }
  await assert.rejects(access(join(out, 'app/images/store/unused.webp')), {code: 'ENOENT'});
  assert.match(await readFile(join(out, '_redirects'), 'utf8'), /^\/app\/ \/app\/index\.html 200$/m);
  const headers = await readFile(join(out, '_headers'), 'utf8');
  for (const path of ['/app/', '/app/index.html']) {
    const section = headers.split('\n' + path + '\n')[1].split(/\n(?=\S)/)[0];
    assert.match(section, /Cache-Control: public, max-age=0, must-revalidate, no-transform/);
  }
  await rm(join(store, 'og.png'));
  const incomplete = join(parent, 'incomplete');
  await assert.rejects(prepareInvitationAssets(incomplete, store), {code: 'ENOENT'});
  await assert.rejects(access(incomplete), {code: 'ENOENT'});
});

test('the generated pages pass the production policy checker before publication', async t => {
  const {checkPublicPolicySite} = await import('../scripts/public-policy-site-check-lib.mjs');
  const parent = await mkdtemp(join(tmpdir(), 'neko-policy-'));
  t.after(() => rm(parent, {recursive: true, force: true}));
  const out = join(parent, 'assets');
  await preparePublicDocuments(out);
  const headers = await readFile(join(out, '_headers'), 'utf8');
  const check = (mutatePrivacy = html => html) => checkPublicPolicySite({
    profile: 'public-1.0', siteBase: 'https://nekonomado.com/', expectedRevision: '2026-11-09',
    lookupImpl: async () => [{address:'8.8.8.8',family:4}],
    fetchImpl: async url => {
      const path = new URL(url).pathname;
      assert.ok(policyPaths.includes(path));
      const prefix = path === '/' ? 'https://nekonomado.com/' : path;
      const section = headers.split('\n' + prefix + '\n')[1]?.split(/\n(?=\S)/u)[0];
      const csp = section?.match(/  Content-Security-Policy: (.+)/u)?.[1];
      assert.ok(csp, 'no generated CSP for ' + path);
      const html = await readFile(join(out, policyFile(path)), 'utf8');
      return new Response(path === '/privacy/' ? mutatePrivacy(html) : html,
        {headers: {'Content-Type':'text/html; charset=utf-8','Content-Security-Policy':csp}});
    },
  });
  const result = await check();
  assert.equal(result.pages.length, policyPaths.length);
  for (const path of ['/en/', '/en/support/', '/en/privacy/fake/', '/en/privacy/?unexpected=1']) {
    await assert.rejects(check(html => html.replace('/en/privacy/', path)),
      /unresolved internal policy link|outside the policy site/u);
  }
  for (const phrase of [
    '言語とタイムゾーンの使い方', 'この上限の管理にiPhoneのタイムゾーンを送りません',
    '通知は日本語で届く場合があります', '言語を選んでも配信は始まりません',
    '受領確認から7日後と送信から30日後のうち、早い方まで', '中継用のコピーは削除対象',
    '購入の自動計測を有効にしています', '他のビジネスからのアクティビティ',
    'Metaへの送信を止める設定はありません',
    '1.0.11以降を新しく入れた場合、「利用統計を送る」は最初からオンです',
    '「送る」を選ぶまで集計も送信もしません',
    '未送信の統計を削除します',
    'Metaの広告計測用SDKを組み込んでいません',
    '1.0.6にはこの統計を止める設定はありません',
  ]) {
    await assert.rejects(check(html => html.replace(phrase, '')), /privacy is missing required policy content/u);
  }
  // The new explanation must not coexist with an older, contradictory paragraph.
  for (const legacy of ['作成や記入、代表写真の登録時にタイムゾーンを送ります', '最長で約37日']) {
    await assert.rejects(check(html => html.replace('</main>', '<p>' + legacy + '</p></main>')),
      /privacy contains forbidden policy content/u);
  }
  await assert.rejects(check(html => html.replace('2026年12月31日', '2026年12月21日')),
    /privacy is missing the visible policy revision/u);
});

test('Japanese and English invitations keep the same destination and private fragment', async () => {
  const {runInNewContext} = await import('node:vm');
  for (const path of ['join','family-join']) {
    const html = await readFile(new URL('../../../docs/'+path+'.html',import.meta.url),'utf8');
    const script = html.match(/<script>([\s\S]+?)<\/script>/u)[1];
    for (const language of ['ja-JP','en-JP','ja-US','en-US']) {
      for (const userAgent of ['iPhone', 'iPhone Instagram', 'Android', 'Desktop']) {
        const nodes = new Map();
        const node = key => {
          if (!nodes.has(key)) nodes.set(key, {setAttribute() {}});
          return nodes.get(key);
        };
        const store = html.match(/class="button primary" href="([^"]+)"/u)[1];
        node('#steps .primary').href = store;
        const hash = '#synthetic-invite%2Bkey';
        const document = {documentElement:{lang:'ja'},querySelector:node,getElementById:id=>node('#'+id)};
        runInNewContext(script, {document, navigator:{language,userAgent}, window:{location:{hash}}}, {timeout:1000});
        assert.equal(document.documentElement.lang, language.slice(0,2));
        assert.equal(node('#open-app').href, 'nekowidget://' + path + hash);
        assert.equal(node('#steps').hidden === true, !userAgent.startsWith('iPhone'));
        assert.equal(node('#in-app-note').hidden === false, userAgent.includes('Instagram'));
        assert.equal(node('#steps .primary').href, 'https://apps.apple.com/app/id6801962436');
        assert.equal(node('#steps .primary').href.includes(hash), false);
        if (language.startsWith('en')) {
          assert.equal(node('#steps .primary').textContent, 'Get it on the App Store');
          assert.match(node('#steps .primary + p').textContent, /^Available in the United States and Japan\./u);
          assert.match(node('#steps .primary + p').textContent, /original message/u);
          assert.equal(node('main a[href="/privacy/"]').href, '/en/privacy/#'+(path==='join'?'invites':'notebook'));
        }
        assert.equal([...nodes.values()].some(el => el.textContent?.includes(hash)), false);
      }
    }
  }
});
