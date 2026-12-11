// npm ci --ignore-scripts && npm run build && npx playwright install chromium
// npm run test:browser. Set MUSHAVO_TEST_CHROMIUM to use an existing local Chromium.
// No request leaves the synthetic site or reaches a hosted API.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { test, before, after } = require('node:test');
const { chromium } = require('playwright');

const root = path.resolve(process.env.MUSHAVO_TEST_SITE || path.join(__dirname, '..', 'dist'));
const site = 'https://mushavo.test';
const country = {
  id: '11111111-1111-4111-8111-111111111111', name: 'Malaysia',
  code: 'MY', currency_code: 'MYR', signup_enabled: true
};
const user = {
  id: '22222222-2222-4222-8222-222222222222', email: 'fixture@example.invalid',
  aud: 'authenticated', user_metadata: {}
};
const signup = fs.readFileSync(path.join(root, 'landlord-signup.html'), 'utf8');
const api = new URL(signup.match(/SUPABASE_URL\s*=\s*['"]([^'"]+)['"]/)[1]);
const sessionKey = 'sb-' + api.hostname.split('.')[0] + '-auth-token';
const mime = {'.html':'text/html', '.js':'application/javascript', '.css':'text/css', '.png':'image/png', '.woff2':'font/woff2', '.webmanifest':'application/manifest+json', '.txt':'text/plain'};
const healthy = (data, status = 200) => ({ status, data });
const unavailable = () => healthy({ code:'unavailable', message:'Unavailable fixture' }, 503);
let browser;

before(async () => {
  browser = await chromium.launch({
    executablePath: process.env.MUSHAVO_TEST_CHROMIUM || undefined,
    args: ['--host-resolver-rules=MAP * ~NOTFOUND', '--disable-background-networking', '--disable-gpu', '--no-zygote']
  });
});
after(async () => { await browser?.close(); });

function session() {
  return {
    access_token:'fixture-access-token', refresh_token:'fixture-refresh-token',
    token_type:'bearer', expires_in:3600, expires_at:Math.floor(Date.now() / 1000) + 3600, user
  };
}

async function journey(t, options = {}) {
  const context = await browser.newContext({
    viewport:{width:390,height:844}, timezoneId:'Europe/London', serviceWorkers:'block'
  });
  const page = await context.newPage();
  page.setDefaultTimeout(7500);
  const calls = [], unexpected = [], pageErrors = [];
  page.on('pageerror', error => pageErrors.push(error.message));
  await context.routeWebSocket('**/*', socket => socket.close());
  await context.route('**/*', async route => {
    const request = route.request();
    const url = new URL(request.url());
    if (url.origin === site) {
      let file = path.join(root, url.pathname === '/' ? 'index.html' : url.pathname);
      if (!path.extname(file)) file += '.html';
      if (!file.startsWith(root + path.sep) || !fs.existsSync(file)) {
        unexpected.push(url.pathname);
        return route.fulfill({status:404});
      }
      return route.fulfill({path:file, contentType:mime[path.extname(file)] || 'application/octet-stream'});
    }
    if (url.origin !== api.origin) {
      unexpected.push(url.hostname);
      return route.abort();
    }
    const headers = {'access-control-allow-origin':site,'access-control-allow-headers':'*','access-control-allow-methods':'GET,POST,OPTIONS,HEAD,PATCH'};
    if (request.method() === 'OPTIONS') return route.fulfill({status:204,headers});
    const call = {url, path:url.pathname, method:request.method(), body:request.postDataJSON()};
    calls.push(call);
    let response = options.respond?.(call);
    if (response === undefined && (call.path === '/rest/v1/countries' || call.path.endsWith('/rpc/signup_markets'))) response = healthy([country]);
    if (response === undefined && call.path.endsWith('/rpc/signup_market_enabled')) response = healthy(call.body.p_country_id === country.id);
    if (response === undefined) {
      unexpected.push(call.method + ' ' + call.path);
      response = unavailable();
    }
    if (response.offline) return route.abort('internetdisconnected');
    return route.fulfill({status:response.status, headers, contentType:'application/json', body:response.status === 204 ? '' : JSON.stringify(response.data)});
  });
  if (options.session || options.flash) {
    await context.addInitScript(({key,value,flash}) => {
      if (value) localStorage.setItem(key, JSON.stringify(value));
      if (flash) sessionStorage.setItem('mushavo_success', flash);
    }, {key:sessionKey,value:options.session,flash:options.flash});
  }
  t.after(async () => {
    await context.close();
    assert.deepEqual(unexpected, [], 'Unexpected outbound host, API or asset');
    assert.deepEqual(pageErrors, [], 'Uncaught page error');
  });
  return {page, visit: route => page.goto(site + '/' + route), calls};
}

test('London visitor manually chooses Malaysia, switches account type and yearly pricing', async t => {
  const {page,visit} = await journey(t,{respond: c => c.path === '/rest/v1/pricing_plans' ? healthy([]) : undefined});
  await visit('pricing.html');
  await page.selectOption('#countrySelect','MY');
  await page.getByRole('button',{name:'IPM',exact:true}).click();
  await page.getByRole('button',{name:/Yearly/}).click();
  assert.match(await page.locator('#pricingGrid').innerText(),/RM[\d,.]+\/yr/);
  await page.getByRole('button',{name:'Landlords',exact:true}).click();
  assert.equal(await page.getByRole('link',{name:'Sign up for free'}).evaluate(a => a.href),site + '/landlord-signup.html');
  assert.match(await page.locator('#locationNote').innerText(),/country|manually/i);
});

test('visitor filters a public listing, retries an enquiry, and recovers keyboard focus', async t => {
  const listing = {id:'33333333-3333-4333-8333-333333333333',country_id:country.id,country_name:country.name,title:'Fixture unit',public_area:'Fixture district',monthly_rent:1200,photo_paths:[],photo_urls:[]};
  let attempt = 0;
  const {page,visit,calls} = await journey(t,{respond(call) {
    if (call.path.endsWith('/get_public_unit_listings')) {
      if (call.url.searchParams.has('select')) {
        const after = call.url.searchParams.getAll('country_id').some(x => x.startsWith('gt.'));
        return healthy(after ? [] : [{country_id:country.id,country_name:country.name}]);
      }
      return healthy([listing]);
    }
    if (call.path.endsWith('/submit_listing_lead')) return ++attempt === 1 ? unavailable() : healthy(null);
  }});
  await visit('available-units.html');
  assert.ok(await page.locator('#areaFilter').isDisabled());
  await page.selectOption('#countryFilter',country.id);
  await page.getByText('Fixture unit',{exact:true}).waitFor();
  assert.match(await page.locator('#listings').innerText(),/MYR/);
  const trigger = page.getByRole('button',{name:/request viewing/i});
  await trigger.focus();
  await page.keyboard.press('Enter');
  const dialog = page.getByRole('dialog');
  await dialog.waitFor();
  assert.ok(await dialog.locator('a[href="privacy.html"]').isVisible());
  await page.locator('#leadName').fill('Fixture Visitor');
  await page.locator('#leadEmail').fill(user.email);
  await page.locator('#leadPhone').fill('0005550101');
  await page.locator('#leadMessage').fill('Please arrange a synthetic viewing.');
  await page.locator('#leadSubmitButton').click();
  await page.getByText(/Enquiry could not be submitted/i).waitFor();
  assert.equal(await page.locator('#leadEmail').inputValue(),user.email);
  await page.locator('#leadSubmitButton').click();
  await page.getByText(/Enquiry submitted/i).waitFor();
  assert.equal(calls.filter(c => c.path.endsWith('/submit_listing_lead')).at(-1).body.p_listing_id,listing.id);
  await page.keyboard.press('Escape');
  await dialog.waitFor({state:'hidden'});
  assert.ok(await trigger.evaluate(el => document.activeElement === el));
});

for (const [purpose,source] of [['privacy','privacy.html'],['deletion','privacy.html'],['cancellation','terms.html']]) {
  test('signed-out ' + purpose + ' request keeps data on failure and succeeds on retry', async t => {
    let online = false;
    const {page,visit,calls} = await journey(t,{respond: c => c.path.endsWith('/rpc/submit_account_request') ? (online ? healthy(null) : {offline:true}) : undefined});
    await visit(source);
    if (source === 'privacy.html') assert.ok(await page.locator('article[lang="ms"]').isVisible());
    await page.locator('a[href*="request=' + purpose + '"]').first().click();
    const form = page.locator('#contactForm');
    assert.equal(await form.locator('[name=enquiryType]').inputValue(),purpose);
    await form.getByRole('textbox',{name:/^Email/}).fill(user.email);
    assert.equal(await form.getByRole('textbox',{name:/^Full name/}).getAttribute('required'),null);
    assert.equal(await form.getByRole('combobox',{name:/^Country/}).getAttribute('required'),null);
    await form.getByRole('textbox',{name:/^Message/}).fill('Please review my synthetic request.');
    await form.locator('[type=submit]').click();
    await page.locator('#formStatus').filter({hasText:/could not|couldn.t|failed|unable/i}).waitFor();
    assert.equal(await form.getByRole('textbox',{name:/^Email/}).inputValue(),user.email);
    online = true;
    await form.locator('[type=submit]').click();
    await page.locator('#formStatus').filter({hasText:/received|submitted/i}).waitFor();
    const submitted = calls.filter(c => c.path.endsWith('/rpc/submit_account_request'));
    assert.equal(submitted.length,2);
    assert.equal(submitted[1].body.p_email,user.email);
    assert.equal(submitted[1].body.p_kind,purpose);
    assert.equal(await form.getByRole('textbox',{name:/^Message/}).inputValue(),'');
  });
}

test('login preserves the one-time message and announces an invalid password', async t => {
  const flash = 'Fixture invitation accepted. Sign in to continue.';
  const {page,visit,calls} = await journey(t,{flash,respond(call) {
    if (call.path === '/auth/v1/token') return healthy({error_code:'invalid_credentials',msg:'Invalid login credentials'},400);
  }});
  await visit('client.html');
  await page.getByRole('status').getByText(flash).waitFor();
  assert.equal(calls.filter(c => c.path === '/rest/v1/countries').length,1);
  const form = page.locator('form:visible');
  await form.getByLabel('Email',{exact:true}).fill(user.email);
  await form.getByLabel('Password',{exact:true}).fill('fixture-password');
  await form.getByRole('button',{name:'Sign in',exact:true}).click();
  await page.getByRole('alert').getByText(/invalid login credentials/i).waitFor();
});

for (const role of ['landlord','tenant']) {
  test(role + ' signup preserves a signed-in visitor and makes no API request', async t => {
    const active = session();
    const {page,visit,calls} = await journey(t,{session:active});
    await visit(role + '-signup.html');
    await page.getByRole('link',{name:'Return to your account'}).waitFor();
    assert.ok(await page.locator('form').isHidden());
    assert.equal(await page.evaluate(k => JSON.parse(localStorage.getItem(k)).refresh_token,sessionKey),active.refresh_token);
    assert.deepEqual(calls,[]);
  });
}

async function fillSignup(page, name) {
  const form = page.locator('form');
  await form.getByLabel('Full name').fill(name);
  await form.getByLabel('Country').selectOption(country.id);
  await form.getByLabel('Phone').fill('0005550102');
  await form.getByLabel('Email',{exact:true}).fill(user.email);
  await form.getByLabel('Password',{exact:true}).fill('fixture-password');
  await form.getByLabel('Confirm password').fill('fixture-password');
  const box = form.getByRole('checkbox');
  if (await box.count()) await box.check();
  return form;
}

test('free landlord signup validates passwords, registers, and ends only its temporary session', async t => {
  const {page,visit,calls} = await journey(t,{respond(call) {
    if (call.path === '/auth/v1/signup') return healthy(session());
    if (call.path.endsWith('/register_free_landlord')) return healthy(null);
    if (call.path === '/auth/v1/logout') return healthy(null,204);
  }});
  await visit('landlord-signup.html');
  const form = await fillSignup(page,'Fixture Landlord');
  assert.ok(await form.locator('a[href="terms.html"]').isVisible());
  assert.ok(await form.locator('a[href="privacy.html"]').isVisible());
  await form.getByLabel('Confirm password').fill('does-not-match');
  await form.locator('[type=submit]').click();
  await page.getByRole('alert').filter({hasText:/do not match/i}).waitFor();
  assert.equal(calls.filter(c => c.path === '/auth/v1/signup').length,0);
  await form.getByLabel('Confirm password').fill('fixture-password');
  await form.locator('[type=submit]').click();
  await page.waitForURL('**/client.html');
  await page.getByRole('status').filter({hasText:/free landlord account created/i}).waitFor();
  assert.equal(calls.find(c => c.path === '/auth/v1/signup').body.data.mushavo_signup,'landlord_free');
  assert.ok(calls.some(c => c.path.endsWith('/register_free_landlord')));
  assert.equal(calls.find(c => c.path === '/auth/v1/logout').url.searchParams.get('scope'),'local');
  assert.equal(await page.evaluate(k => localStorage.getItem(k),sessionKey),null);
});

test('ten mobile entry points pass keyboard-menu, width and automated WCAG checks', async t => {
  const {page,visit} = await journey(t,{respond(call) {
    if (call.path === '/rest/v1/pricing_plans' || call.path.endsWith('/get_public_unit_listings')) return healthy([]);
  }});
  const problems = [];
  for (const name of ['index','about','pricing','available-units','landlord-signup','tenant-signup','client','contact','privacy','terms']) {
    await visit(name + '.html');
    await page.locator('h1:visible').first().waitFor();
    const menu = page.locator('#menuButton');
    if (await menu.count()) {
      assert.equal(await menu.getAttribute('aria-expanded'),'false');
      await menu.focus();
      await page.keyboard.press('Enter');
      assert.equal(await menu.getAttribute('aria-expanded'),'true');
      assert.ok(await page.locator('#mobileMenu').isVisible());
      await page.keyboard.press('Enter');
      assert.equal(await menu.getAttribute('aria-expanded'),'false');
    }
    await page.addScriptTag({path:require.resolve('axe-core/axe.min.js')});
    const result = await page.evaluate(async () => {
      const report = await axe.run(document,{runOnly:{type:'tag',values:['wcag2a','wcag2aa','wcag21a','wcag21aa','wcag22aa']}});
      return {failed:report.violations.map(v => ({rule:v.id,targets:v.nodes.map(n => n.target)})),overflow:document.documentElement.scrollWidth > innerWidth};
    });
    if (result.failed.length || result.overflow) problems.push({page:name,...result});
  }
  assert.deepEqual(problems,[]);
});

async function startTenant(page) {
  assert.equal(await page.locator('form').getByLabel(/national id/i).count(),0);
  const form = await fillSignup(page,'Fixture Tenant');
  await form.locator('[type=submit]').click();
}

function emptyDashboardReads(call) {
  if (call.path.startsWith('/rest/v1/') && ['GET','HEAD'].includes(call.method) && call.path !== '/rest/v1/countries') return healthy([]);
  if (/^\/rest\/v1\/rpc\/(get_|list_|can_|has_)/.test(call.path)) return healthy([]);
}

test('tenant gives national ID only during authenticated registration and can retry a rejected completion', async t => {
  let accepts = false;
  const {page,visit,calls} = await journey(t,{respond(call) {
    if (call.path === '/auth/v1/signup') return healthy(session());
    if (call.path.endsWith('/register_tenant_account')) return accepts ? healthy(null) : unavailable();
    if (call.path === '/auth/v1/logout') return healthy(null,204);
  }});
  await visit('tenant-signup.html');
  await startTenant(page);
  const id = page.getByLabel(/National ID number/);
  await id.fill('FIXTURE-ID-02');
  const finish = page.getByRole('button',{name:'Finish tenant setup'});
  await finish.click();
  await page.getByRole('alert').filter({hasText:/check|could not|support/i}).waitFor();
  assert.equal(await id.inputValue(),'FIXTURE-ID-02');
  accepts = true;
  await finish.click();
  await page.waitForURL('**/client.html');
  assert.ok(!('id_number' in calls.find(c => c.path === '/auth/v1/signup').body.data));
  assert.ok(!calls.some(c => c.path.includes('identity_exists')));
  const registrations = calls.filter(c => c.path.endsWith('/register_tenant_account'));
  assert.equal(registrations.length,2);
  assert.equal(registrations[1].body.p_id_number,'FIXTURE-ID-02');
  assert.equal(calls.find(c => c.path === '/auth/v1/logout').url.searchParams.get('scope'),'local');
});

test('email verification moves ID collection to the next sign-in and opens the tenant account', async t => {
  let complete = false;
  const metadata = {mushavo_signup:'tenant_direct',full_name:'Fixture Tenant',country_id:country.id,phone:'0005550102'};
  const verifiedUser = {...user,user_metadata:metadata};
  const {page,visit,calls} = await journey(t,{respond(call) {
    if (call.path.endsWith('/my_account_access_state')) return healthy(complete ? 'active' : 'onboarding');
    if (call.path === '/auth/v1/signup') return healthy(verifiedUser);
    if (call.path === '/auth/v1/token') return healthy({...session(),user:verifiedUser});
    if (call.path.endsWith('/get_current_profile') || call.path.endsWith('/tenant_landlord_relationships')) return healthy([]);
    if (call.path.endsWith('/link_current_tenant_account') || call.path.endsWith('/clear_completed_tenant_signup_id')) return healthy(null);
    if (call.path.endsWith('/register_tenant_account')) {complete = true; return healthy(null);}
    if (call.path === '/rest/v1/profiles') return healthy(complete ? [{id:user.id,role:'tenant',full_name:'Fixture Tenant',country_id:country.id}] : []);
    return emptyDashboardReads(call);
  }});
  await visit('tenant-signup.html');
  await startTenant(page);
  await page.getByText(/Check your email, then sign in/i).waitFor();
  await page.waitForURL('**/client.html');
  await page.getByRole('status').filter({hasText:/check your email/i}).waitFor();
  assert.ok(!calls.some(c => c.path.endsWith('/register_tenant_account')));
  assert.ok(!('id_number' in calls.find(c => c.path === '/auth/v1/signup').body.data));
  const login = page.locator('form:visible');
  await login.getByLabel('Email',{exact:true}).fill(user.email);
  await login.getByLabel('Password',{exact:true}).fill('fixture-password');
  await login.getByRole('button',{name:'Sign in',exact:true}).click();
  await page.getByRole('heading',{name:'Finish setting up your account'}).waitFor();
  await page.getByLabel(/National ID number/).fill('FIXTURE-ID-03');
  await page.getByRole('button',{name:'Finish setup'}).click();
  await page.locator('#tenant-shell').waitFor();
  assert.equal(calls.find(c => c.path.endsWith('/register_tenant_account')).body.p_id_number,'FIXTURE-ID-03');
});

test('landlord prepares a lease worksheet for the selected tenancy entirely in the browser', async t => {
  const lease = {
    id:'44444444-4444-4444-8444-444444444444',landlord_id:user.id,status:'active',monthly_rent:1400,deposit_amount:800,
    start_date:'2026-01-01',end_date:'2027-01-01',tenant_id:'tenant-fixture',unit_id:'unit-fixture',
    tenants:{id:'tenant-fixture',full_name:'Synthetic Tenant'},
    units:{id:'unit-fixture',unit_number:'2A',property_id:'building-fixture',properties:{id:'building-fixture',name:'Synthetic Residence',city:'Test City'}}
  };
  const {page,visit,calls} = await journey(t,{session:session(),respond(call) {
    if (call.path.endsWith('/my_account_access_state')) return healthy('active');
    if (call.path === '/rest/v1/profiles') return healthy([{id:user.id,role:'landlord',full_name:'Fixture Landlord',country_id:country.id}]);
    if (call.path === '/rest/v1/landlord_subscriptions') return healthy([{status:'active',subscription_plan:'starter',expires_at:'2099-01-01'}]);
    if (call.path === '/rest/v1/leases') return healthy([lease]);
    return emptyDashboardReads(call);
  }});
  await page.setViewportSize({width:1366,height:900});
  await visit('client.html');
  await page.getByRole('button',{name:'Leases',exact:true}).first().click();
  await page.getByRole('button',{name:/Prepare lease details/i}).click();
  const draft = page.getByRole('textbox',{name:/editable lease worksheet/i});
  await draft.waitFor();
  const text = await draft.inputValue();
  assert.match(text,/LEASE PREPARATION WORKSHEET/);
  assert.match(text,/Synthetic Tenant/);
  assert.match(text,/Synthetic Residence/);
  assert.ok(!calls.some(c => c.path.includes('generate') || c.path.includes('draft')));
});

for (const state of ['expired','suspended']) {
  test('landlord sees the ' + state + ' screen and can still reach policies and account requests', async t => {
    const subscription = state === 'expired'
      ? {status:'active',subscription_plan:'starter',expires_at:'2000-01-01'}
      : {status:'active',subscription_plan:'free',access_suspended_at:'2026-01-01'};
    const {page,visit} = await journey(t,{session:session(),respond(call) {
      if (call.path === '/rest/v1/profiles') return healthy([{id:user.id,role:'landlord',full_name:'Fixture Landlord',country_id:country.id}]);
      if (call.path.endsWith('/my_account_access_state')) return healthy(state);
      if (call.path === '/rest/v1/landlord_subscriptions') return healthy([subscription]);
    }});
    await visit('client.html');
    await page.getByRole('heading',{name:state === 'expired' ? /^Subscription expired$/i : /^Account suspended$/i}).waitFor();
    assert.ok(await page.locator('a[href="privacy.html"]:visible').first().isVisible());
    assert.ok(await page.locator('a[href*="request=deletion"]:visible').first().isVisible());
  });
}

for (const role of ['landlord','tenant']) {
  test(role + ' can enquire about a closed country without starting an Auth signup', async t => {
    const closed = {id:'55555555-5555-4555-8555-555555555555',code:'JP',name:'Japan',currency_code:'JPY',signup_enabled:false};
    const {page,visit,calls} = await journey(t,{respond(call) {
      if (call.path.endsWith('/signup_markets')) return healthy([country,closed]);
    }});
    await visit(role + '-signup.html');
    await page.locator('form').getByLabel('Country').selectOption(closed.id);
    await page.getByText('Self-service signup is unavailable in this country.').waitFor();
    assert.ok(await page.locator('form [type=submit]').isDisabled());
    await page.getByRole('link',{name:'Ask about country availability'}).click();
    assert.equal(await page.locator('[name=enquiryType]').inputValue(),'Country availability');
    assert.equal(await page.locator('[name=country]').inputValue(),'Japan');
    assert.ok(!calls.some(c => c.path.startsWith('/auth/')));
  });
}

test('missing or withdrawn market status prevents signup before Auth receives credentials', async t => {
  let first = true;
  const {page,visit,calls} = await journey(t,{respond(call) {
    if (call.path.endsWith('/signup_market_enabled')) return first ? unavailable() : healthy(false);
  }});
  await visit('tenant-signup.html');
  await startTenant(page);
  await page.getByRole('alert').filter({hasText:/could not verify signup availability/i}).waitFor();
  first = false;
  await page.locator('form [type=submit]').click();
  await page.getByRole('alert').filter({hasText:/unavailable in this country/i}).waitFor();
  assert.ok(await page.locator('form [type=submit]').isDisabled());
  assert.ok(!calls.some(c => c.path.startsWith('/auth/')));
});

test('an older catalogue offers a country enquiry without starting registration', async t => {
  const {page,visit,calls} = await journey(t,{respond(call) {
    if (call.path.endsWith('/signup_markets')) return unavailable();
    if (call.path === '/rest/v1/countries') return healthy([{id:country.id,name:country.name,code:country.code}]);
  }});
  await visit('landlord-signup.html');
  await page.locator('form').getByLabel('Country').selectOption(country.id);
  assert.ok(await page.locator('form [type=submit]').isDisabled());
  await page.getByText('We could not verify which countries are open for signup.').waitFor();
  assert.ok(await page.getByRole('link',{name:'Ask about country availability'}).isVisible());
  assert.ok(!calls.some(c => c.path.startsWith('/auth/')));
});

test('super admin opens and closes a market without archiving it or changing recorded currency', async t => {
  let market = {...country,market_enabled_at:null,market_enabled_by:null};
  const {page,visit,calls} = await journey(t,{session:session(),respond(call) {
    if (call.path.endsWith('/my_account_access_state')) return healthy('active');
    if (call.path.endsWith('/admin_note_assignees')) return healthy([]);
    if (call.path === '/rest/v1/profiles' && call.url.searchParams.has('id')) return healthy([{id:user.id,role:'super_admin',full_name:'Fixture Operator',country_id:country.id}]);
    if (call.path === '/rest/v1/countries') {
      if (call.method === 'PATCH') { market = {...market,...call.body}; return healthy({id:market.id}); }
      return healthy([market]);
    }
    return emptyDashboardReads(call);
  }});
  await page.setViewportSize({width:1366,height:900});
  await visit('client.html');
  await page.getByRole('button',{name:'Open navigation'}).click();
  await page.getByRole('button',{name:'Landlords',exact:true}).first().click();
  const open = page.getByRole('button',{name:'Manage markets'});
  for (const expected of [true,false]) {
    await open.click();
    const select = page.getByRole('combobox',{name:'Country name'});
    await select.selectOption(market.id);
    const allow = page.getByRole('checkbox',{name:/Open self-service signup/});
    assert.equal(await allow.isChecked(),!expected);
    await allow.setChecked(expected);
    await page.getByRole('button',{name:'Save market'}).click();
    await select.waitFor({state:'hidden'});
    assert.equal(Boolean(market.market_enabled_at),expected);
    assert.equal(market.currency_code,'MYR');
    assert.ok(!('archived_at' in market));
  }
  assert.equal(calls.filter(c => c.method === 'PATCH').length,2);
});
