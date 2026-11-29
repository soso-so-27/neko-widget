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
  ]) assert.throws(() => verifyGithubRedirect(mutation, '/join'));
  assert.throws(() => redirectPage('//other.example/'));
});
