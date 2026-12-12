// Offline check of the five non-secret settings from docs/PHASE_ONE_AUTH.md.
// Never pass a full Auth export, email credentials, access keys or customer data.
'use strict';
const fs = require('node:fs');
const targets = {
  password_min_length: 15,
  security_update_password_require_current_password: true,
  rate_limit_token_refresh: 150,
  password_hibp_enabled: true,
  // Manual dashboard observation. This is NOT a Management API PATCH field.
  password_changed_notification_enabled: true
};

function checkSettings(config) {
  if (!config || typeof config !== 'object' || Array.isArray(config)
      || Object.keys(config).some(k => !Object.hasOwn(targets, k))) {
    throw new Error('Expected the five non-secret Auth settings only.');
  }
  const results = {};
  for (const [key, target] of Object.entries(targets)) {
    const value = config[key];
    if (value === null || !Object.hasOwn(config, key)) {
      results[key] = 'unverified';
      continue;
    }
    let pass = value === target;
    if (key === 'password_min_length') pass = Number.isInteger(value) && value >= target && value <= 72;
    if (key === 'rate_limit_token_refresh') pass = Number.isInteger(value) && value > 0 && value <= target;
    results[key] = pass ? 'pass' : 'review';
  }
  return results;
}

if (require.main === module) {
  try {
    const result = checkSettings(JSON.parse(fs.readFileSync(0, 'utf8')));
    for (const [key, status] of Object.entries(result)) console.log(key, status);
    if (!Object.values(result).every(s => s === 'pass')) process.exitCode = 1;
  } catch {
    console.error('Expected only the non-secret Auth settings described in docs/PHASE_ONE_AUTH.md.');
    process.exitCode = 2;
  }
}
module.exports = {checkSettings};
