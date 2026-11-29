import { test } from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, readFile, rm, readdir } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { prepareGithubPages, redirectPaths, redirectPage } from '../scripts/github-pages-assets.mjs';
import { verifyGithubRedirect } from '../scripts/github-pages-redirect-check.mjs';
import { policyFile, invitationPaths } from '../scripts/invitation-assets.mjs';

test('separate Pages artifact covers all public app routes without copying source assets', async () => {
  const parent = await mkdtemp(join(tmpdir(), 'neko-pages-'));
  try {
    const output = join(parent, 'site');
    await prepareGithubPages(output);
    assert.deepEqual(redirectPaths, ['/', '/privacy/', '/support/', '/community/', '/guide/', '/tokushoho/', '/join', '/family-join']);
    for (const path of redirectPaths) {
      const file = invitationPaths.includes(path) ? path.slice(1) + '.html' : policyFile(path);
      verifyGithubRedirect(await readFile(join(output, file), 'utf8'), path);
      if (invitationPaths.includes(path)) verifyGithubRedirect(await readFile(join(output, path.slice(1), 'index.html'), 'utf8'), path);
    }
    assert.deepEqual((await readdir(output)).sort(), ['.nojekyll', 'community', 'family-join', 'family-join.html', 'guide', 'index.html', 'join', 'join.html', 'privacy', 'support', 'tokushoho']);
    await assert.rejects(prepareGithubPages(output), { code: 'EEXIST' });
  } finally { await rm(parent, { recursive: true, force: true }); }
});

test('rejects wrong destinations, self redirects and lost invitation fragments', () => {
  const html = redirectPage('/join');
  for (const mutation of [
    html.replaceAll('https://nekonomado.com/join', 'https://soso-so-27.github.io/neko-widget/join'),
    html.replace(' + window.location.hash', ''),
    html.replace('noindex, follow', 'index, follow'),
    html.replace('url=https://nekonomado.com/join', 'url=https://nekonomado.com/support/'),
    html.replace('--bg: #f7f5f1', '--bg: #ffffff'),
    html.replace('--bg: #151617', '--bg: #000000'),
    html.replace('1.5s forwards', '0s forwards'),
    html.replace('visibility: hidden', 'visibility: visible'),
    html.replace('visibility: visible', 'visibility: hidden'),
    html.replace('<body>', '<body><p>公式サイトへ移動します。</p>'),
    html.replace('</head>', '<link rel="stylesheet" href="https://fonts.example/style.css"></head>'),
  ]) assert.throws(() => verifyGithubRedirect(mutation, '/join'));
  assert.throws(() => redirectPage('//other.example/'));
});

test('quiet redirect uses the official light/dark palette and device fonts', async () => {
  const official = await readFile(new URL('../../../docs/assets/site.css', import.meta.url), 'utf8');
  const html = redirectPage('/');
  const palette = css => [...css.matchAll(/--(bg|text|accent):\s*(#[\da-f]+);/gu)].map(match => match[0]);
  assert.deepEqual(palette(html), palette(official));
  assert.equal(html.match(/font-family:([^;]+);/u)[1], official.match(/font-family:([^;]+);/u)[1]);
});
