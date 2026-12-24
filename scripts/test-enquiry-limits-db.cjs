// AU8. No network. Exercise the anonymous RPC and its database effects in disposable PGlite.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');
const { PGlite } = require('@electric-sql/pglite');
const { pgcrypto } = require('@electric-sql/pglite/contrib/pgcrypto');
const { providerFixture, install } = require('./rehearse-ledger-upgrade.cjs');

const id = n => '78000000-0000-4000-8000-' + String(n).padStart(12,'0');
const invalid = {code:'MU801'}, duplicate = {code:'MU802'}, limited = {code:'MU803'};

test('Available Units validates and limits enquiries before writing leads or sending alerts', async t => {
  const db = new PGlite({extensions:{pgcrypto}});
  t.after(() => db.close());
  await providerFixture(db);
  await install(db,readFileSync(join(__dirname,'..','rentradar_loop1_schema.sql'),'utf8').replaceAll('\r',''));
  const rows = async (query,args=[]) => (await db.query(query,args)).rows;
  const first = async (query,args) => (await rows(query,args))[0];
  await db.exec(`
    insert into auth.users(id,email,email_confirmed_at) values ('${id(1)}','owner@example.invalid',now());
    insert into profiles(id,email,full_name,role,country_id) values ('${id(1)}','owner@example.invalid',
      'Owner','landlord',(select id from countries where code='ZW'));
    insert into landlord_subscriptions(landlord_id,subscription_plan,property_limit,unit_limit)
      values ('${id(1)}','growth',5,10);
    insert into properties(id,landlord_id,name,city,address) values ('${id(2)}','${id(1)}','Court','City','Street');
  `);
  for (let n=1;n<=6;n++) {
    await rows('insert into units(id,property_id,unit_number,bathrooms,monthly_rent) values ($1,$2,$3,1,300)',
      [id(10+n),id(2),String(n)]);
    await rows(`insert into unit_listings(id,landlord_id,property_id,unit_id,status,title,published_by,
      manager_profile_id,manager_role,availability_status,available_from)
      values ($1,$2,$3,$4,'published','Unit',$2,$2,'landlord','available',current_date)`,
      [id(20+n),id(1),id(2),id(10+n)]);
  }

  const submit = async (n,{name='Test viewer',email='viewer@example.invalid',phone='+263 77 100 1234',
    message='Is the unit available?',viewing=null}={}) => {
    await db.exec('set role anon');
    try {
      return (await first('select submit_listing_lead($1,$2,$3,$4,$5,$6::timestamptz) as lead',
        [id(20+n),name,email,phone,message,viewing])).lead;
    } finally {
      await db.exec('reset role');
    }
  };
  const counts = () => first(`select (select count(*)::int from listing_leads) leads,
    (select count(*)::int from viewing_requests) visits,
    (select count(*)::int from lead_activity where activity_type='created') events,
    (select count(*)::int from notifications where type in ('listing_lead_created','viewing_requested')) alerts`);
  // Age only an invented lead. No real-time waits or dependence on a particular calendar day.
  const age = (lead,interval) => rows('update listing_leads set created_at=clock_timestamp()-$2::interval where id=$1',
    [lead,interval]);
  const visit = '2099-06-01T13:00:00Z';

  await t.test('invalid or excessive fields fail without creating a trace in the inbox', async () => {
    const before = await counts();
    for (const fields of [
      {name:'   '},{name:null},{name:'A\nB'},{name:'a'.repeat(101)},
      {email:'no-domain'},{email:'a@@example.invalid'},{email:'bad mail@example.invalid'},
      {email:'a'.repeat(250)+'@example.invalid'},{email:null},
      {phone:'123456'},{phone:'(   )....'},{phone:'1234567890123456'},{phone:'+263 77 book'},
      {phone:null},{message:'x'.repeat(2001)},{viewing:'infinity'}
    ]) await assert.rejects(submit(1,fields),invalid);
    assert.deepEqual(await counts(),before);
  });

  await t.test('one viewing and alert per listing and contact pair within 24 hours, including formatted retries', async () => {
    const lead = await submit(1,{email:' Viewer@Example.invalid ',viewing:visit});
    assert.deepEqual(await first('select lead_email,status from listing_leads where id=$1',[lead]),
      {lead_email:'viewer@example.invalid',status:'viewing_requested'});
    assert.deepEqual(await counts(),{leads:1,visits:1,events:1,alerts:1});
    const retry={phone:'00263 (77) 100-1234',message:'Different wording',name:'Other name'};
    await assert.rejects(submit(1,retry),duplicate);
    await assert.rejects(submit(1,{...retry,viewing:visit}),duplicate);
    await age(lead,'23 hours 59 minutes');
    await assert.rejects(submit(1,{phone:'263.77.100.1234'}),duplicate);
    assert.deepEqual(await counts(),{leads:1,visits:1,events:1,alerts:1});
    assert.ok(await submit(2,retry));
    await age(lead,'24 hours');
    assert.ok(await submit(1,retry));
    await assert.rejects(submit(1,{viewing:visit}),duplicate);
    assert.deepEqual(await counts(),{leads:3,visits:1,events:3,alerts:3});
  });

  for (const byEmail of [true,false]) {
    await t.test('ten-minute limit follows the normalised '+(byEmail?'email':'phone')+' across listings',async () => {
      const details = n => ({
        email:byEmail ? (n===6?'  CHECK@example.invalid ':'check@example.invalid') : 'number'+n+'@example.invalid',
        phone:byEmail ? '26377122200'+n : (n===6?'00 263 (77) 133-4455':'+263771334455')
      });
      const leads = [];
      for (let n=1;n<=5;n++) leads.push(await submit(n,details(n)));
      await age(leads[0],'9 minutes 50 seconds');
      const before = await counts();
      await assert.rejects(submit(6,{...details(6),viewing:visit}),limited);
      assert.deepEqual(await counts(),before);
      await age(leads[0],'10 minutes');
      assert.ok(await submit(6,details(6)));
    });
  }

  await t.test('a burst limit applies to a single listing and opens another place after one minute', async () => {
    const contact = n => ({email:'visitor'+n+'@example.invalid',phone:String(263771999000+n)});
    // Start with a clean one-minute window on listing 6, preserving earlier history.
    await rows("update listing_leads set created_at=clock_timestamp()-interval '2 minutes' where listing_id=$1",[id(26)]);
    const leads = [];
    for (let n=1;n<=20;n++) leads.push(await submit(6,contact(n)));
    await age(leads[0],'45 seconds');
    const before = await counts();
    await assert.rejects(submit(6,{...contact(21),viewing:visit}),limited);
    assert.deepEqual(await counts(),before);
    assert.ok(await submit(5,contact(21)));
    await age(leads[0],'1 minute');
    assert.ok(await submit(6,contact(21)));
    assert.deepEqual(await counts(),{leads:before.leads+2,visits:before.visits,
      events:before.events+2,alerts:before.alerts+2});
  });
});
