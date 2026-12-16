const assert = require('node:assert/strict');
const { test } = require('node:test');
const { hasCredential } = require('./check-release.cjs');

test('release checks reject private key material, new tokens and database passwords', () => {
  const dummy = 'z'.repeat(35);
  for (const sample of ['-----BEGIN ' + 'RSA PRIVATE KEY-----', 'sb_secret_' + dummy, 'cur_live_' + dummy,
    'CURRENCYAPI_KEY = ' + dummy, 'github_pat_' + dummy,
    'SUPABASE_SERVICE_ROLE_KEY = "' + dummy + '"', 'postgres://local:' + dummy + '@test.invalid',
    'eyJ' + dummy + '.' + dummy + '.' + dummy]) assert.equal(hasCredential(sample), true);
  assert.equal(hasCredential("Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')"), false);
});
