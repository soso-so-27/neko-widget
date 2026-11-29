import { runInNewContext } from 'node:vm';
import { officialSite, githubSite, redirectPaths } from './github-pages-assets.mjs';

export const iphoneUserAgent = 'Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1';

// Validate both the no-JavaScript destination and the executed fragment handoff.
// Invitation keys must stay in the fragment and must not become query parameters.
export function verifyGithubRedirect(html, path) {
  if (!redirectPaths.includes(path)) throw Error('Unreviewed redirect path');
  const destination = officialSite + path;
  const required = [
    '<meta name="robots" content="noindex, follow">',
    '<meta name="referrer" content="no-referrer">',
    '<link rel="canonical" href="' + destination + '">',
    '<meta http-equiv="refresh" content="0; url=' + destination + '">',
    '<a id="destination" href="' + destination + '">',
  ];
  if (!required.every(value => html.includes(value))) throw Error('Wrong redirect metadata: ' + path);
  if (html.includes(githubSite) || /<script[^>]+src|<form|<iframe|<img/iu.test(html)) throw Error('Unexpected redirect content: ' + path);
  const scripts = [...html.matchAll(/<script>([\s\S]*?)<\/script>/gu)];
  if (scripts.length !== 1) throw Error('Expected one fragment handoff: ' + path);
  const link = {};
  let actual;
  runInNewContext(scripts[0][1], {
    window: { location: { search: '?source=redirect-check', hash: '#synthetic-invitation', replace: value => { actual = value; } } },
    document: { getElementById: id => { if (id !== 'destination') throw Error('Unexpected element'); return link; } },
  }, { timeout: 1000 });
  if (actual !== destination + '?source=redirect-check#synthetic-invitation' || link.href !== actual) throw Error('Invitation fragment lost: ' + path);
  return destination;
}

export async function checkGithubPagesRedirects() {
  for (const path of redirectPaths) {
    const response = await fetch(githubSite + path, { headers: { 'User-Agent': iphoneUserAgent }, signal: AbortSignal.timeout(15000) });
    const final = new URL(response.url);
    if (response.status !== 200 || final.origin !== new URL(githubSite).origin || !final.pathname.startsWith('/neko-widget/')) throw Error('GitHub Pages route unavailable: ' + path);
    const destination = verifyGithubRedirect(await response.text(), path);
    const official = await fetch(destination, { redirect: 'manual', headers: { 'User-Agent': iphoneUserAgent }, signal: AbortSignal.timeout(15000) });
    if (official.status !== 200 || official.headers.has('refresh') || /http-equiv\s*=\s*["']refresh/iu.test(await official.text())) throw Error('Official target unavailable or self-redirecting: ' + path);
    console.log('REDIRECT iPhone', path, '->', destination);
  }
}
