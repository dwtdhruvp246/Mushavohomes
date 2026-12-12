const { createHash } = require('node:crypto');
const fs = require('node:fs');
const path = require('node:path');
const publicFiles = require('./public-files.json');

const pages = publicFiles.filter(file => file.endsWith('.html'));
const freshRoutes = ['/', '/version.json', '/sw.js', ...pages.flatMap(page =>
  ['/' + page, '/' + path.basename(page, '.html')])];
const cacheRules = freshRoutes.map(route => route + '\n  Cache-Control: no-store\n').join('\n');

// Build and inspection use the same transformation on the tracked inputs.
// Reuse cached assets across releases only while their contents are identical.
function pageRenderer(root, version) {
  const read = file => fs.readFileSync(path.join(root, file));
  const hashes = new Map();
  for (const file of publicFiles.filter(file => /\.(js|css)$/.test(file) && file !== 'sw.js')) {
    hashes.set(file, createHash('sha256').update(read(file)).digest('hex').slice(0, 16));
  }
  return function render(page, source) {
    if (!source.includes('</head>') || source.includes('<meta name="mushavo-build"')) {
      throw new Error('Expected an unstamped page with a head in ' + page);
    }
    // The cached offline page must be able to check on reconnection without
    // fetching or caching any additional scripts, styles or account data.
    const runtime = page === 'offline.html'
      ? `<style>${read('update-notice.css')}</style>\n  <script>${read('update-notice.js')}</script>`
      : '<link rel="stylesheet" href="/update-notice.css">\n  <script defer src="/update-notice.js"></script>';
    const markup = source.replace('</head>', () =>
      `  <meta name="mushavo-build" content="${version}">\n  ${runtime}\n</head>`);
    return markup.replace(/\b(?:src|href)="\/?([\w./-]+\.(?:js|css))"/g, (attribute, file) => {
      if (!hashes.has(file)) throw new Error('Unknown asset on ' + page + ': ' + file);
      return attribute.slice(0, -1) + '?v=' + hashes.get(file) + '"';
    });
  };
}

module.exports = { pages, cacheRules, pageRenderer };
