import { mkdir, writeFile } from 'node:fs/promises';
import { join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { invitationPaths, policyPaths, policyFile } from './invitation-assets.mjs';

export const officialSite = 'https://nekonomado.com';
export const githubSite = 'https://soso-so-27.github.io/neko-widget';
export const redirectPaths = [...policyPaths, ...invitationPaths];

export function redirectPage(path) {
  if (!redirectPaths.includes(path)) throw Error('Unreviewed public path');
  const destination = officialSite + path;
  return `<!doctype html>
<html lang="ja">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="referrer" content="no-referrer">
<meta name="robots" content="noindex, follow">
<link rel="canonical" href="${destination}">
<meta http-equiv="refresh" content="0; url=${destination}">
<title>ねこのまど 公式サイトへ移動します</title>
</head>
<body>
<p>公式サイトへ移動します。</p>
<p><a id="destination" href="${destination}">公式サイトを開く</a></p>
<script>
const destination = ${JSON.stringify(destination)} + window.location.search + window.location.hash;
document.getElementById('destination').href = destination;
window.location.replace(destination);
</script>
</body>
</html>
`;
}

// This output is only for github.io. Never replace the shared docs source or
// feed these redirect pages into the official site's invitation asset package.
export async function prepareGithubPages(output) {
  await mkdir(output); // Refuse existing output, including the source directory.
  await writeFile(join(output, '.nojekyll'), '');
  for (const path of redirectPaths) {
    const files = invitationPaths.includes(path)
      ? [path.slice(1) + '.html', path.slice(1) + '/index.html']
      : [policyFile(path)];
    for (const file of files) {
      await mkdir(join(output, file, '..'), { recursive: true });
      await writeFile(join(output, file), redirectPage(path));
    }
  }
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  if (process.argv.length !== 3) throw Error('Usage: node github-pages-assets.mjs NEW_OUTPUT_DIRECTORY');
  await prepareGithubPages(resolve(process.argv[2]));
  console.log('Prepared GitHub Pages redirects; official docs are unchanged.');
}
