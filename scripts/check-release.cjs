// Run after the build. Keep secrets and source lines out of public CI logs.
const { execFileSync } = require('node:child_process');
const { createHash } = require('node:crypto');
const fs = require('node:fs');
const path = require('node:path');
const assert = require('node:assert/strict');
const publicFiles = require('./public-files.json');
const { pageRenderer } = require('./release-pages.cjs');
const siteHeaders = require('./test-support/site-headers.cjs');
const root = path.resolve(__dirname, '..');
const dist = path.join(root, 'dist');

// Only the deployed, deliberately public Supabase anon JWT is expected in source.
const publicKeyHash = 'd9f6ed7158a4e0dbbc22b47ab7903ed0d7c53a875f089403b67211f6c24c72af';
const privatePatterns = [
  /-----BEGIN (?:[A-Z0-9 ]+ )?PRIVATE KEY-----/,
  /\b(?:cur_live_|sb_secret_|gh[pousr]_|github_pat_|sk-(?:proj-)?|sk_live_|rk_live_|npm_|cf[aut]s_)[\w-]{20,}/,
  /\b(?:AKIA|ASIA)[A-Z0-9]{16}\b/,
  /\bpostgres(?:ql)?:\/\/[^\s:/]+:[^\s$'"`@/]+@/i,
  /\b(?:SUPABASE_SERVICE_ROLE_KEY|CURRENCYAPI_KEY|VAPID_PRIVATE_KEY|CLOUDFLARE_API_TOKEN|JWT_SECRET|DATABASE_PASSWORD|GITHUB_TOKEN)['"]?\s*[:=]\s*['"]?[\w.+/=-]{24,}/i
];

function hasCredential(text) {
  if (privatePatterns.some(pattern => pattern.test(text))) return true;
  for (const [token] of text.matchAll(/\beyJ[\w-]+\.[\w-]+\.[\w-]{12,}/g)) {
    if (createHash('sha256').update(token).digest('hex') !== publicKeyHash) return true;
  }
  return false;
}

function inspect(name) {
  const file = path.join(root, name);
  if (!fs.lstatSync(file).isFile()) throw new Error('Unexpected non-file in release inputs');
  const bytes = fs.readFileSync(file);
  if (/(?:^|\/)\.env(?:\.|$)|\.(?:p12|pfx|key|pem)$/i.test(name) || hasCredential(bytes.toString('utf8'))) {
    throw new Error('Potential private credential in ' + JSON.stringify(name) + '. Review locally before release.');
  }
  return bytes;
}

function checkRelease() {
  const tracked = new Set(execFileSync('git', ['ls-files', '-z'], {cwd:root,encoding:'utf8'}).split('\0').filter(Boolean));
  for (const name of tracked) inspect(name);
  const output = fs.readdirSync(dist, {recursive:true, withFileTypes:true})
    .filter(entry => !entry.isDirectory())
    .map(entry => path.relative(dist, path.join(entry.parentPath,entry.name)).split(path.sep).join('/'));
  assert.deepEqual(output.sort(), [...publicFiles,'version.json','_headers'].sort(), 'Unexpected or missing release files');
  const marker = inspect('dist/version.json').toString();
  const { version } = JSON.parse(marker);
  assert.match(version, /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/);
  assert.equal(marker, JSON.stringify({ version }), 'Unexpected release metadata');
  const render = pageRenderer(root, version);
  const headers = siteHeaders(dist, false);
  assert.equal(headers['x-content-type-options'], 'nosniff');
  assert.equal(headers['x-frame-options'], 'DENY');
  assert.equal(headers['referrer-policy'], 'no-referrer');
  const policy = headers['content-security-policy'];
  for (const directive of ['frame-ancestors','base-uri','object-src','script-src-attr']) {
    assert.ok(policy.split('; ').includes(directive + " 'none'"), 'Missing CSP restriction for ' + directive);
  }
  assert.match(policy, /(?:^|; )script-src 'self'(?: 'unsafe-eval')?(?: 'sha256-[A-Za-z0-9+/]{43}=')+(?:;|$)/);
  inspect('dist/_headers');
  for (const name of publicFiles) {
    if (!tracked.has(name) || !/^(?:update-notice\.css|[\w-]+\.(?:html|js|png)|assets\/(?:fonts\/)?[\w-]+\.(?:css|woff2|js|txt))$/.test(name) || name === 'ai-lease-worker.js') {
      throw new Error('Only tracked public web assets may be released');
    }
    const bytes = inspect('dist/' + name);
    let source = fs.readFileSync(path.join(root, name));
    if (name === 'sw.js') {
      source = Buffer.from(source.toString().replaceAll('__MUSHAVO_BUILD_VERSION__', version));
    } else if (name.endsWith('.html')) {
      source = Buffer.from(render(name, source.toString()));
    }
    if (!bytes.equals(source)) throw new Error('Build differs from source for ' + name);
    if (!name.endsWith('.html')) continue;
    for (const [,attrs,body] of bytes.toString().matchAll(/<script\b([^>]*)>([\s\S]*?)<\/script>/gi)) {
      const src = attrs.match(/\bsrc=["']([^"']+)["']/i)?.[1];
      if (src) {
        const script = src.match(/^\/?([\w/-]+\.js)\?v=[a-f0-9]{16}$/)?.[1];
        assert.ok(publicFiles.includes(script), 'Review script source on ' + name);
      } else {
        const hash = createHash('sha256').update(body.replace(/\r\n?/g,'\n')).digest('base64');
        assert.ok(policy.includes("'sha256-" + hash + "'"), 'Inline script missing from policy on ' + name);
      }
    }
  }
  console.log('Checked ' + tracked.size + ' tracked files, ' + (publicFiles.length + 1) + ' public assets and the site header rules.');
}

if (require.main === module) checkRelease();
module.exports = { hasCredential };
