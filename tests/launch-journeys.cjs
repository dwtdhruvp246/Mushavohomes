// npm ci --ignore-scripts && npm run build && npx playwright install chromium
// npm run test:browser. Set MUSHAVO_TEST_CHROMIUM to use an existing local Chromium.
// No request leaves the synthetic site or reaches a hosted API.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { randomUUID } = require('node:crypto');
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
const newPassword = 'Tide desk rain!';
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

function session(ageSeconds = 0) {
  const now = Math.floor(Date.now() / 1000);
  const part = data => Buffer.from(JSON.stringify(data)).toString('base64url');
  const claims = {
    sub:user.id, role:'authenticated', aud:user.aud, session_id:randomUUID(),
    iat:now, exp:now + 3600, amr:[{method:'password',timestamp:now - ageSeconds}]
  };
  return {
    access_token:[part({alg:'HS256',typ:'JWT'}),part(claims),'Zml4dHVyZQ'].join('.'),
    refresh_token:'fixture-' + randomUUID(), token_type:'bearer', expires_in:3600, expires_at:claims.exp, user
  };
}

async function journey(t, options = {}) {
  const context = await browser.newContext({
    viewport:{width:390,height:844}, timezoneId:'Europe/London', serviceWorkers:'block',
    // Seed only once. Reloading after logout must never recreate the old session.
    storageState:options.session ? {cookies:[], origins:[{
      origin:site, localStorage:[{name:sessionKey,value:JSON.stringify(options.session)}]
    }]} : undefined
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
    if (response === undefined && call.path.endsWith('/rpc/billing_activate_due_access')) response = healthy(null);
    if (response === undefined && call.path.endsWith('/rpc/signup_market_enabled')) response = healthy(call.body.p_country_id === country.id);
    if (response === undefined) {
      unexpected.push(call.method + ' ' + call.path);
      response = unavailable();
    }
    if (response.offline) return route.abort('internetdisconnected');
    return route.fulfill({status:response.status, headers, contentType:'application/json', body:response.status === 204 ? '' : JSON.stringify(response.data)});
  });
  if (options.flash) {
    await context.addInitScript(flash => sessionStorage.setItem('mushavo_success', flash),options.flash);
  }
  t.after(async () => {
    await context.close();
    assert.deepEqual(unexpected, [], 'Unexpected outbound host, API or asset');
    assert.deepEqual(pageErrors, [], 'Uncaught page error');
  });
  return {page, visit: route => page.goto(site + '/' + route), calls};
}

test('worldwide free signup stays separate from Zimbabwe monthly quote enquiries', async t => {
  const plans = [
    {account_type:'landlord', plan_key:'free', plan_name:'Free', monthly_amount:0},
    {account_type:'landlord', plan_key:'growth', plan_name:'Landlord Growth', monthly_amount:10},
    {account_type:'ipm', plan_key:'pro', plan_name:'IPM Pro', monthly_amount:15},
    {account_type:'pmc', plan_key:'starter', plan_name:'PMC Starter', monthly_amount:30}
  ].map(p => ({country_code:'ZW', currency_code:'USD', public_active:true, ...p}));
  const {page,visit} = await journey(t,{respond: call => call.path === '/rest/v1/pricing_plans' ? healthy(plans) : undefined});
  await visit('pricing.html');
  assert.equal(await page.getByRole('button',{name:/yearly|annual/i}).count(),0);
  assert.equal(await page.locator('#countrySelect').count(),0);
  for (const role of ['Landlords','IPM','PMC']) {
    await page.getByRole('button',{name:role,exact:true}).click();
    const grid = page.locator('#pricingGrid');
    assert.match(await grid.innerText(), /\/mo|month/i);
    assert.doesNotMatch(await grid.innerText(), /MYR|RM[\d,.]+|\/yr/i);
    const destinations = await grid.getByRole('link').evaluateAll(links => links.map(a => new URL(a.href).pathname));
    assert.ok(destinations.includes('/contact.html'));
    assert.ok(destinations.every(path => ['/contact.html','/landlord-signup.html'].includes(path)));
    assert.equal(destinations.includes('/landlord-signup.html'),role === 'Landlords');
  }
});

test('the pricing page renders plan names as text and restricts paid links to enquiries', async t => {
  const plan = {country_code:'ZW', country_name:'Zimbabwe', currency_code:'USD', account_type:'landlord', plan_key:'growth',
    plan_name:'<b>Fixture Growth</b>', monthly_amount:10, yearly_amount:110, public_active:true,
    cta_label:'Unused remote action', cta_href:'tenant-signup.html'};
  const {page,visit} = await journey(t,{respond: call => call.path === '/rest/v1/pricing_plans'
    ? healthy([plan, {...plan, country_code:'MY',plan_name:'Other market'}, {...plan, public_active:false,plan_name:'Private draft'}])
    : undefined});
  await visit('pricing.html');
  const label = page.getByRole('heading',{name:plan.plan_name,exact:true});
  await label.waitFor();
  assert.equal(await label.locator('b').count(),0);
  assert.equal(await page.getByRole('heading',{name:/Other market|Private draft/}).count(),0);
  const card = page.getByRole('article').filter({has:label});
  assert.equal(await card.getByRole('link').evaluate(a => new URL(a.href).pathname), '/contact.html');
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

for (const [purpose,source] of [['privacy','privacy.html'],['deletion','privacy.html']]) {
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

test('a signed-out customer reviews a cancellation, retries it, and keeps a private dated receipt', async t => {
  const reference = '91d6d680-4253-4be0-a639-92cfb9344133';
  const received = '2026-12-11T10:31:00+00:00';
  const rpc = '/rest/v1/rpc/submit_cancellation_request';
  let available = false;
  const {page,visit,calls} = await journey(t,{respond(call) {
    if (call.path === rpc) return available ? healthy({reference,received_at:received,choice:call.body.p_choice}) : {offline:true};
  }});
  await visit('terms.html');
  await page.locator('a[href*="request=cancellation"]').first().click();
  const form = page.locator('#contactForm');
  await form.getByRole('textbox',{name:/^Email/}).fill(user.email);
  await form.getByRole('textbox',{name:/^Message/}).fill('Details for support only.');
  const review = form.locator('[type=submit]');
  await form.locator('[name=cancellationChoice][value=period_end]').check();
  await review.click();
  assert.equal(calls.filter(c => c.path === rpc).length,0);
  await page.locator('#editCancellation').click();
  await form.locator('[name=cancellationChoice][value=immediate]').check();
  await review.click();
  await review.click();
  await page.locator('#formStatus').filter({hasText:/could not|couldn.t|failed|unable/i}).waitFor();
  assert.equal(await form.getByRole('textbox',{name:/^Email/}).inputValue(),user.email);
  available = true;
  await review.click();
  const receipt = page.locator('#cancellationReceipt');
  await receipt.waitFor();
  assert.match(await receipt.innerText(),new RegExp(reference,'i'));
  assert.match(await page.locator('#receiptChoice').innerText(),/immediate/i);
  assert.ok(await page.locator('#receiptTimestamp').innerText());
  const downloadEvent = page.waitForEvent('download');
  await page.locator('#downloadReceipt').click();
  const download = await downloadEvent;
  const text = fs.readFileSync(await download.path(),'utf8');
  assert.match(text,new RegExp(reference,'i'));
  assert.match(text,/2026/);
  assert.doesNotMatch(text,/fixture@example|details for support/i);
  const submissions = calls.filter(c => c.path === rpc);
  assert.equal(submissions.length,2);
  assert.equal(submissions[0].body.p_request_key,submissions[1].body.p_request_key);
  assert.equal(submissions[1].body.p_choice,'immediate');
  assert.equal(submissions[1].body.p_email,user.email);
  assert.ok(!calls.some(c => /billing_|payments/.test(c.path)));
});

async function signIn(page, password) {
  const form = page.locator('form:visible');
  await form.getByLabel('Email',{exact:true}).fill(user.email);
  await form.getByLabel('Password',{exact:true}).fill(password);
  await form.getByRole('button',{name:'Sign in',exact:true}).click();
}

test('login preserves the one-time message and announces an invalid password', async t => {
  const flash = 'Fixture invitation accepted. Sign in to continue.';
  const {page,visit,calls} = await journey(t,{flash,respond(call) {
    if (call.path === '/auth/v1/token') return healthy({error_code:'invalid_credentials',msg:'Invalid login credentials'},400);
  }});
  await visit('client.html');
  await page.getByRole('status').getByText(flash).waitFor();
  assert.equal(calls.filter(c => c.path === '/rest/v1/countries').length,1);
  await signIn(page,'fixture-password');
  await page.getByRole('alert').getByText(/incorrect email or password/i).waitFor();
});

test('a provider rate limit pauses sign-in attempts for one minute and allows retry', async t => {
  let limited = true;
  const {page,visit,calls} = await journey(t,{respond(call) {
    if (call.path === '/auth/v1/token') return limited
      ? healthy({error_code:'over_request_rate_limit',msg:'Fixture provider detail'},429)
      : healthy({error_code:'invalid_credentials',msg:'Invalid login credentials'},400);
  }});
  await page.clock.install();
  await visit('client.html');
  await signIn(page,'older-secret');
  const alert = page.getByRole('alert');
  await alert.getByText(/too many sign-in attempts.*wait a minute/i).waitFor();
  limited = false;
  await page.getByRole('button',{name:'Sign in',exact:true}).click();
  await page.clock.fastForward(61000);
  await signIn(page,'older-secret');
  await alert.getByText(/incorrect email or password/i).waitFor();
  assert.equal(calls.filter(c => c.path === '/auth/v1/token').length,2);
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

async function fillSignup(page, name, countryId = country.id, password = newPassword) {
  const form = page.locator('form');
  await form.getByLabel('Full name').fill(name);
  await form.getByLabel('Country').selectOption(countryId);
  await form.getByLabel('Phone').fill('0005550102');
  await form.getByLabel('Email',{exact:true}).fill(user.email);
  await form.getByLabel('Password',{exact:true}).fill(password);
  await form.getByLabel('Confirm password').fill(password);
  const box = form.getByRole('checkbox');
  if (await box.count()) await box.check();
  return form;
}

for (const role of ['landlord','tenant']) {
  test(role + ' signup blocks passwords shorter than 15 characters before sending credentials', async t => {
    const {page,visit,calls} = await journey(t);
    await visit(role + '-signup.html');
    const form = await fillSignup(page,'Fixture Visitor',country.id,newPassword.slice(0,14));
    await form.locator('[type=submit]').click();
    assert.ok(await form.getByLabel('Password',{exact:true}).evaluate(el => el.validity.tooShort));
    assert.ok(!calls.some(c => c.path.startsWith('/auth/')));
  });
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
  await form.getByLabel('Confirm password').fill('different password');
  await form.locator('[type=submit]').click();
  await page.getByRole('alert').filter({hasText:/do not match/i}).waitFor();
  assert.equal(calls.filter(c => c.path === '/auth/v1/signup').length,0);
  await form.getByLabel('Confirm password').fill(newPassword);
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

function accountReads(call,role) {
  if (call.path.endsWith('/my_account_access_state')) return healthy('active');
  if (call.path.endsWith('/has_recent_sign_in')) return healthy(true);
  if (call.path === '/rest/v1/profiles' && call.method === 'GET' && call.url.searchParams.has('id')) {
    return healthy([{id:user.id,role,email:user.email,full_name:'Fixture Member',country_id:country.id}]);
  }
  if (role === 'super_admin') {
    if (call.path.endsWith('/admin_note_assignees') || call.path.endsWith('/admin_platform_cash_report')) return healthy([]);
    if (call.path.endsWith('/record_admin_activity')) return healthy(true);
  } else if (call.path === '/rest/v1/landlord_subscriptions') {
    return healthy([{status:'active',subscription_plan:'free'}]);
  }
  return emptyDashboardReads(call);
}

test('an existing account can use its shorter password and end only its other sessions', async t => {
  const active = session();
  const now = new Date().toISOString();
  const here = {is_current:true,device_label:'Current browser',created_at:now,last_active_at:now};
  const other = {...here,is_current:false,device_label:'Other browser'};
  let devices = [here,other];
  const {page,visit,calls} = await journey(t,{respond(call) {
    if (call.path === '/auth/v1/token') return healthy(active);
    if (call.path.endsWith('/my_active_sessions')) return healthy(devices);
    if (call.path === '/auth/v1/logout' && call.url.searchParams.get('scope') === 'others') {
      devices = [here];
      return healthy(null,204);
    }
    return accountReads(call,'landlord');
  }});
  await page.setViewportSize({width:1366,height:900});
  await visit('client.html');
  await signIn(page,'older-secret');
  await page.getByRole('button',{name:'Settings',exact:true}).first().click();
  await page.getByRole('button',{name:'Manage sessions'}).click();
  const dialog = page.getByRole('dialog',{name:'Signed-in devices'});
  await dialog.getByText('Other browser').waitFor();
  const endOthers = dialog.getByRole('button',{name:'Sign out other devices'});
  await endOthers.click();
  await dialog.getByRole('status').filter({hasText:'Other devices signed out.'}).waitFor();
  assert.equal(await dialog.getByText('Other browser').count(),0);
  assert.ok(await dialog.getByText(/This device/).isVisible());
  assert.ok(await endOthers.isDisabled());
  assert.equal(calls.filter(c => c.path.endsWith('/my_active_sessions')).length,2);
  assert.equal(calls.filter(c => c.path === '/auth/v1/logout').length,1);
  assert.equal(calls.find(c => c.path === '/auth/v1/token').body.password,'older-secret');
  assert.equal(await page.evaluate(k => JSON.parse(localStorage.getItem(k)).refresh_token,sessionKey),active.refresh_token);
});

async function checkAccessLoss(t, nextState) {
  let state = 'active';
  const {page,visit,calls} = await journey(t,{session:session(),respond(call) {
    if (call.path.endsWith('/my_account_access_state')) return healthy(state);
    if (call.path.endsWith('/billing_my_overview')) return healthy({quotes:[monthlyQuote]});
    if (call.path === '/auth/v1/logout') return healthy(null,204);
    return accountReads(call,'landlord');
  }});
  await page.setViewportSize({width:1366,height:900});
  await page.clock.install();
  await visit('client.html');
  await page.getByRole('button',{name:'My Account',exact:true}).first().click();
  await page.getByRole('button',{name:'Monthly billing',exact:true}).click();
  const dialog = page.getByRole('dialog',{name:'Monthly billing'});
  await dialog.locator('summary').filter({hasText:/^Quote · growth/}).click();
  assert.match(await dialog.innerText(),/Fixture Seller/);
  state = nextState;
  await page.clock.fastForward(31000);
  if (state === 'suspended') await page.getByRole('heading',{name:'Account suspended'}).waitFor();
  else await page.getByRole('button',{name:'Sign in',exact:true}).waitFor();
  assert.equal(await page.locator('dialog').filter({hasText:'Fixture Seller'}).count(),0);
  assert.equal(await page.getByText('Fixture Member').count(),0);
  if (state === 'suspended') await page.getByRole('button',{name:'Logout'}).click();
  await page.getByRole('button',{name:'Sign in',exact:true}).waitFor();
  await page.reload();
  await page.getByRole('button',{name:'Sign in',exact:true}).waitFor();
  assert.equal(await page.evaluate(k => localStorage.getItem(k),sessionKey),null);
  assert.equal(calls.filter(c => c.path === '/auth/v1/logout').length,1);
}

test('account suspension removes open private records and logout survives reload',t => checkAccessLoss(t,'suspended'));
test('a revoked session closes the billing dialog and returns to sign-in',t => checkAccessLoss(t,'session_expired'));

test('admin activity extends the session but 15 idle minutes remove private content', async t => {
  const {page,visit,calls} = await journey(t,{session:session(),respond(call) {
    if (call.path === '/auth/v1/logout') return healthy(null,204);
    return accountReads(call,'super_admin');
  }});
  await page.clock.install();
  await visit('client.html');
  const shell = page.locator('#super-admin-shell');
  await shell.waitFor();
  await page.clock.fastForward(14 * 60000);
  await page.getByRole('button',{name:'Open navigation'}).click();
  await page.clock.fastForward(2 * 60000);
  assert.ok(await shell.isVisible());
  assert.ok(calls.some(c => c.path.endsWith('/record_admin_activity')));
  await page.clock.fastForward(13 * 60000 + 1000);
  await page.getByRole('button',{name:'Sign in',exact:true}).waitFor();
  assert.equal(await shell.count(),0);
  assert.equal(await page.evaluate(k => localStorage.getItem(k),sessionKey),null);
});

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
  await signIn(page,newPassword);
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
    const {page,visit,calls} = await journey(t,{session:session(),respond(call) {
      if (call.path === '/rest/v1/profiles') return healthy([{id:user.id,role:'landlord',full_name:'Fixture Landlord',country_id:country.id}]);
      if (call.path.endsWith('/my_account_access_state')) return healthy(state);
      if (call.path === '/rest/v1/landlord_subscriptions') return healthy([subscription]);
    }});
    await visit('client.html');
    await page.getByRole('heading',{name:state === 'expired' ? /^Subscription expired$/i : /^Account suspended$/i}).waitFor();
    const activationIndex = calls.findIndex(c => c.path.endsWith('/billing_activate_due_access'));
    assert.ok(activationIndex >= 0 && activationIndex < calls.findIndex(c => c.path.endsWith('/my_account_access_state')));
    assert.ok(await page.locator('a[href="privacy.html"]:visible').first().isVisible());
    assert.ok(await page.locator('a[href*="request=deletion"]:visible').first().isVisible());
    assert.ok(await page.getByRole('button',{name:'Manage sessions'}).isVisible());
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

for (const role of ['landlord','tenant']) {
  test(role + ' can start free signup in a newly opened country without entering a billing flow', async t => {
    const open = {id:'55555555-5555-4555-8555-555555555555',code:'JP',name:'Japan',currency_code:'JPY',signup_enabled:true};
    const {page,visit,calls} = await journey(t,{respond(call) {
      if (call.path.endsWith('/signup_markets')) return healthy([country,open]);
      if (call.path.endsWith('/signup_market_enabled')) return healthy(call.body.p_country_id === open.id);
      if (call.path === '/auth/v1/signup') return healthy(user);
    }});
    await visit(role + '-signup.html');
    const form = await fillSignup(page,'Fixture Visitor',open.id);
    await form.locator('[type=submit]').click();
    await page.waitForURL('**/client.html');
    assert.equal(calls.find(c => c.path === '/auth/v1/signup').body.data.country_id,open.id);
    assert.ok(!calls.some(c => /billing_|platform_payments/.test(c.path)));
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
    if (call.path === '/rest/v1/countries') {
      if (call.method === 'PATCH') { market = {...market,...call.body}; return healthy({id:market.id}); }
      return healthy([market]);
    }
    return accountReads(call,'super_admin');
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

const billingPayerId = '56565656-5656-4565-8565-565656565656';
const zw = {...country, name:'Zimbabwe', code:'ZW', currency_code:'USD'};
const monthlyQuote = {
  id:'66666666-6666-4666-8666-666666666666', kind:'quote',
  plan:'growth', currency:'USD', recurring_amount:10, period_start:new Date().toISOString().slice(0,10),
  period_end:new Date(Date.now()+29*86400000).toISOString().slice(0,10),
  offer:{seller_name:'Fixture Seller',seller_address:'Fixture Address',seller_email:'seller@example.invalid',
    service_description:'Property workspace',tax_summary:'Tax included',payment_instructions:'Synthetic transfer instructions'},
  terms_version:'ZW-monthly-2026-12-11', issued_at:new Date().toISOString(), setup_milestones:[]
};

test('a payer can keep a quote and accept only after confirming identity, without triggering payment',async t => {
  const previous = session(11 * 60), fresh = session();
  let accepted = false, recent = false;
  const {page,visit,calls} = await journey(t,{session:previous,respond(call) {
    if (call.path.endsWith('/has_recent_sign_in')) return healthy(recent);
    if (call.path === '/auth/v1/token') {
      recent = call.body.email === user.email && call.body.password === 'older-secret';
      return recent ? healthy(fresh) : healthy({error_code:'invalid_credentials',msg:'Invalid login credentials'},400);
    }
    if (call.path === '/auth/v1/logout' && call.url.searchParams.get('scope') === 'local') return healthy(null,204);
    if (call.path === '/rest/v1/countries') return healthy([zw]);
    if (call.path.endsWith('/billing_my_overview')) return healthy({quotes:[{...monthlyQuote,accepted_at:accepted ? new Date().toISOString() : null}]});
    if (call.path.endsWith('/billing_accept_quote')) { accepted = true; return healthy(null); }
    return accountReads(call,'landlord');
  }});
  await page.setViewportSize({width:1366,height:900});
  await visit('client.html');
  await page.getByRole('button',{name:'My Account',exact:true}).first().click();
  await page.getByRole('button',{name:'Monthly billing',exact:true}).click();
  const dialog = page.getByRole('dialog',{name:'Monthly billing'});
  await dialog.locator('summary').filter({hasText:/^Quote · growth/}).click();
  assert.match(await dialog.innerText(),/USD 10\.00/);
  const downloaded = page.waitForEvent('download');
  await dialog.getByRole('button',{name:'Download billing document'}).click();
  const document = fs.readFileSync(await (await downloaded).path(),'utf8');
  assert.match(document,/Fixture Seller/);
  assert.match(document,/14 calendar days/);
  assert.match(document,/USD 10\.00/);
  await dialog.locator('summary').filter({hasText:/^Accept quote$/}).click();
  await dialog.getByRole('button',{name:'Accept quote'}).click();
  assert.equal(accepted,false);
  await dialog.getByRole('checkbox',{name:/I accept this amount/}).check();
  await dialog.getByRole('button',{name:'Accept quote'}).click();
  const identity = page.getByRole('dialog',{name:'Confirm your identity'});
  const currentPassword = identity.getByLabel('Current password');
  await currentPassword.fill('incorrect');
  await identity.getByRole('button',{name:'Confirm',exact:true}).click();
  await identity.getByText(/incorrect email or password/i).waitFor();
  assert.equal(accepted,false);
  await currentPassword.fill('older-secret');
  const [revoked] = await Promise.all([
    page.waitForRequest(req => req.method() === 'POST' && req.url().includes('/auth/v1/logout?scope=local')),
    identity.getByRole('button',{name:'Confirm',exact:true}).click()
  ]);
  await dialog.getByText('Acceptance recorded.',{exact:true}).waitFor();
  assert.equal(revoked.headers().authorization,'Bearer ' + previous.access_token);
  assert.equal(await page.evaluate(k => JSON.parse(localStorage.getItem(k)).refresh_token,sessionKey),fresh.refresh_token);
  assert.deepEqual(calls.filter(c => c.path.endsWith('/billing_accept_quote')).map(c => c.body),[{p_quote_id:monthlyQuote.id}]);
  assert.ok(!calls.some(c => c.path.includes('billing_record_payment') || c.path.includes('billing_admin_overview')));
});

test('a super admin records a verified refund once through the payer account', async t => {
  const refund = {id:'77777777-7777-4777-8777-777777777777',payment_id:'88888888-8888-4888-8888-888888888888',
    reason:'cancellation', amount:4, currency:'USD', due_on:'2027-01-01'};
  let recorded = false;
  const {page,visit,calls} = await journey(t,{session:session(),respond(call) {
    if (call.path === '/rest/v1/profiles' && call.url.searchParams.get('role') === 'eq.landlord') {
      return healthy([{id:billingPayerId,role:'landlord',email:'payer@example.invalid',full_name:'Monthly Payer',country_id:zw.id}]);
    }
    if (call.path === '/rest/v1/countries') return healthy([zw]);
    if (call.path.endsWith('/billing_admin_overview')) return healthy({quotes:[],refunds:[{...refund,returned_at: recorded ? '2026-12-19T10:00:00Z' : null}]});
    if (call.path.endsWith('/billing_record_refund')) { recorded = true; return healthy(null); }
    return accountReads(call,'super_admin');
  }});
  await page.setViewportSize({width:1366,height:900});
  await visit('client.html');
  await page.getByRole('button',{name:'Open navigation'}).click();
  await page.getByRole('button',{name:'Landlords',exact:true}).first().click();
  await page.getByRole('row').filter({hasText:'Monthly Payer'}).getByRole('button',{name:'Monthly billing'}).click();
  const dialog = page.getByRole('dialog',{name:'Monthly billing'});
  await dialog.locator('summary').filter({hasText:/^Refund · USD 4.00/}).click();
  await dialog.locator('summary').filter({hasText:'Record completed refund transfer'}).click();
  await dialog.getByLabel('Refund transfer reference').fill('FIXTURE-RETURN');
  await dialog.getByRole('button',{name:'Record completed refund transfer'}).click();
  assert.equal(recorded,false);
  await dialog.getByRole('checkbox',{name:/original payer/}).check();
  await dialog.getByRole('button',{name:'Record completed refund transfer'}).click();
  await dialog.getByText('Refund transfer recorded.',{exact:true}).waitFor();
  assert.deepEqual(calls.filter(c => c.path.endsWith('/billing_record_refund')).map(c => c.body),
    [{p_refund_id:refund.id,p_reference:'FIXTURE-RETURN'}]);
  assert.equal(calls.find(c => c.path.endsWith('/billing_admin_overview')).body.p_account_id,billingPayerId);
  await dialog.locator('summary').filter({hasText:/Refund · USD 4.00 · returned/}).click();
  assert.equal(await dialog.getByRole('button',{name:'Record completed refund transfer'}).count(),0);
});
