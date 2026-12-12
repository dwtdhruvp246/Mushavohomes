const {test} = require('node:test');
const assert = require('node:assert/strict');
const {checkSettings} = require('./check-phase-one-auth.cjs');

test('Auth readiness accepts strict settings and does not treat missing or malformed evidence as a pass', () => {
  const settings = {
    password_min_length: 16,
    security_update_password_require_current_password: true,
    rate_limit_token_refresh: 120,
    password_hibp_enabled: true,
    password_changed_notification_enabled: true
  };
  assert.deepEqual(Object.values(checkSettings(settings)), Array(5).fill('pass'));
  for (const [key, value] of Object.entries(settings)) {
    assert.equal(checkSettings({})[key], 'unverified');
    assert.equal(checkSettings({[key]: null})[key], 'unverified');
    assert.equal(checkSettings({[key]: String(value)})[key], 'review');
    assert.equal(checkSettings({[key]: false})[key], 'review');
  }
  for (const n of [0,-1,151]) assert.equal(checkSettings({rate_limit_token_refresh:n}).rate_limit_token_refresh, 'review');
  assert.equal(checkSettings({password_min_length:8}).password_min_length, 'pass');
  for (const n of [0,7,73]) assert.equal(checkSettings({password_min_length:n}).password_min_length, 'review');
  assert.throws(() => checkSettings({...settings, unexpected:'do not echo'}), /non-secret/);
});
