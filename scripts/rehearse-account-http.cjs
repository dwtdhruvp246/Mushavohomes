// A native, loopback-only Data API rehearsal. See docs/ACCOUNT_ACCESS.md for prerequisites.
const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const fs = require('node:fs');
const net = require('node:net');
const os = require('node:os');
const path = require('node:path');
const { execFileSync, spawn } = require('node:child_process');
const { once } = require('node:events');
const { setTimeout: delay } = require('node:timers/promises');
const { Client } = require('pg');
const root = path.resolve(__dirname, '..');

async function freePort() {
  const server = net.createServer();
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  const { port } = server.address();
  await new Promise(resolve => server.close(resolve));
  return port;
}

function tokenForUser(user, secret) {
  const encode = claims => Buffer.from(JSON.stringify(claims)).toString('base64url');
  const header = encode({ alg: 'HS256', typ: 'JWT' });
  const payload = encode({ sub: user, session_id: user, role: 'authenticated', exp: Math.floor(Date.now() / 1000) + 600 });
  const signature = crypto.createHmac('sha256', secret).update(`${header}.${payload}`).digest('base64url');
  return `${header}.${payload}.${signature}`;
}

async function stop(child, signal) {
  if (!child?.pid || child.exitCode !== null || child.signalCode !== null) return;
  const finished = once(child, 'exit');
  child.kill(signal);
  await finished;
}

async function main() {
  const directory = fs.mkdtempSync(path.join(os.tmpdir(), 'mushavo-api-test-'));
  const data = path.join(directory, 'data');
  const passFile = path.join(directory, 'initial-password');
  const pgTool = name => path.join(process.env.MUSHAVO_TEST_PG_BIN || '', process.platform === 'win32' ? `${name}.exe` : name);
  const gateway = process.env.MUSHAVO_TEST_POSTGREST || 'postgrest';
  const password = crypto.randomBytes(32).toString('hex');
  const apiPassword = crypto.randomBytes(32).toString('hex');
  const signingSecret = crypto.randomBytes(32).toString('hex');
  const host = '127.0.0.1';
  const port = await freePort();
  const serverPort = await freePort();
  const log = fs.openSync(path.join(directory, 'services.log'), 'w', 0o600);
  const stdio = ['ignore', log, log];
  let database, api, client;
  try {
    fs.writeFileSync(passFile, password, { mode: 0o600 });
    execFileSync(pgTool('initdb'), ['-D',data,'--no-locale','-E','UTF8','-A','scram-sha-256','-U','postgres',`--pwfile=${passFile}`], { stdio });
    database = spawn(pgTool('postgres'), ['-D',data,'-h',host,'-k','','-p',String(port),'-c','wal_level=logical'], { stdio });
    for (let i = 0; i < 80; i++) {
      const connection = new Client({ host, port, user:'postgres', database:'postgres', password });
      try { await connection.connect(); client = connection; break; } catch { await delay(100); }
    }
    assert.ok(client, 'Disposable PostgreSQL must accept loopback connections');
    async function installSchema() {
      const schema = fs.readFileSync(path.join(root,'rentradar_loop1_schema.sql'),'utf8').replaceAll('\r','');
      for (const part of schema.split(/^commit;[ \t]*$/mi)) {
        if (part.trim()) await client.query(part + (/^begin;[ \t]*$/mi.test(part) ? '\ncommit;' : ''));
      }
    }
    if (process.argv.includes('--auth')) {
      assert.ok(process.env.MUSHAVO_TEST_AUTH_BIN, 'Set MUSHAVO_TEST_AUTH_BIN to a local Supabase Auth binary.');
      await require('./test-support/local-auth.cjs')({
        client, port, password, signingSecret, directory, freePort, stop, stdio, installSchema
      });
      return;
    }
    await client.query(fs.readFileSync(path.join(__dirname,'test-support/account-platform.sql'),'utf8'));
    await client.query(fs.readFileSync(path.join(__dirname,'test-support/session-fixture.sql'),'utf8'));
    await client.query(`create role authenticator noinherit login password '${apiPassword}'; grant authenticated,anon,service_role to authenticator`);
    await installSchema();
    const owner = '00000000-0000-0000-0000-000000000001';
    const property = '00000000-0000-0000-0000-000000000002';
    await client.query("insert into auth.users(id,email) values($1,'owner@example.invalid')",[owner]);
    await client.query("insert into public.profiles(id,role,full_name,email) values($1,'landlord','Fixture owner','owner@example.invalid')",[owner]);
    await client.query('insert into public.landlord_subscriptions(landlord_id) values($1) on conflict do nothing',[owner]);
    await client.query("insert into public.properties(id,landlord_id,name,address,city) values($1,$2,'Fixture','Fixture','Fixture')",[property,owner]);
    await client.query(`create function public.qa_previous_hook_probe() returns text language sql stable as $$select current_setting('mushavo.lab_previous_hook',true)$$;
      create function public.qa_composed_hook() returns void language plpgsql security definer set search_path='' as $$begin
        perform set_config('mushavo.lab_previous_hook','retained',true); perform public.mushavo_guard_data_request(); end;$$;
      grant execute on function public.qa_composed_hook() to anon, authenticated, service_role;
      grant execute on function public.qa_previous_hook_probe() to authenticated;
      alter role authenticator set pgrst.db_pre_request='public.qa_composed_hook'`);
    const uri = `postgresql://authenticator:${apiPassword}@${host}:${port}/postgres`;
    api = spawn(gateway, [], { stdio, env: { ...process.env, PGRST_DB_URI: uri, PGRST_SERVER_HOST: host,
      PGRST_SERVER_PORT: String(serverPort), PGRST_DB_SCHEMAS: 'public', PGRST_DB_ANON_ROLE: 'anon', PGRST_JWT_SECRET: signingSecret } });
    const origin = `http://${host}:${serverPort}`;
    for (let i = 0; i < 100; i++) {
      try { if ((await fetch(origin + '/')).ok) break; } catch { /* Service starting. */ }
      await delay(100);
    }
    const ownerToken = tokenForUser(owner, signingSecret);
    async function request(route, expectedStatus, body, token = ownerToken) {
      const response = await fetch(origin + route, { method: body ? 'POST' : 'GET',
        headers: { Authorization: 'Bearer ' + token, 'Content-Type': 'application/json' }, body: JSON.stringify(body) });
      assert.equal(response.status, expectedStatus, route);
      const text = await response.text();
      return text ? JSON.parse(text) : null;
    }
    assert.deepEqual(await request('/properties?select=id',200), [{id:property}]);
    assert.equal((await request('/rpc/get_current_profile',200,{})).id,owner);
    assert.equal(await request('/rpc/qa_previous_hook_probe',200,{}),'retained');
    assert.equal(await request('/rpc/my_account_access_state',200,{}),'active');
    assert.equal(await request('/rpc/has_recent_sign_in',200,{}),false);
    assert.deepEqual((await request('/rpc/my_active_sessions',200,{})).map(s => s.is_current),[true]);
    assert.equal((await request('/profiles',403,{full_name:'Reauthentication required'})).code,'PT403');
    // Exercise the actual PostgREST argument matcher. Both current payloads
    // omit p_id_number even while previous client signatures still exist.
    const tenant = '00000000-0000-0000-0000-000000000003';
    const tenantToken = tokenForUser(tenant, signingSecret);
    await client.query("insert into auth.users(id,email,email_confirmed_at) values ($1,'tenant@example.invalid',now())",[tenant]);
    const market = (await client.query(`insert into public.countries(name,code,currency_code,market_enabled_at)
      values ('Fixture Market','XF','XXX',now()) returning id`)).rows[0].id;
    const tenantId = await request('/rpc/register_tenant_account',200,{
      p_full_name:'Fixture Tenant',p_phone:'0840000007',p_country_id:market
    },tenantToken);
    // Active clients request a computed flag, never the invitation token.
    const tenantList = token => request('/tenants?select=id,has_signup_invitation',200,undefined,token);
    assert.deepEqual(await tenantList(tenantToken),[{id:tenantId,has_signup_invitation:false}]);
    assert.deepEqual(await tenantList(),[]);
    const [invite] = await request('/rpc/create_tenant_invite',200,{
      p_landlord_id:owner,p_full_name:'Fixture Invitee',p_phone:'0840000008',p_email:'invitee@example.invalid'
    });
    assert.ok(invite.tenant_id && invite.invite_token);
    assert.deepEqual(await tenantList(),[{id:invite.tenant_id,has_signup_invitation:true}]);
    assert.deepEqual(await tenantList(tenantToken),[{id:tenantId,has_signup_invitation:false}]);
    const invitee = '00000000-0000-0000-0000-000000000004';
    const inviteeToken = tokenForUser(invitee, signingSecret);
    await client.query("insert into auth.users(id,email,email_confirmed_at) values ($1,'invitee@example.invalid',now())",[invitee]);
    await request('/rpc/accept_profile_invitation',204,{
      p_token:invite.invite_token,p_full_name:'Fixture Invitee',p_phone:'0840000008'
    },inviteeToken);
    const linked = [{id:invite.tenant_id,has_signup_invitation:false}];
    assert.deepEqual(await tenantList(inviteeToken),linked);
    assert.deepEqual(await tenantList(),linked);
    // Even older clients still selecting the retired column receive no value.
    for (const token of [ownerToken, tenantToken, inviteeToken]) {
      assert.deepEqual(await request('/tenants?select=id_number',200,undefined,token),[{id_number:null}]);
    }
    await client.query('update public.landlord_subscriptions set access_suspended_at=now() where landlord_id=$1',[owner]);
    assert.equal((await request('/properties?select=id',403)).code,'42501');
    assert.equal((await request('/rpc/get_current_profile',403,{})).code,'42501');
    assert.equal(await request('/rpc/my_account_access_state',200,{}),'suspended');
    const support = {p_kind:'privacy',p_email:'owner@example.invalid',p_name:'',p_country:'Zimbabwe',p_message:''};
    await request('/rpc/submit_account_request',204,support);
    await client.query('update public.landlord_subscriptions set access_suspended_at=null where landlord_id=$1',[owner]);
    assert.deepEqual(await request('/properties?select=id',200),[{id:property}]);
    assert.equal(await request('/rpc/qa_previous_hook_probe',200,{}),'retained');
    await client.query('delete from auth.sessions where id=$1',[owner]);
    assert.equal(await request('/rpc/my_account_access_state',200,{}),'session_expired');
    assert.equal((await request('/properties?select=id',401)).code,'PT401');
    assert.equal((await request('/rpc/get_current_profile',401,{})).code,'PT401');
    assert.equal((await request('/rpc/submit_account_request',401,support)).code,'PT401');
    console.log('PASS native HTTP: ID-free signup and invitations, tenant separation, session revocation, account pause and recovery, private RPC, status, rights intake and composed hook.');
  } finally {
    await stop(api,'SIGTERM');
    if (client) await client.end();
    await stop(database,'SIGINT');
    fs.closeSync(log);
    fs.rmSync(directory, { recursive: true, force: true });
  }
}
main().catch(error => { console.error(error.message); process.exitCode = 1; });
