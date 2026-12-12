const fs = require('node:fs');
const path = require('node:path');

// Validate the exact per-route cache directives before extracting the global rules.
// CI also exercises the trial policy in blocking mode, without sending reports.
module.exports = function siteHeaders(root, enforceTrial = true) {
  const { cacheRules } = require('../release-pages.cjs');
  const file = fs.readFileSync(path.join(root, '_headers'), 'utf8');
  if (!file.endsWith('\n' + cacheRules)) throw new Error('Invalid update cache rules');
  const lines = file.slice(0, -cacheRules.length)
    .split(/\r?\n/).filter(line => line.trim() && !line.startsWith('#'));
  if (lines.shift() !== '/*') throw new Error('Expected one site-wide header rule');
  const headers = {};
  for (const line of lines) {
    const field = line.match(/^  ([\w-]+): (.+)$/);
    if (!field || headers[field[1].toLowerCase()]) throw new Error('Invalid or duplicate header rule');
    headers[field[1].toLowerCase()] = field[2];
  }
  const policy = 'content-security-policy';
  const trial = policy + '-report-only';
  if (!headers[policy] || !headers[trial]?.startsWith(headers[policy] + ';')) {
    throw new Error('The trial must include the full enforced policy');
  }
  if (enforceTrial) {
    headers[policy] = headers[trial];
    delete headers[trial];
  }
  return headers;
};
