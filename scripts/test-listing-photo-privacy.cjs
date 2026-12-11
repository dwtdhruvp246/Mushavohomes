const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { test } = require('node:test');
const { PGlite } = require('@electric-sql/pglite');

const root = path.resolve(__dirname, '..');
const migration = fs.readFileSync(path.join(root, 'supabase/migrations/20261208203000_private_listing_photos.sql'), 'utf8');
const lifecycle = fs.readFileSync(path.join(root, 'supabase/migrations/20261208163001_account_requests_and_account_lifecycle.sql'), 'utf8');
const eligibility = lifecycle.match(/create or replace function mushavo_private\.listing_landlord_available\([^]*?\$\$;/i)[0];
const uuid = n => '10000000-0000-4000-8000-' + String(n).padStart(12, '0');

test('published covers, draft previews and upload cleanup follow listing, property and Storage operation', async () => {
  const db = new PGlite();
  const owner = uuid(1), visitor = uuid(2), property = uuid(3);
  const publishedUnit = uuid(4), draftUnit = uuid(5), country = uuid(6);
  const published = owner + '/' + publishedUnit + '/first.jpg';
  const draft = owner + '/' + draftUnit + '/private.jpg';
  const unlisted = owner + '/' + draftUnit + '/orphan.jpg';
  const objectNames = async () => (await db.query('select name from storage.objects order by name')).rows.map(row => row.name);
  const operation = async op => db.query("select set_config('storage.operation', $1, false)", [op]);
  const subject = async id => db.query("select set_config('fixture.subject', $1, false)", [id]);
  const projection = async (minRent = null) => (await db.query(
    'select photo_urls, photo_paths, monthly_rent from public.get_public_unit_listings(p_min_rent => $1)', [minRent]
  )).rows;

  try {
    await db.exec(`
      create role anon; create role authenticated;
      create schema storage; create schema auth; create schema mushavo_private;
      create table profiles (id uuid primary key,role text,archived_at timestamptz,access_suspended_at timestamptz,staff_subscription_status text);
      create table landlord_subscriptions (landlord_id uuid,status text,subscription_plan text,access_suspended_at timestamptz,expires_at timestamptz);
      create table storage.buckets (id text primary key, public boolean);
      create table storage.objects (name text, bucket_id text);
      alter table storage.objects enable row level security;
      create function storage.allow_any_operation(allowed text[]) returns boolean language sql stable as
        $$select coalesce(current_setting('storage.operation',true) = any(allowed), false)$$;
      create function auth.uid() returns uuid language sql stable as
        $$select nullif(current_setting('fixture.subject',true),'')::uuid$$;
      create table properties (id uuid, landlord_id uuid, city text, name text, archived_at timestamp);
      create table countries (id uuid, name text, code text);
      create table units (id uuid, property_id uuid, unit_number text, monthly_rent numeric, bedrooms numeric,
        bathrooms numeric, status text, archived_at timestamp);
      create table unit_listings (id uuid, country_id uuid, landlord_id uuid, property_id uuid, unit_id uuid, status text,
        archived_at timestamp, public_area text, title text, summary text, availability_status text, available_from date,
        show_rent boolean, show_photos boolean, photo_urls text[], photo_paths text[], published_at timestamp, created_at timestamp);
      alter table unit_listings enable row level security;
      create policy "unit listings public published read" on unit_listings for select to anon, authenticated using (status='published');
      create policy "listing photos public read" on storage.objects for select to anon, authenticated using (true);
      grant usage on schema public,storage,auth to anon,authenticated;
      grant select on storage.objects,unit_listings to anon,authenticated;
      create function public.get_manageable_listing_units() returns int language sql as $$select 1$$;
      create function public.crm_can_access_property(property_id uuid, action text) returns boolean language sql stable security definer as
        $$select exists(select 1 from public.properties where id=property_id and landlord_id=auth.uid()) and action='can_publish_listings'$$;
      create function public.can_manage_listing_photo(name text) returns boolean language sql stable security definer as
        $$select split_part(name,'/',1)=auth.uid()::text and exists(
          select 1 from public.units where id::text=split_part(name,'/',2) and public.crm_can_access_property(property_id,'can_publish_listings'))$$;
      insert into storage.buckets values ('listing-photos',true);
      insert into profiles values ('${owner}','landlord',null,null,'free');
      insert into landlord_subscriptions values ('${owner}','active','free',null,null);
      insert into properties values ('${property}','${owner}','Harare','Property',null);
      insert into countries values ('${country}','Zimbabwe','ZW');
      insert into units values ('${publishedUnit}','${property}','A',100,2,1,'vacant',null),
        ('${draftUnit}','${property}','B',200,2,1,'vacant',null);
      insert into unit_listings (id,country_id,landlord_id,property_id,unit_id,status,availability_status,show_rent,show_photos,photo_urls,photo_paths)
        values ('${uuid(7)}','${country}','${owner}','${property}','${publishedUnit}','published','available',false,true,
                array['https://legacy.example.invalid/photo'],array['${published}','${draft}']),
               ('${uuid(8)}','${country}','${owner}','${property}','${draftUnit}','draft','available',true,true,'{}',array['${draft}']);
      insert into storage.objects values ('${published}','listing-photos'),('${draft}','listing-photos'),('${unlisted}','listing-photos');
    `);
    await db.exec(eligibility);
    await db.exec(migration);
    await db.exec(migration);
    assert.equal((await db.query("select public from storage.buckets where id='listing-photos'")).rows[0].public, false);

    await db.exec('set role anon');
    await operation('object.get_authenticated');
    assert.deepEqual(await objectNames(), [published]);
    assert.deepEqual(await projection(), [{ photo_urls: [], photo_paths: [published], monthly_rent: null }]);
    assert.deepEqual(await projection(50), []);
    for (const [pause, restore] of [
      ['update profiles set archived_at=now()', 'update profiles set archived_at=null'],
      ['update landlord_subscriptions set access_suspended_at=now()', 'update landlord_subscriptions set access_suspended_at=null'],
      ["update landlord_subscriptions set subscription_plan='pro',expires_at=now()-interval '2 days'", "update landlord_subscriptions set subscription_plan='free',expires_at=null"]
    ]) {
      await db.exec('reset role'); await db.exec(pause); await db.exec('set role anon');
      assert.deepEqual(await objectNames(), []);
      assert.deepEqual(await projection(), []);
      await db.exec('reset role'); await db.exec(restore); await db.exec('set role anon');
      assert.deepEqual(await objectNames(), [published]);
    }
    assert.equal((await db.query("select has_table_privilege(current_user,'public.unit_listings','SELECT') as direct")).rows[0].direct, false);
    for (const op of ['object.list', 'object.sign', 'object.sign_many', 'object.get_public']) {
      await operation(op);
      assert.deepEqual(await objectNames(), []);
    }

    await db.exec('reset role; set role authenticated');
    await operation('object.get_authenticated');
    await subject(visitor);
    assert.deepEqual(await objectNames(), [published]);
    await subject(owner);
    assert.deepEqual(await objectNames(), [published, draft]);
    await operation('object.delete_many');
    assert.deepEqual(await objectNames(), [published, unlisted, draft].sort());

    await db.exec("reset role; update unit_listings set show_photos=false where status='published'; set role anon");
    await subject('');
    await operation('object.get_authenticated');
    assert.deepEqual(await objectNames(), []);
    assert.deepEqual((await projection())[0].photo_paths, []);
    await db.exec("reset role; update unit_listings set show_photos=true,status='paused' where status='published'; set role anon");
    assert.deepEqual(await objectNames(), []);
    assert.deepEqual(await projection(), []);
  } finally {
    await db.close();
  }
});

test('browser reads first-party bytes, releases the temporary URL and tolerates stale or unavailable previews', async () => {
  const calls = [];
  const api = { window: {}, URL: {
    createObjectURL(blob) { assert.equal(blob.type, 'image/png'); return 'blob:preview'; },
    revokeObjectURL(url) { calls.push(['release', url]); }
  } };
  vm.runInNewContext(fs.readFileSync(path.join(root, 'listing-photos.js'), 'utf8'), api);
  const image = Object.assign(new EventTarget(), { isConnected: true });
  const client = { storage: { from(bucket) {
    assert.equal(bucket, 'listing-photos');
    return { async download(name) {
      calls.push(['read', name]);
      return name === 'missing' ? { error: Error('unavailable') } : { data: new Blob([], {type:'image/png'}) };
    } };
  } } };
  assert.equal(await api.window.loadListingPhoto(image, client, 'stored'), true);
  assert.equal(image.src, 'blob:preview');
  image.dispatchEvent(new Event('load'));
  image.dispatchEvent(new Event('error'));
  assert.deepEqual(calls, [['read','stored'], ['release','blob:preview']]);
  assert.equal(await api.window.loadListingPhoto(image, client, 'missing'), false);
  image.isConnected = false;
  assert.equal(await api.window.loadListingPhoto(image, client, 'stored'), false);
});
