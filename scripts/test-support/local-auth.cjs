// Optional native rehearsal. Uses only the disposable database from
// rehearse-account-http.cjs and a local SMTP receiver that discards all content.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');
const net = require('node:net');
const { execFileSync, spawn } = require('node:child_process');
const { setTimeout: delay } = require('node:timers/promises');

function mailSink() {
  let delivered = 0;
  const server = net.createServer(socket => {
    socket.setEncoding('utf8');
    socket.setTimeout(5000, () => socket.destroy());
    socket.write('220 localhost SMTP\r\n');
    let stream = '', inBody = false;
    socket.on('data', chunk => {
      stream += chunk;
      while (stream.includes('\r\n')) {
        const sep = stream.indexOf('\r\n'), line = stream.slice(0, sep);
        stream = stream.slice(sep + 2);
        if (inBody) {
          if (line === '.') {
            delivered++;
            inBody = false;
            socket.write('250 accepted\r\n');
          }
        } else if (line === 'DATA') {
          inBody = true;
          socket.write('354 send\r\n');
        } else if (line === 'QUIT') socket.end('221 bye\r\n');
        else socket.write('250 localhost\r\n');
      }
    });
    socket.on('error', () => {});
  });
  return { server, count: () => delivered };
}

module.exports = async function rehearseAuth({ client, port, password, signingSecret, directory,
  freePort, stop, stdio, installSchema }) {
  const host = '127.0.0.1';
  const smtp = mailSink();
  await new Promise((resolve, reject) => {
    smtp.server.once('error', reject);
    smtp.server.listen(0, host, resolve);
  });
  let provider;
  try {
    const authPort = await freePort();
    const url = 'http://' + host + ':' + authPort;
    await client.query('create schema auth; create role supabase_auth_admin');
    const binary = path.resolve(process.env.MUSHAVO_TEST_AUTH_BIN);
    const options = {
      cwd: path.dirname(binary), stdio,
      env: {
        PATH: process.env.PATH, HOME: directory,
        GOTRUE_DB_DRIVER: 'postgres', GOTRUE_DB_NAMESPACE: 'auth',
        GOTRUE_DB_DATABASE_URL: 'postgresql://postgres:' + password + '@' + host + ':' + port + '/postgres?sslmode=disable&search_path=auth',
        GOTRUE_JWT_SECRET: signingSecret, GOTRUE_JWT_DEFAULT_GROUP_NAME: 'authenticated',
        GOTRUE_JWT_AUD: 'authenticated', GOTRUE_API_HOST: host, GOTRUE_API_PORT: String(authPort), PORT: String(authPort),
        GOTRUE_SITE_URL: url, API_EXTERNAL_URL: url, GOTRUE_API_EXTERNAL_URL: url,
        GOTRUE_EXTERNAL_EMAIL_ENABLED: 'true', GOTRUE_MAILER_AUTOCONFIRM: 'true',
        GOTRUE_PASSWORD_MIN_LENGTH: '15', GOTRUE_PASSWORD_HIBP_ENABLED: 'false',
        GOTRUE_SECURITY_UPDATE_PASSWORD_REQUIRE_CURRENT_PASSWORD: 'true',
        GOTRUE_MAILER_NOTIFICATIONS_PASSWORD_CHANGED_ENABLED: 'true',
        GOTRUE_SMTP_HOST: host, GOTRUE_SMTP_PORT: String(smtp.server.address().port),
        GOTRUE_SMTP_ADMIN_EMAIL: 'noreply@example.invalid', GOTRUE_SMTP_SENDER_NAME: 'Local QA',
        GOTRUE_LOG_LEVEL: 'warn'
      }
    };
    execFileSync(binary, ['migrate'], options);
    provider = spawn(binary, ['serve'], options);
    let healthy = false;
    for (let i = 0; i < 60; i++) {
      try {
        if ((await fetch(url + '/health')).ok) { healthy = true; break; }
      } catch { /* Starting. */ }
      await delay(100);
    }
    assert.ok(healthy, 'Local Auth did not start');
    // Use real Auth tables and claim helpers. Only Storage is simulated here.
    const fixture = fs.readFileSync(path.join(__dirname, 'account-platform.sql'), 'utf8');
    await client.query(fixture.replace('create schema auth;', '').replace(/^create (table|function) auth\..*$/gm, ''));
    await installSchema();

    async function request(route, body, token, expected = 200, method = 'POST') {
      const response = await fetch(url + route, {
        method, body: JSON.stringify(body), redirect: 'error', signal: AbortSignal.timeout(12000),
        headers: { 'Content-Type': 'application/json', ...(token ? { Authorization: 'Bearer ' + token } : {}) }
      });
      assert.equal(response.status, expected, route);
      return expected === 204 ? {} : response.json();
    }

    async function check(token) {
      // Only provider-created tokens enter this synthetic SQL fixture.
      const claims = Buffer.from(token.split('.')[1], 'base64url').toString();
      await client.query("select set_config('request.jwt.claims',$1,false)", [claims]);
      await client.query('set role authenticated');
      try {
        const result = (await client.query('select public.my_account_access_state() as state, public.has_recent_sign_in() as fresh')).rows[0];
        if (result.state !== 'session_expired') {
          result.sessions = (await client.query('select count(*)::int n from public.my_active_sessions()')).rows[0].n;
        }
        return result;
      } finally {
        await client.query('reset role');
      }
    }

    const oldPassword = crypto.randomBytes(16).toString('hex').slice(0, 15);
    const updated = crypto.randomBytes(20).toString('hex');
    const email = 'fixture@example.invalid';
    assert.equal((await request('/signup', {email, password: oldPassword.slice(0,14)}, null, 422)).error_code, 'weak_password');
    const first = await request('/signup', {email, password: oldPassword});
    const second = await request('/token?grant_type=password', {email, password: oldPassword});
    assert.deepEqual(await check(second.access_token), {state:'onboarding', fresh:true, sessions:2});
    await request('/logout?scope=others', {}, second.access_token, 204);
    assert.deepEqual(await check(first.access_token), {state:'session_expired', fresh:false});
    assert.deepEqual(await check(second.access_token), {state:'onboarding', fresh:true, sessions:1});
    async function change(current_password, status) {
      return request('/user', {password: updated, current_password}, second.access_token, status, 'PUT');
    }
    assert.equal((await change(undefined, 400)).error_code, 'current_password_required');
    assert.equal((await change(updated, 400)).error_code, 'current_password_invalid');
    assert.equal(smtp.count(), 0);
    await change(oldPassword, 200);
    for (let i = 0; !smtp.count() && i < 50; i++) await delay(100);
    assert.equal(smtp.count(), 1, 'Expected one local change notice');
    console.log('PASS local Auth: minimum, password claim, own sessions, remote logout, current password and one intercepted notification.');
  } finally {
    await stop(provider, 'SIGTERM');
    smtp.server.close();
  }
};
