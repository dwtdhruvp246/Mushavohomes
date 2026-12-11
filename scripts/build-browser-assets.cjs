const fs = require('node:fs');
const path = require('node:path');
const { execFileSync } = require('node:child_process');

const root = path.resolve(__dirname, '..');
const packages = path.join(root, 'node_modules');
const assets = path.join(root, 'assets');
const fonts = path.join(assets, 'fonts');
const lock = require('../package-lock.json');
fs.mkdirSync(fonts, { recursive: true });

const scripts = {
  'alpine.js': 'alpinejs/dist/cdn.min.js',
  'supabase.js': '@supabase/supabase-js/dist/umd/supabase.js',
  'jspdf.js': 'jspdf/dist/jspdf.umd.min.js',
  'qrcode.js': 'qrcode-generator/dist/qrcode.js'
};
for (const [target, source] of Object.entries(scripts)) {
  fs.copyFileSync(path.join(packages, source), path.join(assets, target));
}

const inter = path.join(packages, '@fontsource-variable', 'inter');
const fontCss = fs.readFileSync(path.join(inter, 'wght.css'), 'utf8');
for (const match of fontCss.matchAll(/url\(\.\/files\/([\w-]+\.woff2)\)/g)) {
  fs.copyFileSync(path.join(inter, 'files', match[1]), path.join(fonts, match[1]));
}
fs.writeFileSync(path.join(fonts, 'inter.css'), fontCss.replaceAll('./files/', './').replaceAll('Inter Variable', 'Inter'));

execFileSync(process.execPath, [
  require.resolve('tailwindcss/lib/cli.js'), '--config', 'tailwind.config.cjs',
  '--minify', '--output', 'assets/site.css'
], { cwd: root, stdio: 'inherit' });

// These two npm tarballs omit their full license. Keep each upstream text with the version it covers.
const upstreamLicenses = {
  'alpinejs@3.17.6': 'alpine-3.17.6.txt',
  'qrcode-generator@2.0.4': 'qrcode-generator-2.0.4.txt'
};
const notices = [
  'Mushavo Homes | Third-party notices',
  'This distribution includes Alpine.js, Supabase JS, jsPDF, QR Code Generator, the Inter font and styles generated with Tailwind CSS. Package notices for these tools and their browser dependencies follow. The JavaScript distributions also retain their embedded notices.'
];
for (const [key, entry] of Object.entries(lock.packages)) {
  if (!key || (entry.dev && key !== 'node_modules/tailwindcss')) continue;
  const directory = path.join(root, key);
  const name = JSON.parse(fs.readFileSync(path.join(directory, 'package.json'), 'utf8')).name;
  const release = `${name}@${entry.version}`;
  notices.push(`${release} (${entry.license})`);
  const files = fs.readdirSync(directory).filter(file => /^(licen[sc]e|copying|notice|copyrightnotice)(?:[.-]|$)/i.test(file)).sort();
  if (files.length) {
    for (const file of files) notices.push(fs.readFileSync(path.join(directory, file), 'utf8').trim());
  } else if (upstreamLicenses[release]) {
    notices.push(fs.readFileSync(path.join(__dirname, 'licenses', upstreamLicenses[release]), 'utf8').trim());
  } else {
    throw new Error(`Review the license notice for ${release}.`);
  }
}
fs.writeFileSync(path.join(assets, 'third-party-notices.txt'), notices.join('\n\n') + '\n');
