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
const siteHeaders = require('../scripts/test-support/site-headers.cjs')(root);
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
const newPassword = 'Tide 42!';
const mime = {'.html':'text/html', '.js':'application/javascript', '.css':'text/css', '.png':'image/png', '.woff2':'font/woff2', '.txt':'text/plain'};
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

// Use only isolated journey fixtures. Read actual rendered dimensions after transitions.
async function measureEditor(t, page, locator, label) {
  const original = page.viewportSize();
  const sizes = {};
  await locator.waitFor();
  for (const width of [320,360,390,768,1024,1366]) {
    const height = width < 768 ? 780 : 900;
    await page.setViewportSize({width,height});
    sizes[width] = await locator.evaluate(async node => {
      const box = node.closest('.fixed.inset-0 > section') || node;
      await Promise.allSettled(box.getAnimations({subtree:true})
        .filter(a=>a.effect.getTiming().iterations===1).map(a=>a.finished));
      const rect = box.getBoundingClientRect();
      return [Math.round(rect.width),Math.round(rect.height),Math.max(0,box.scrollWidth-box.clientWidth,
        Math.ceil(rect.right-innerWidth),Math.ceil(-rect.left))];
    });
  }
  await page.setViewportSize(original);
  t.diagnostic('UI5 '+label+' '+JSON.stringify(sizes));
  for (const [width,[w,h,overflow]] of Object.entries(sizes)) {
    assert.ok(w>0 && h>0 && overflow<=1,label+' at '+width+'px, overflow '+overflow);
    if (label==='Confirm') assert.ok(w<=448);
    if (label==='Invite QR') assert.ok(w<=384);
    if (label==='Add lease' && width>=768) assert.ok(h<=350,'Lease form at '+width);
    if (label.startsWith('Profile ') && width>=768) assert.ok(h<=190,'Profile at '+width);
    if (label.startsWith('Profile ') && width<768) assert.ok(h<=(label==='Profile tenant'?212:296),'Phone profile at '+width);
    if (label.startsWith('Legacy ') && !label.startsWith('Legacy open')) assert.ok(h<=180,'Closed editor at '+width);
  }
}

// Use the same temporary accounts and records across widths. Wait for responsive sorters
// and text to settle before reading each panel, then restore the journey's original size.
async function measureTenantPage(t,page,name,selector='#tenant-shell > section') {
  await measureLedger(t,page,page.locator(selector),name,'UI8');
}

async function measureLedger(t,page,section,name,phase='UI7') {
  const initial = page.viewportSize();
  await section.waitFor();
  const sizes = {};
  for (const width of [320,360,390,768,1024,1366]) {
    await page.setViewportSize({width,height:width<768?844:900});
    await page.evaluate(async ()=>{
      await document.fonts.ready;
      await new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve)));
    });
    const ready = section.filter({visible:true,hasNot:page.locator('[aria-busy=true]')});
    sizes[width] = await ready.evaluate(el=>{
      const box = el.getBoundingClientRect();
      return [Math.round(box.height), Math.max(0,el.scrollWidth-el.clientWidth,Math.ceil(-box.left),Math.ceil(box.right-innerWidth))];
    });
  }
  await page.setViewportSize(initial);
  t.diagnostic(phase+' '+name+' '+JSON.stringify(sizes));
  for (const [width,[height,overflow]] of Object.entries(sizes)) {
    assert.ok(height>0 && overflow<=1,name+' must fit at '+width+'px, overflow '+overflow);
  }
}

async function journey(t, options = {}) {
  const context = await browser.newContext({
    viewport:{width:390,height:844}, timezoneId:'Europe/London', serviceWorkers:'block', hasTouch:!!options.touch,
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
      return route.fulfill({path:file, headers:siteHeaders, contentType:mime[path.extname(file)] || 'application/octet-stream'});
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
    if (response === undefined && call.path.endsWith('/rpc/property_market_settings')) {
      response = healthy([{country_id:country.id,default_currency_code:'USD',multi_country:false}]);
    }
    if (response === undefined) {
      unexpected.push(call.method + ' ' + call.path);
      response = unavailable();
    }
    if (response.count !== undefined) {
      headers['access-control-expose-headers'] = 'Content-Range';
      headers['content-range'] = '*/'+response.count;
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
  const listing = {id:'33333333-3333-4333-8333-333333333333',country_id:country.id,country_name:country.name,title:'Fixture unit',public_area:'Fixture district',monthly_rent:1200,photo_paths:[],photo_urls:[],enquiries_enabled:true};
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
  assert.ok(await page.locator('#leadSubmitButton').isDisabled());
  assert.equal(calls.filter(c => c.path.endsWith('/submit_listing_lead')).at(-1).body.p_listing_id,listing.id);
  await page.keyboard.press('Escape');
  await dialog.waitFor({state:'hidden'});
  assert.ok(await trigger.evaluate(el => document.activeElement === el));
});

test('mobile enquiries validate contact details, preserve input on rate limits and flag duplicates', async t => {
  const listing={id:randomUUID(),country_id:country.id,country_name:country.name,title:'Test flat',
    monthly_rent:1200,photo_paths:[],enquiries_enabled:true};
  const errors=['MU802','MU803'];
  const {page,visit,calls}=await journey(t,{respond(call){
    if (call.path.endsWith('/get_public_unit_listings')) {
      if (!call.url.searchParams.has('select')) return healthy([listing]);
      const after=call.url.searchParams.getAll('country_id').some(x=>x.startsWith('gt.'));
      return healthy(after ? [] : [{country_id:country.id,country_name:country.name}]);
    }
    if (call.path.endsWith('/submit_listing_lead')) return healthy({code:errors.shift(),message:'Fixture error'},400);
  }});
  await visit('available-units.html');
  await page.selectOption('#countryFilter',country.id);
  await page.getByRole('button',{name:/request viewing/i}).click();
  await page.locator('#leadName').fill('Test applicant');
  await page.locator('#leadEmail').fill('visitor@example.invalid');
  await page.locator('#leadPhone').fill('123');
  const send=page.locator('#leadSubmitButton');
  await send.click();
  await page.getByText(/7 to 15 digits/).waitFor();
  assert.equal(calls.filter(c=>c.path.endsWith('/submit_listing_lead')).length,0);
  await page.locator('#leadPhone').fill('+263 771 000 123');
  await page.locator('#leadMessage').fill('Viewing request');
  await send.click();
  await page.getByText(/already received for this listing/).waitFor();
  await send.click();
  await page.getByText(/wait 10 minutes/).waitFor();
  assert.equal(await page.locator('#leadMessage').inputValue(),'Viewing request');
  assert.equal(calls.filter(c=>c.path.endsWith('/submit_listing_lead')).length,2);
  assert.equal(await page.evaluate(()=>document.documentElement.scrollWidth>innerWidth),false);
});

test('a visible listing without an enquiry recipient keeps its card and disables contact', async t => {
  const listing = {id:randomUUID(),country_id:country.id,country_name:country.name,title:'Managed flat',
    monthly_rent:900,photo_paths:[],photo_urls:[],enquiries_enabled:false};
  const {page,visit,calls} = await journey(t,{respond(call) {
    if (!call.path.endsWith('/get_public_unit_listings')) return;
    if (call.url.searchParams.has('select')) {
      const after = call.url.searchParams.getAll('country_id').some(x => x.startsWith('gt.'));
      return healthy(after ? [] : [{country_id:country.id,country_name:country.name}]);
    }
    return healthy([listing]);
  }});
  await visit('available-units.html');
  await page.selectOption('#countryFilter',country.id);
  const card = page.getByRole('article').filter({hasText:listing.title});
  await card.waitFor();
  await card.getByText('This listing is still visible. Enquiries are temporarily unavailable.',{exact:true}).waitFor();
  assert.ok(await card.getByRole('button',{name:'Enquiries unavailable',exact:true}).isDisabled());
  assert.equal(await card.getByRole('button',{name:/request viewing/i}).count(),0);
  assert.equal(await page.getByRole('dialog').count(),0);
  assert.equal(calls.some(call=>call.path.endsWith('/submit_listing_lead')),false);
});

for (const [purpose,source] of [['privacy','privacy.html'],['deletion','privacy.html']]) {
  test('signed-out ' + purpose + ' request keeps data on failure and succeeds on retry', async t => {
    let online = false;
    const {page,visit,calls} = await journey(t,{respond: c => c.path.endsWith('/rpc/submit_account_request') ? (online ? healthy(null) : {offline:true}) : undefined});
    await visit(source);
    if (source === 'privacy.html') assert.ok(await page.locator('article[lang="ms"]').isVisible());
    await page.locator('a[href*="request=' + purpose + '"]').first().click();
    // The contact page sets the request type after the form enters the DOM.
    await page.waitForURL(url => url.searchParams.get('request') === purpose,{waitUntil:'domcontentloaded'});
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
  await signIn(page,'legacy!');
  const alert = page.getByRole('alert');
  await alert.getByText(/too many sign-in attempts.*wait a minute/i).waitFor();
  limited = false;
  await page.getByRole('button',{name:'Sign in',exact:true}).click();
  await page.clock.fastForward(61000);
  await signIn(page,'legacy!');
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
  test(role + ' signup blocks passwords shorter than 8 characters before sending credentials', async t => {
    const {page,visit,calls} = await journey(t);
    await visit(role + '-signup.html');
    const form = await fillSignup(page,'Fixture Visitor',country.id,newPassword.slice(0,7));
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

test('the browser blocks unapproved inline code and permits languages and PDF generation', async t => {
  const {page,visit} = await journey(t);
  const response = await visit('client.html');
  assert.equal(response.headers()['x-frame-options'], 'DENY');
  assert.equal(response.headers()['x-content-type-options'], 'nosniff');
  assert.equal(response.headers()['referrer-policy'], 'no-referrer');
  await page.waitForFunction(() => window.MushavoI18n && window.jspdf);
  const result = await page.evaluate(() => {
    const script = document.createElement('script');
    script.textContent = 'window.unapprovedScriptRan = true';
    document.body.append(script);
    const languages = ['ms','zh','en'].map(language => {
      window.MushavoI18n.setLanguage(language);
      return document.documentElement.lang;
    });
    const pdf = new window.jspdf.jsPDF();
    pdf.text('Fictional receipt',10,10);
    return {blocked:!window.unapprovedScriptRan, languages, prefix:pdf.output().slice(0,5)};
  });
  assert.deepEqual(result, {blocked:true, languages:['ms','zh-CN','en'], prefix:'%PDF-'});
});

test('home motion follows the pointer while pricing links and preview hit areas stay still', async t => {
  const {page,visit} = await journey(t);
  await page.setViewportSize({width:1440,height:1080});
  await visit('index.html');
  await page.evaluate(() => document.fonts.ready);
  for (const selector of ['[data-magnet]', '[data-tilt]']) {
    const target = page.locator(selector).first();
    await target.scrollIntoViewIfNeeded();
    const box = await target.boundingBox();
    const rest = await target.evaluate(el => getComputedStyle(el.firstElementChild).transform);
    await target.hover({position:{x:24,y:24}});
    await page.waitForFunction(({selector,rest}) =>
      getComputedStyle(document.querySelector(selector).firstElementChild).transform !== rest, {selector,rest});
    assert.deepEqual(await target.boundingBox(),box);
    await page.mouse.move(1,1);
    await page.waitForFunction(({selector,rest}) =>
      getComputedStyle(document.querySelector(selector).firstElementChild).transform === rest, {selector,rest});
  }
  const panel = page.locator('[data-spotlight]').first();
  assert.equal(await panel.evaluate(el => getComputedStyle(el,'::before').opacity),'0');
  await panel.hover();
  await page.waitForFunction(() => Number(getComputedStyle(document.querySelector('[data-spotlight]'),'::before').opacity) > 0);
});

test('home motion reveals lower content once and returns keyboard users to the sticky header', async t => {
  const {page,visit} = await journey(t);
  await page.setViewportSize({width:1366,height:768});
  await visit('index.html');
  await page.evaluate(() => document.fonts.ready);
  const header = page.locator('body > header');
  const back = page.locator('#mh-back-top');
  const section = page.locator('[data-reveal]').last();
  const contentTop = () => page.locator('main').evaluate(el => Math.round(el.getBoundingClientRect().top + scrollY));
  const start = await contentTop();
  const initialHeight = (await header.boundingBox()).height;
  assert.ok(await back.isHidden());
  assert.equal(await section.evaluate(el => el.classList.contains('mh-revealed')),false);
  await section.evaluate(el => el.scrollIntoView({behavior:'instant',block:'center'}));
  await page.waitForFunction(height => document.querySelector('body > header.mh-scrolled')?.getBoundingClientRect().height < height,initialHeight);
  await page.waitForFunction(() => [...document.querySelectorAll('[data-reveal]')].at(-1).classList.contains('mh-revealed'));
  assert.equal((await header.boundingBox()).y,0);
  assert.equal(await contentTop(),start);
  await back.waitFor();
  assert.equal(await back.getAttribute('aria-label'),'Back to top');
  await back.press('Enter');
  await page.waitForFunction(height => scrollY === 0 && document.activeElement.matches('body > header:not(.mh-scrolled)') &&
    document.activeElement.getBoundingClientRect().height === height,initialHeight);
  await back.waitFor({state:'hidden'});
  assert.equal(await contentTop(),start);
  assert.ok(await section.evaluate(el => el.classList.contains('mh-revealed')));
});

test('home motion honours reduced motion and keeps the translated return control usable at 320px', async t => {
  const {page,visit} = await journey(t);
  await page.emulateMedia({reducedMotion:'reduce'});
  await page.setViewportSize({width:320,height:640});
  await visit('index.html');
  await page.selectOption('header select','ms');
  await page.evaluate(() => document.fonts.ready);
  assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
  assert.equal(await page.evaluate(() => getComputedStyle(document.documentElement).scrollBehavior),'auto');
  await page.evaluate(() => scrollTo(0, document.body.scrollHeight));
  const back = page.locator('#mh-back-top');
  await back.waitFor();
  assert.equal(await back.getAttribute('aria-label'),'Kembali ke atas');
  assert.ok(await page.locator('[data-reveal]').last().evaluate(el => getComputedStyle(el).opacity === '1'));
  await back.click();
  assert.equal(await page.evaluate(() => scrollY),0);
});

test('the mobile return control clears footer links and the release notice without an install banner', async t => {
  const {page,visit} = await journey(t, {respond: call =>
    call.path.endsWith('/get_public_unit_listings') ? healthy([]) : undefined});
  await page.setViewportSize({width:320,height:640});
  await visit('available-units.html');
  const back = page.locator('#mh-back-top');
  await page.locator('#status').waitFor();
  await page.evaluate(() => scrollTo(0,document.body.scrollHeight));
  await back.waitFor();
  await page.waitForFunction(() => !document.querySelector('#mh-back-top').getAnimations().length);
  assert.ok(await page.evaluate(() => {
    const b = document.querySelector('#mh-back-top').getBoundingClientRect();
    return [...document.querySelectorAll('footer a')].every(link => {
      const r = link.getBoundingClientRect();
      return r.right <= b.left || r.bottom <= b.top;
    });
  }));
  assert.ok(await page.evaluate(() => dispatchEvent(new Event('beforeinstallprompt', {cancelable:true}))));
  assert.equal(await page.getByRole('region', {name:'Install Mushavo Homes'}).count(), 0);
  await page.locator('#menuButton').click();
  assert.ok(await back.isHidden());
  await page.keyboard.press('Escape');
  await back.waitFor();
  await page.route('**/version.json', route => route.fulfill({json:{version:randomUUID()}}));
  await page.evaluate(() => dispatchEvent(new Event('online')));
  await page.locator('#mushavo-update').waitFor();
  assert.ok(await back.isHidden());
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
    // The accessibility harness runs through Playwright, outside the page's scripts.
    await page.evaluate(fs.readFileSync(require.resolve('axe-core/axe.min.js'),'utf8'));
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
  await signIn(page,'legacy!');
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
  assert.equal(calls.find(c => c.path === '/auth/v1/token').body.password,'legacy!');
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

async function landlordMarkets(t, role = 'super_admin') {
  const empty = {...country, market_enabled_at:'2026-01-01'};
  const first = {id:randomUUID(), name:'Zimbabwe', code:'ZW', currency_code:'USD'};
  const second = {id:randomUUID(), name:'Botswana', code:'BW', currency_code:'BWP'};
  const markets = [empty, first, second];
  const owners = [first, second, second].map((market, i) => ({
    id:randomUUID(), role:'landlord', full_name:'Owner ' + i, email:'owner' + i + '@example.invalid',
    country_id:market.id, created_at:'2026-01-01'
  }));
  const {page,visit} = await journey(t,{session:session(),respond(call) {
    if (call.path === '/rest/v1/countries') return healthy(markets);
    if (call.path === '/rest/v1/profiles' && call.url.searchParams.get('role') === 'eq.landlord') return healthy(owners);
    if (call.path === '/rest/v1/admin_staff_country_assignments') return healthy([{country_id:first.id,staff_profile_id:user.id}]);
    if (call.path === '/rest/v1/profiles' && call.url.searchParams.has('id')) return accountReads(call,role);
    return accountReads(call,'super_admin');
  }});
  await visit('client.html');
  const go = async name => {
    await page.getByRole('button',{name:'Open navigation'}).click();
    await page.getByRole('button',{name,exact:true}).first().click();
  };
  await go('Landlords');
  const section = page.locator('#super-admin-landlord-management');
  await section.getByRole('button',{name:/Zimbabwe/}).waitFor();
  return {page,section,go,owners};
}

test('landlord country cards hide empty markets without losing first invitations or Finance countries', async t => {
  const {page,section,go,owners} = await landlordMarkets(t);
  const card = name => section.getByRole('button',{name});
  assert.equal(await card(/Malaysia/).count(),0);
  await card(/Zimbabwe.*1 landlord/).click();
  assert.equal(await section.locator('tbody tr').count(),1);
  await card(/Botswana.*2 landlords/).click();
  assert.equal(await section.locator('tbody tr').count(),2);
  await card(/All countries/).click();
  assert.equal(await section.locator('tbody tr').count(),3);
  await card('Add Landlord').click();
  const countries = page.locator('select[x-model="admin.addForm.countryId"]');
  await countries.selectOption({label:'Malaysia'});
  assert.equal(await countries.inputValue(),country.id);
  await page.getByRole('button',{name:'Close modal'}).click();
  await go('Finance');
  await page.locator('#super-admin-finance').getByRole('button',{name:/Malaysia/}).click();
  await go('Landlords');
  await section.getByRole('heading',{name:'Landlords',exact:true}).waitFor();
  assert.equal(await section.locator('tbody tr').count(),3);
  owners.length = 0;
  await card('Refresh').click();
  await section.getByText('No landlords yet.').waitFor();
  assert.equal(await card(/Zimbabwe|Botswana|Malaysia/).count(),0);
  await card('Add Landlord').click();
  await countries.waitFor();
});

test('staff landlord country cards select a populated assigned market and keep other markets private', async t => {
  const {page,section} = await landlordMarkets(t,'admin_staff');
  await section.getByRole('heading',{name:'Landlords - Zimbabwe'}).waitFor();
  assert.equal(await section.getByRole('button',{name:/Botswana|Malaysia|All countries/}).count(),0);
  assert.equal(await section.locator('tbody tr').count(),1);
  await section.getByRole('button',{name:'Add Landlord'}).click();
  const countries = page.locator('select[x-model="admin.addForm.countryId"]');
  await countries.waitFor();
  assert.deepEqual(await countries.locator('option').allTextContents(),['Select country','Malaysia','Zimbabwe']);
  assert.equal(await countries.locator('option:checked').textContent(),'Zimbabwe');
});

test('admin navigation stays open when a pending refresh finishes', async t => {
  const {page,visit} = await journey(t,{session:session(),respond:call=>accountReads(call,'super_admin')});
  await visit('client.html');
  await page.locator('#super-admin-dashboard').waitFor();
  const release = Promise.withResolvers();
  const countries = api.origin + '/rest/v1/countries?*';
  await page.route(countries, async route => {
    await release.promise;
    return route.fallback();
  });
  const blocked = page.waitForRequest(countries);
  const refresh = page.locator('[x-data="mushavoApp()"]').evaluate(el => Alpine.$data(el).refreshCurrentPagePreservingView());
  const staff = page.getByRole('navigation').getByRole('button',{name:'Staff',exact:true});
  try {
    await blocked;
    await page.getByRole('button',{name:'Open navigation'}).click();
    await staff.waitFor();
  } finally {
    release.resolve();
    await refresh;
  }
  assert.ok(await staff.isVisible());
});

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

test('tenant signup retries a rejected completion without a second Auth account or any identity number', async t => {
  let accepts = false;
  const {page,visit,calls} = await journey(t,{respond(call) {
    if (call.path === '/auth/v1/signup') return healthy(session());
    if (call.path.endsWith('/register_tenant_account')) return accepts ? healthy(null) : unavailable();
    if (call.path === '/auth/v1/logout') return healthy(null,204);
  }});
  await visit('tenant-signup.html');
  await startTenant(page);
  await page.getByRole('alert').filter({hasText:/check|could not|support/i}).waitFor();
  assert.equal(await page.getByLabel(/national id/i).count(),0);
  accepts = true;
  await page.getByRole('button',{name:'Finish tenant setup'}).click();
  await page.waitForURL('**/client.html');
  assert.ok(!('id_number' in calls.find(c => c.path === '/auth/v1/signup').body.data));
  assert.ok(!calls.some(c => c.path.includes('identity_exists')));
  const registrations = calls.filter(c => c.path.endsWith('/register_tenant_account'));
  assert.equal(registrations.length,2);
  assert.equal(calls.filter(c => c.path === '/auth/v1/signup').length,1);
  for (const registration of registrations) {
    assert.deepEqual(registration.body,{p_full_name:'Fixture Tenant',p_phone:'0005550102',p_country_id:country.id});
  }
  assert.equal(calls.find(c => c.path === '/auth/v1/logout').url.searchParams.get('scope'),'local');
});

async function verifyTenantSignup(t, legacy) {
  let complete = false;
  const metadata = {mushavo_signup:'tenant_direct',full_name:'Fixture Tenant',country_id:country.id,phone:'0005550102'};
  const verifiedUser = {...user,user_metadata:metadata};
  const {page,visit,calls} = await journey(t,{respond(call) {
    if (call.path.endsWith('/my_account_access_state')) return healthy(complete ? 'active' : 'onboarding');
    if (call.path === '/auth/v1/signup') return healthy(verifiedUser);
    if (call.path === '/auth/v1/token') return healthy({...session(),user:{...verifiedUser,
      user_metadata:legacy ? {...metadata,id_number:'FIXTURE-LEGACY-ID'} : metadata}});
    if (call.path.endsWith('/get_current_profile') || call.path.endsWith('/tenant_landlord_relationships')) return healthy([]);
    if (call.path.endsWith('/link_current_tenant_account')) return healthy(null);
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
  assert.equal(await page.getByLabel(/national id/i).count(),0);
  assert.ok(!calls.some(c => c.path.endsWith('/register_tenant_account')), 'legacy metadata must not bypass setup');
  await page.getByRole('button',{name:'Finish setup'}).click();
  await page.locator('#tenant-shell').waitFor();
  assert.deepEqual(calls.filter(c => c.path.endsWith('/register_tenant_account')).map(c => c.body),[
    {p_full_name:metadata.full_name,p_phone:metadata.phone,p_country_id:country.id}
  ]);
  for (const call of calls) {
    assert.doesNotMatch(call.url.searchParams.toString() + JSON.stringify(call.body),/id_number|FIXTURE-LEGACY-ID/i);
  }
}

test('verified tenants can finish setup with name, phone and country', t => verifyTenantSignup(t,false));
test('a legacy identity number is ignored when completing tenant setup', t => verifyTenantSignup(t,true));

for (const returning of [false,true]) {
  test((returning ? 'returning' : 'new') + ' tenants accept an invitation with phone and no identity number', async t => {
    const token = 'fixture-tenant-invite';
    const {page,visit,calls} = await journey(t,{respond(call) {
      if (call.path.endsWith('/validate_invite_token')) {
        return healthy([{role:'tenant',email:user.email,metadata:{full_name:'Fixture Tenant'}}]);
      }
      if (call.path === (returning ? '/auth/v1/token' : '/auth/v1/signup')) return healthy(session());
      if (call.path.endsWith('/accept_profile_invitation')) return healthy(null);
      if (call.path === '/auth/v1/logout') return healthy(null,204);
    }});
    await visit('client.html#invite=' + token);
    const form = page.locator('#invite-flow-shell form');
    await form.waitFor();
    assert.equal(await form.getByLabel(/national id/i).count(),0);
    assert.equal(await form.getByLabel('Full name').inputValue(),'Fixture Tenant');
    assert.ok(await form.getByLabel('Phone').evaluate(el => el.required));
    await form.getByLabel('Phone').fill('0005550102');
    if (returning) {
      await form.getByRole('checkbox').check();
      await form.getByLabel('Current password').fill('legacy!');
    } else {
      await form.getByLabel('Password',{exact:true}).fill(newPassword);
      await form.getByLabel('Confirm password').fill(newPassword);
    }
    await form.locator('[type=submit]').click();
    await page.getByRole('status').filter({hasText:/invitation accepted/i}).waitFor();
    assert.deepEqual(calls.find(c => c.path.endsWith('/accept_profile_invitation')).body,
      {p_token:token,p_full_name:'Fixture Tenant',p_phone:'0005550102'});
    assert.equal(calls.find(c => c.path === '/auth/v1/logout').url.searchParams.get('scope'),'local');
  });
}

test('tenant drafts, files, rent and submissions stay with the selected lease across repeated updates', async t => {
  const tenants = ['North', 'South'].map(name => ({
    id:randomUUID(), profile_id:user.id, landlord_id:randomUUID(), invite_accepted:true, full_name:'Fixture Tenant',
    owner:name + ' Rentals'
  }));
  const leases = [0, 1, 0].map((n,i) => ({
    id:randomUUID(), tenant_id:tenants[n].id, landlord_id:tenants[n].landlord_id, unit_id:randomUUID(), status:'active',
    units:{unit_number:String(i+1),properties:{name:'Building '+(i+1)}}, monthly_rent:500-i*100,
    start_date:'2025-01-01', end_date:'2028-01-01'
  }));
  const writes = [];
  let fail = false;
  const {page, visit} = await journey(t,{session:session(),respond(call) {
    const name = call.path.split('/').at(-1);
    if (name === 'tenants') return healthy(tenants);
    if (name === 'leases') return healthy(leases);
    if (name === 'tenant_landlord_relationships') return healthy(tenants.map(row => ({
      tenant_id:row.id, landlord_id:row.landlord_id, landlord_name:row.owner
    })));
    if (name === 'tenant_unit_contacts') return healthy([]);
    if (['get_active_rent_periods','get_payment_form_rent_periods'].includes(name)) {
      if (call.url.searchParams.get('offset') !== '0') return healthy([]);
      const index = leases.findIndex(row => row.id === call.body.p_lease_id);
      const start = '2025-0'+(index+1)+'-01';
      return healthy([{lease_id:leases[index].id,period_start:start,due_date:start,
        charged:leases[index].monthly_rent,verified_paid:100,submitted:0}]);
    }
    if (name === 'maintenance_requests' && fail) return healthy({message:'Fixture failure'},400);
    if (['payment_submissions','maintenance_requests'].includes(name)) {
      if (call.method === 'GET') return healthy(writes.filter(row => row.table === name));
      const row = {...call.body, table:name, id:call.body.id || randomUUID()};
      writes.push(row);
      return healthy(row,201);
    }
    return accountReads(call,'tenant');
  }});
  await visit('client.html');
  const picker = page.locator('#tenant-lease');
  const button = name => page.getByRole('button',{name, exact:true}).first();
  const app = page.locator('[x-data="mushavoApp()"]');
  const refresh = () => app.evaluate(el => Alpine.$data(el).refreshCurrentPagePreservingView());
  const waitReady = () => page.locator('#tenant-lease:enabled').waitFor();
  const choose = async index => {
    await picker.selectOption(leases[index].id);
    await waitReady();
    assert.equal(await picker.inputValue(),leases[index].id);
  };
  await waitReady();
  assert.equal(await picker.inputValue(),leases[0].id);
  assert.match(await picker.innerText(), /South Rentals.*Building 2.*Unit 2/);
  assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth));
  const releaseLease = Promise.withResolvers();
  await page.route(api.origin+'/rest/v1/rpc/get_active_rent_periods**',async route=>{
    await releaseLease.promise;
    return route.fallback();
  });
  try {
    await picker.selectOption(leases[1].id);
    await page.locator('[data-home-switcher] [role=status]').filter({hasText:'Loading lease'}).waitFor();
    assert.equal(await picker.isDisabled(),true);
    assert.equal(await picker.inputValue(),leases[0].id);
  } finally {
    releaseLease.resolve();
  }
  await waitReady();
  assert.equal(await picker.inputValue(),leases[1].id);
  assert.equal(await app.evaluate(el => Alpine.$data(el).tenant.rentBalance),300);
  await page.getByText('South Rentals',{exact:true}).waitFor();
  await page.locator('[data-home-switcher] [role="status"]').filter({hasText:/Building 2.*Unit 2/}).waitFor();
  await page.setViewportSize({width:768,height:900});
  const subtitle = page.locator('[data-tenant-home] [x-text="tenantHomeSubtitle()"]');
  await subtitle.filter({hasText:/Building 2.*Unit 2/}).waitFor();
  await choose(0);
  await subtitle.filter({hasText:/Building 1.*Unit 1/}).waitFor();
  const tenantDetails = page.locator('[data-tenant-details]');
  await measureLedger(t,page,tenantDetails,'Tenant details');
  assert.match(await tenantDetails.innerText(),/2025.*2028/);
  const homeBalance = await page.locator('[data-rent-summary] [x-text="tenantBalanceLabel()"]').innerText();
  assert.match(homeBalance,/400[.,]00/);
  await measureTenantPage(t,page,'Header','#tenant-shell > header');
  await measureTenantPage(t,page,'Lease switcher','[data-home-switcher]');
  await measureTenantPage(t,page,'Home');
  await page.getByRole('heading',{name:'No inspection records yet.',exact:true}).waitFor();
  await page.getByRole('heading',{name:'No maintenance requests.',exact:true}).waitFor();
  assert.equal(await page.locator('[data-review-link]').count(),0);
  await page.setViewportSize({width:1366,height:900});
  const header = page.locator('#tenant-shell > header');
  assert.ok(await header.evaluate(el=>el.getBoundingClientRect().height<90));
  const leaseFields = tenantDetails.locator('article:last-child dl > div');
  const tops = await leaseFields.evaluateAll(nodes=>nodes.map(node=>node.getBoundingClientRect().top));
  assert.ok(tops.length >= 2 && tops[0]===tops[1],'Status and Deposit share a baseline');
  await button('Submit Payment').click();
  await page.locator('[data-tenant-editor=paymentEditor] form').waitFor();
  await waitReady();
  await button('Home').click();
  await waitReady();
  await button('Payments').click();
  const ref = page.locator('[x-model\\.trim="tenant.paymentForm.reference"]');
  const amount = page.locator('[x-model\\.number="tenant.paymentForm.amount"]');
  const file = page.locator('[x-ref="tenantPaymentProofInput"]');
  const payment = page.locator('[data-tenant-editor=paymentEditor]');
  const repairs = page.locator('[data-tenant-editor=repairEditor]');
  await payment.waitFor();
  assert.equal(await amount.isVisible(),false);
  const tenantPayments = page.locator('[data-tenant-payments]');
  await measureLedger(t,page,tenantPayments,'Tenant payments');
  const due = tenantPayments.locator('[data-tenant-due]');
  await due.filter({hasText:homeBalance}).waitFor();
  await tenantPayments.getByText('No payment submissions.',{exact:true}).waitFor();
  await tenantPayments.getByText('No verified payments.',{exact:true}).waitFor();
  await measureTenantPage(t,page,'Payments');
  const period = tenantPayments.locator('[data-rent-period]');
  await period.filter({hasText:/January 2025/}).waitFor();
  await payment.locator('summary').click();
  await measureEditor(t,page,payment,'Tenant payment');
  await page.waitForFunction(() => document.querySelector('#tenant-shell input[type=number]')?.value === '400');
  await amount.fill('145');
  await ref.fill('Draft ABC123');
  await file.setInputFiles({name:'draft.pdf',mimeType:'application/pdf',buffer:Buffer.from('%PDF-1.4')});
  await payment.locator('summary').click();
  assert.equal(await file.isVisible(),false);
  await period.filter({hasText:/January 2025/}).waitFor();
  await payment.locator('summary').click();
  assert.equal(await file.evaluate(el=>el.files[0].name),'draft.pdf');
  assert.equal(await ref.inputValue(),'Draft ABC123');
  await app.evaluate(el => Alpine.$data(el).handleRealtimeChange({table:'payments',eventType:'UPDATE'}));
  await page.waitForFunction(() => {
    const state = Alpine.$data(document.querySelector('[x-data="mushavoApp()"]'));
    return state.tenant.paymentForm.scheduleRequest >= 2 && !state.realtimeRefreshInProgress;
  });
  await refresh();
  await choose(2);
  await due.filter({hasText:/200[.,]00/}).waitFor();
  assert.doesNotMatch(await due.innerText(),/400[.,]00/);
  assert.equal(await amount.inputValue(),'200');
  assert.equal(await ref.inputValue(),'');
  assert.equal(await file.evaluate(el => el.files.length),0);
  await ref.fill('Lease 3');
  await choose(1);
  assert.equal(await amount.inputValue(),'300');
  await button('Maintenance').click();
  const desc = page.locator('#tenant-shell textarea');
  const photo = page.locator('[x-ref="tenantMaintenancePhotoInput"]');
  await repairs.waitFor();
  assert.equal(await desc.isVisible(),false);
  await repairs.locator('summary').click();
  await measureEditor(t,page,repairs,'Tenant maintenance');
  await desc.fill('Repair in unit 2');
  await photo.setInputFiles({name:'tap.png',mimeType:'image/png',buffer:Buffer.from('fixture')});
  await refresh();
  await choose(0);
  assert.equal(await desc.inputValue(),'');
  await button('Home').click();
  await button('Submit Payment').click();
  await payment.locator('form').waitFor();
  await waitReady();
  await button('Home').click();
  await button('New Maintenance Request').click();
  await repairs.locator('form').waitFor();
  await waitReady();
  await button('Payments').click();
  await refresh();
  assert.equal(await amount.inputValue(),'145');
  assert.equal(await ref.inputValue(),'Draft ABC123');
  assert.equal(await file.evaluate(el => el.files[0].name),'draft.pdf');
  fail = true;
  await picker.selectOption(leases[1].id);
  await waitReady();
  assert.equal(await picker.inputValue(),leases[0].id);
  assert.equal(await amount.inputValue(),'145');
  fail = false;
  await file.setInputFiles([]);
  await button('Submit Payment').click();
  await waitReady();
  await choose(2);
  assert.equal(await ref.inputValue(),'Lease 3');
  await button('Submit Payment').click();
  await waitReady();
  await choose(1);
  await button('Maintenance').click();
  await refresh();
  await repairs.locator('form').waitFor();
  assert.equal(await desc.inputValue(),'Repair in unit 2');
  assert.equal(await photo.evaluate(el => el.files[0].name),'tap.png');
  await photo.setInputFiles([]);
  await button('Submit Request').click();
  await waitReady();
  assert.deepEqual(writes.slice(0,2).map(row => [row.lease_id,row.tenant_id,row.amount_claimed,row.rent_period_start,row.reference_note]),[
    [leases[0].id,tenants[0].id,145,'2025-01-01','Draft ABC123'],
    [leases[2].id,tenants[0].id,200,'2025-03-01','Lease 3']
  ]);
  assert.equal(writes.length,3);
  assert.deepEqual([writes[2].lease_id,writes[2].unit_id,writes[2].landlord_id,writes[2].description],
    [leases[1].id,leases[1].unit_id,tenants[1].landlord_id,'Repair in unit 2']);
  await page.reload();
  await waitReady();
  assert.equal(await picker.inputValue(),leases[1].id);
  assert.equal(await desc.inputValue(),'');
  await page.getByText('Repair in unit 2',{exact:true}).waitFor();
  await measureTenantPage(t,page,'Maintenance');
  const repairRows = page.locator('[data-tenant-requests] [data-repair-row]');
  assert.equal(await repairRows.count(),1);
  assert.match(await repairRows.innerText(),/Repair in unit 2/);
});

test('tenant sees one lease, prioritised repairs and missing files only for their own account',async t=>{
  const tenant = {id:randomUUID(),landlord_id:randomUUID(),profile_id:user.id,invite_accepted:true,full_name:'Test Resident'};
  const lease = {id:randomUUID(),landlord_id:tenant.landlord_id,tenant_id:tenant.id,unit_id:randomUUID(),status:'active',
    units:{unit_number:'A-12',properties:{name:'Green Court'}},monthly_rent:500,start_date:'2025-01-01',end_date:'2099-01-01'};
  const repair = (description,status,day,submitted_by_profile_id)=>({id:randomUUID(),landlord_id:lease.landlord_id,
    lease_id:lease.id,unit_id:lease.unit_id,submitted_by_profile_id,description,priority:'medium',status,created_at:'2026-01-0'+day});
  const mine = {...repair('Door latch','open',1,user.id),photo_name:'door.png'};
  const rows = [repair('Window','resolved',3,user.id),
    {...repair('Tap','in_progress',2,randomUUID()),photo_name:'other.png'},mine];
  const proof = {id:randomUUID(),tenant_id:tenant.id,lease_id:lease.id,payment_date:'2026-01-02',payment_method:'cash',
    amount_claimed:200,currency_code:'USD',proof_image_name:'sample.pdf',status:'pending'};
  let linked = false;
  const {page,visit,calls} = await journey(t,{session:session(),respond(call){
    const name = call.path.split('/').pop();
    if (name==='tenants') return healthy([tenant]);
    if (name==='leases') return healthy(linked ? [lease] : []);
    if (name==='tenant_landlord_relationships') return healthy([{landlord_id:lease.landlord_id,landlord_name:'Green Rentals'}]);
    if (name==='tenant_unit_contacts') return healthy([]);
    if (name==='maintenance_requests' && call.method==='GET') return healthy(rows);
    if (name==='payment_submissions' && call.method==='GET') return healthy([proof]);
    if (name==='attach_maintenance_photo') {
      mine.photo_path = call.body.p_path;
      return healthy(null);
    }
    return accountReads(call,'tenant');
  }});
  const headers = {'access-control-allow-origin':site,'access-control-allow-headers':'*','access-control-allow-methods':'POST,OPTIONS'};
  await page.route(api.origin+'/storage/v1/**',route=>route.request().method()==='OPTIONS' ? route.fulfill({status:204,headers})
    : route.fulfill({status:200,headers,json:{Key:'fixture',Id:'fixture'}}));
  const button = name=>page.getByRole('button',{name,exact:true}).first();
  await visit('client.html');
  const home = page.locator('[data-tenant-home]');
  await home.getByText('No active lease is linked yet.',{exact:true}).waitFor();
  assert.equal(await home.locator('[data-rent-summary]:visible,[data-tenant-details]:visible,[data-tenant-actions]:visible').count(),0);
  linked = true;
  await home.getByRole('button',{name:'Refresh',exact:true}).first().click();
  await home.getByText('Green Rentals',{exact:true}).waitFor();
  await page.setViewportSize({width:1366,height:900});
  await button('Maintenance').click();
  const repairs = page.locator('[data-tenant-repairs]');
  const list = repairs.locator('[data-repair-row]');
  const context = page.locator('[data-tenant-switcher] [role=status]');
  await context.filter({hasText:/Green Rentals.*Green Court.*A-12/}).waitFor();
  assert.equal(await page.locator('#tenant-lease').isVisible(),false);
  await list.filter({hasText:'Door latch'}).waitFor();
  assert.match(await repairs.locator('[data-repair-count]').innerText(),/\b2\b/);
  assert.deepEqual((await list.allInnerTexts()).map(text=>text.match(/Door latch|Tap|Window/)?.[0]),['Door latch','Tap','Window']);
  assert.equal(await list.getByRole('button',{name:'Retry photo upload'}).count(),1);
  assert.equal(await repairs.locator('textarea').isVisible(),false);
  await page.setViewportSize({width:320,height:844});
  assert.ok(await repairs.evaluate(el=>el.scrollWidth<=el.clientWidth+1));
  const door = list.filter({hasText:'Door latch'});
  await door.locator('input[type=file]').setInputFiles({name:'door.png',mimeType:'image/png',buffer:Buffer.from('89504e470d0a1a0a','hex')});
  await door.getByRole('button',{name:'Retry photo upload'}).click();
  await door.getByRole('button',{name:'View photo'}).waitFor();
  assert.deepEqual(calls.filter(c=>c.path.endsWith('/attach_maintenance_photo')).map(c=>c.body.p_request_id),[mine.id]);
  assert.equal(await list.count(),3);
  await page.setViewportSize({width:1366,height:900});
  await button('Payments').click();
  await button('Retry proof upload').waitFor();
  await page.setViewportSize({width:320,height:844});
  await context.filter({hasText:/Green Rentals.*Green Court.*A-12/}).waitFor();
  assert.equal(await page.locator('[data-tenant-editor=paymentEditor] form').isVisible(),false);
  await page.getByText('sample.pdf',{exact:true}).waitFor();
  assert.ok(await page.locator('[data-tenant-payments]').evaluate(el=>el.scrollWidth<=el.clientWidth+1));
});

test('editing a pending staff invitation keeps the other permissions and selected properties', async t => {
  const property = {id:randomUUID(),name:'North House'};
  const original = {
    full_name:'Invited Employee',phone:'123456',staff_type:'landlord',management_company_id:null,
    all_properties:false,property_ids:[property.id],
    can_view_properties:true,can_add_properties:true,can_edit_properties:true,can_archive_properties:true,
    can_view_units:true,can_add_units:true,can_edit_units:true,can_archive_units:true,can_mark_units_vacant:true,
    can_view_tenants:true,can_add_tenants:true,can_edit_tenants:true,can_archive_tenants:true,
    can_view_leases:true,can_create_leases:true,can_edit_leases:true,can_terminate_leases:true,
    can_view_lease_documents:true,can_upload_lease_documents:false,can_manage_leases:true,
    can_manage_maintenance:true,can_create_maintenance:true,can_assign_maintenance:true,can_add_resolution_notes:true,
    can_view_payments:true,can_log_payments:true,can_reject_payments:true,can_view_payment_proofs:true,
    can_verify_payments:true,can_view_finance:true,can_manage_staff:false,
    can_publish_listings:true,can_manage_leads:true,can_schedule_viewings:true
  };
  const invite = {
    id:randomUUID(),email:'employee@example.invalid',token:'fixture-staff',role:'staff',metadata:original,
    created_at:new Date().toISOString(),expires_at:new Date(Date.now()+86400000).toISOString()
  };
  const writes = [];
  let accepted = false;
  const {page,visit} = await journey(t,{session:session(),respond(call) {
    if (call.path === '/rest/v1/landlord_subscriptions') return healthy([{status:'active',subscription_plan:'starter',expires_at:'2099-01-01',personal_staff_limit:2}]);
    if (call.path === '/rest/v1/properties') return healthy([property]);
    if (call.path === '/rest/v1/invite_tokens') {
      if (call.method === 'GET') return healthy(accepted ? [] : [invite]);
      if (call.method === 'PATCH') {
        writes.push(call);
        if (accepted) return healthy([]);
        invite.metadata = call.body.metadata;
        return healthy([{id:invite.id}]);
      }
    }
    return accountReads(call,'landlord');
  }});
  await page.setViewportSize({width:1366,height:900});
  await visit('client.html');
  await page.getByRole('button',{name:'Staff',exact:true}).first().click();
  const row = page.getByRole('row').filter({hasText:invite.email});
  const edit = row.getByRole('button',{name:'Edit',exact:true});
  const save = page.getByRole('button',{name:'Save Permissions'});
  const box = name => page.getByRole('checkbox',{name,exact:true});
  await edit.click();
  await save.waitFor();
  for (const name of ['North House','Edit units','View finance','Schedule viewings','View proof files']) {
    assert.equal(await box(name).isChecked(),true,name);
  }
  assert.equal(await box('Upload lease PDFs').isChecked(),false);
  await save.click();
  await save.waitFor({state:'hidden'});
  assert.deepEqual(invite.metadata,original);
  await page.setViewportSize({width:390,height:844});
  await edit.click();
  await box('View proof files').uncheck();
  await box('Manage staff').check();
  await save.click();
  await save.waitFor({state:'hidden'});
  const expected = {...original,can_view_payment_proofs:false,can_manage_staff:true};
  assert.deepEqual(invite.metadata,expected);
  await row.getByText('Staff',{exact:true}).waitFor();
  await edit.click();
  await save.waitFor();
  assert.equal(await box('View proof files').isChecked(),false);
  assert.equal(await box('Manage staff').isChecked(),true);
  assert.equal(await box('View finance').isChecked(),true);
  accepted = true;
  await save.click();
  await page.getByRole('alert').filter({hasText:/invitation is no longer pending/i}).first().waitFor();
  assert.equal(await save.isEnabled(),true);
  assert.equal(writes.length,3);
  for (const {url,body} of writes) {
    assert.deepEqual(Object.keys(body),['metadata']);
    assert.equal(url.searchParams.get('expires_at'),'gt.now');
    assert.equal(url.searchParams.get('select'),'id');
    for (const [key,value] of Object.entries({id:invite.id,landlord_id:user.id,role:'staff',used:false})) {
      assert.equal(url.searchParams.get(key),'eq.'+value);
    }
  }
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
  await measureEditor(t,page,draft,'Worksheet');
  await page.setViewportSize({width:390,height:640});
  const worksheet = await draft.evaluate(el=>el.getBoundingClientRect().height);
  assert.ok(worksheet>=192 && worksheet<=320,'Phone worksheet height '+worksheet);
  await page.setViewportSize({width:1366,height:900});
  const text = await draft.inputValue();
  assert.match(text,/LEASE PREPARATION WORKSHEET/);
  assert.match(text,/Synthetic Tenant/);
  assert.match(text,/Synthetic Residence/);
  assert.ok(!calls.some(c => c.path.includes('generate') || c.path.includes('draft')));
});

for (const role of ['landlord','staff']) {
  test(role+' gets a retry after an unavailable subscription check, without an expiry or renewal prompt', async t => {
    const owner = role === 'staff' ? randomUUID() : user.id;
    let retry = false;
    const {page,visit,calls} = await journey(t,{session:session(),respond(call) {
      if (role === 'staff' && call.path === '/rest/v1/profiles') return healthy([{id:user.id,role,staff_type:'landlord',
        landlord_id:owner,email:user.email,full_name:'Staff Member',country_id:country.id}]);
      if (call.path === '/rest/v1/staff_permissions') return healthy([{staff_profile_id:user.id,
        landlord_id:owner,status:'approved',all_properties:true,can_view_properties:true}]);
      if (call.path === '/rest/v1/landlord_subscriptions' && !retry) return healthy({message:'Internal fixture detail'},400);
      return accountReads(call,role);
    }});
    await page.setViewportSize(role === 'staff' ? {width:1366,height:900} : {width:360,height:760});
    await visit('client.html');
    await page.getByRole('heading',{name:'Account check unavailable'}).waitFor();
    const pageContent = page.locator('#landlord-staff-page-content');
    assert.equal(await pageContent.count(),0);
    assert.doesNotMatch(await page.locator('body').innerText(),/expired|renew|Monthly billing|Internal fixture detail/i);
    assert.equal(await page.getByRole('button',{name:'Logout'}).isVisible(),true);
    assert.equal(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth),true);
    const checks = () => calls.filter(c=>c.path.endsWith('/my_account_access_state')).length;
    const initial = checks();
    retry = true;
    await page.getByRole('button',{name:'Retry',exact:true}).click();
    await pageContent.waitFor();
    assert.ok(initial && checks() > initial);
    assert.equal(calls.some(c=>c.path.startsWith('/auth/v1/')),false);
    assert.equal(calls.filter(c=>c.path === '/rest/v1/landlord_subscriptions' &&
      c.url.searchParams.get('landlord_id') === 'eq.'+owner).length,2);
  });
}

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
      recent = call.body.email === user.email && call.body.password === 'legacy!';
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
  await currentPassword.fill('legacy!');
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
  const payer = page.getByRole('row').filter({hasText:'Monthly Payer'});
  await payer.locator('[data-row-actions] summary').click();
  await payer.getByRole('button',{name:'Monthly billing'}).click();
  assert.equal(await payer.locator('details[open]').count(),0);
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

// Exercise the built Functions and Storage clients in Chromium. Intercept only
// synthetic requests, never contact a hosted project or follow stored links.
async function privateFiles(t) {
  const active = session();
  const files = [];
  const state = {access:'active',result:'ok',allowed:true};
  const {page,visit,calls} = await journey(t,{session:active,respond(call) {
    if (call.path.endsWith('/my_account_access_state')) return healthy(state.access);
    if (call.path.endsWith('/can_download_private_file')) {
      if (state.access === 'session_expired') return healthy({code:'PT401'},401);
      return healthy(state.allowed && state.access === 'active');
    }
    if (call.path === '/auth/v1/logout') return healthy(null,204);
    if (call.path.endsWith('/record_audit_event')) return healthy(null);
    return accountReads(call,'landlord');
  }});
  const headers = {'access-control-allow-origin':site,'access-control-allow-headers':'*','access-control-allow-methods':'POST,OPTIONS'};
  await page.route(api.origin + '/storage/v1/**', async route => {
    const request = route.request();
    if (request.method() === 'OPTIONS') return route.fulfill({status:204,headers});
    assert.equal(request.method(),'POST','The client only uses Storage for uploads');
    files.push({path:new URL(request.url()).pathname,authenticated:request.headers().authorization === 'Bearer ' + active.access_token,
      method:request.method(),body:request.postData()});
    return route.fulfill({status:200,headers,json:{Key:'safe',Id:'fixture'}});
  });
  await page.route(api.origin + '/functions/v1/private-download', async route => {
    const request = route.request();
    if (request.method() === 'OPTIONS') return route.fulfill({status:204,headers});
    const url = new URL(request.url());
    const body = request.postDataJSON();
    files.push({path:url.pathname,query:url.search,authenticated:request.headers().authorization === 'Bearer ' + active.access_token,
      method:request.method(),cache:request.headers()['cache-control'],body});
    if (state.result === 'denied') return route.fulfill({status:403,headers,json:{message:'private fixture error'}});
    const bytes = state.result === 'invalid' ? '<html>unsupported</html>'
      : body.bucket === 'maintenance-photos' ? Buffer.from('89504e470d0a1a0a','hex') : '%PDF-1.7\nFixture only';
    await route.fulfill({status:200,headers:{...headers,'cache-control':'private, no-store','content-disposition':'attachment'},
      contentType:'application/octet-stream',body:bytes});
  });
  await page.addInitScript(() => {
    window.downloadUrls = [];
    const create = URL.createObjectURL.bind(URL);
    URL.createObjectURL = file => {
      const url = create(file);
      window.downloadUrls.push(url);
      return url;
    };
  });
  await visit('client.html');
  await page.waitForFunction(() => {
    const app = Alpine.$data(document.querySelector('[x-data="mushavoApp()"]'));
    return !app.booting && app.profile?.role === 'landlord';
  });
  const dialog = page.locator('dialog[aria-labelledby="private-download-title"]');
  const save = dialog.getByRole('button',{name:'Download file'});
  const open = (method,row) => page.evaluate(([method,row]) =>
    Alpine.$data(document.querySelector('[x-data="mushavoApp()"]'))[method](row),[method,row]);
  return {page,dialog,save,state,files,open,calls};
}

test('private file actions make authenticated requests and release local downloads', async t => {
  const {page,dialog,save,files,open,calls} = await privateFiles(t);
  const path = user.id + '/' + randomUUID() + '/sample.pdf';
  const legacy = api.origin + '/storage/v1/object/sign/lease-documents/' + path + '?token=do-not-reuse';
  for (const [method,bucket,row] of [
    ['openLeaseDocument','lease-documents',{lease_document_url:legacy,lease_document_name:'../Contract.html'}],
    ['openTenantDocument','tenant-documents',{file_path:path,document_type:'lease_support'}],
    ['openPaymentProof','payment-proofs',{proof_file_path:path}],
    ['openMaintenancePhoto','maintenance-photos',{photo_path:path}],
    ['openInspectionFile','inspection-files',{object_path:path}]
  ]) {
    await open(method,row);
    await save.waitFor();
    assert.equal(await dialog.locator('a').count(),0);
    assert.equal(await page.evaluate(() => downloadUrls.length),files.length - 1);
    assert.ok(await dialog.evaluate(el => el.scrollWidth <= el.clientWidth && el.offsetWidth <= innerWidth));
    assert.deepEqual(files.at(-1),{method:'POST',path:'/functions/v1/private-download',
      authenticated:true,query:'',cache:'no-store',body:{bucket,path}});
    const [saved] = await Promise.all([page.waitForEvent('download'),save.click()]);
    const checks = calls.filter(c => c.path.endsWith('/can_download_private_file'));
    assert.equal(checks.length,files.length);
    assert.deepEqual(checks.at(-1).body,{p_bucket:bucket,p_key:path});
    if (method === 'openLeaseDocument') {
      assert.equal(saved.suggestedFilename(),'Contract.pdf');
      assert.match(fs.readFileSync(await saved.path(),'utf8'),/^%PDF-1.7/);
    }
    const url = await page.evaluate(() => downloadUrls.at(-1));
    assert.ok(url.startsWith('blob:' + site + '/'));
    await dialog.waitFor({state:'detached'});
    assert.equal(await page.evaluate(url => fetch(url).then(() => false,() => true),url),true);
  }
  assert.equal(files.length,5);
});

test('private downloads refuse foreign links, wrong types, identity attachments and denied reads', async t => {
  const {page,dialog,save,state,files,open} = await privateFiles(t);
  const key = user.id + '/' + randomUUID() + '/fixture.pdf';
  await open('openTenantDocument',{file_path:key,document_type:'identity'});
  assert.equal(await dialog.count(),0);
  for (const input of ['https://external.invalid/lease.pdf',api.origin+'/storage/v1/object/sign/tenant-documents/'+key,'a/b/../invalid.pdf']) {
    await open('openLeaseDocument',{lease_document_path:input});
    await dialog.getByText(/secure upload/).waitFor();
    assert.equal(await save.count(),0);
  }
  assert.equal(files.length,0);
  for (const outcome of ['denied','invalid']) {
    state.result = outcome;
    await open('openLeaseDocument',{lease_document_path:key});
    assert.match(await dialog.innerText(),outcome === 'denied' ? /Could not download/ : /supported format/);
    assert.doesNotMatch(await dialog.innerText(),/private fixture error/);
    assert.equal(await save.count(),0);
  }
  assert.equal(files.length,2);
  state.result = 'ok';
  await open('openLeaseDocument',{lease_document_path:key});
  await save.waitFor();
  await page.evaluate(() => window.dispatchEvent(new Event('offline')));
  await dialog.waitFor({state:'detached'});
  assert.equal(await page.evaluate(() => downloadUrls.length),0);
  assert.equal(page.context().pages().length,1);
});

test('private uploads validate content, use opaque keys, and keep the original filename out of the URL', async t => {
  const {page,files} = await privateFiles(t);
  const tenant = randomUUID(), lease = randomUUID();
  const result = await page.evaluate(async ([tenant,lease]) => {
    const app = Alpine.$data(document.querySelector('[x-data="mushavoApp()"]'));
    const upload = data => app.uploadPrivateFile('tenant-documents',tenant,lease,
      new File([data],'My confidential name.pdf',{type:'application/pdf'}));
    let denied = false;
    try { await upload('<html>mislabelled</html>'); } catch { denied = true; }
    const key = await upload('%PDF-1.7\nTest');
    return {denied,key};
  },[tenant,lease]);
  assert.equal(result.denied,true);
  assert.match(result.key,new RegExp('^'+tenant+'/'+lease+'/[a-f0-9]{64}\\.pdf$'));
  assert.equal(files.length,1);
  assert.equal(files[0].authenticated,true);
  assert.equal(files[0].path,'/storage/v1/object/tenant-documents/'+result.key);
  assert.match(files[0].body,/name="cacheControl"\r?\n\r?\n0/);
});

test('open private downloads close when an account loses access', async t => {
  const {page,dialog,save,state,open} = await privateFiles(t);
  await page.setViewportSize({width:1366,height:900});
  await open('openLeaseDocument',{lease_document_path:user.id + '/' + randomUUID() + '/sample.pdf'});
  await save.waitFor();
  state.access = 'suspended';
  await page.evaluate(() => window.dispatchEvent(new Event('focus')));
  await dialog.waitFor({state:'detached'});
  await page.getByRole('heading',{name:/Account Suspended/i}).first().waitFor();
  assert.equal(await save.count(),0);
});

test('a file prepared before suspension is discarded at the post-transfer check', async t => {
  const {page,save,state,files} = await privateFiles(t);
  state.access = 'suspended';
  await page.evaluate(key => {
    const app = Alpine.$data(document.querySelector('[x-data="mushavoApp()"]'));
    void app.openLeaseDocument({lease_document_path:key});
  },user.id + '/' + randomUUID() + '/sample.pdf');
  await page.getByRole('heading',{name:/Account Suspended/i}).first().waitFor();
  assert.equal(files.length,1);
  assert.equal(await save.count(),0);
});

test('a local private download expires after 30 seconds and cannot be reused', async t => {
  const {page,dialog,save,open,calls} = await privateFiles(t);
  await page.clock.install();
  await open('openLeaseDocument',{lease_document_path:user.id + '/' + randomUUID() + '/sample.pdf'});
  await save.waitFor();
  const stale = await save.elementHandle();
  await page.clock.fastForward(31000);
  await dialog.waitFor({state:'detached'});
  await stale.evaluate(button => button.click());
  assert.equal(calls.filter(c => c.path.endsWith('/can_download_private_file')).length,0);
  assert.equal(await page.evaluate(() => downloadUrls.length),0);
});

test('a prepared private file cannot be saved after permission is removed', async t => {
  const {page,dialog,save,state,open,calls,files} = await privateFiles(t);
  const path = user.id + '/' + randomUUID() + '/proof.pdf';
  await open('openPaymentProof',{proof_file_path:path});
  await save.waitFor();
  state.allowed = false;
  await save.click();
  await dialog.getByText(/Could not download/).waitFor();
  assert.equal(await save.count(),0);
  assert.equal(await page.evaluate(() => downloadUrls.length),0);
  assert.deepEqual(calls.filter(c => c.path.endsWith('/can_download_private_file')).map(c => c.body),
    [{p_bucket:'payment-proofs',p_key:path}]);
  assert.equal(files.length,1);
});

test('signing out another device blocks its prepared private file before the next poll', async t => {
  const {page,save,state,open,calls,files} = await privateFiles(t);
  const current = session();
  const here = {is_current:true,device_label:'Current browser'};
  const other = {...here,is_current:false,device_label:'Other browser'};
  const desktop = await journey(t,{session:current,respond(call) {
    if (call.path.endsWith('/my_active_sessions')) return healthy(state.access === 'active' ? [here,other] : [here]);
    if (call.path === '/auth/v1/logout' && call.url.searchParams.get('scope') === 'others') {
      state.access = 'session_expired';
      return healthy(null,204);
    }
    return accountReads(call,'landlord');
  }});
  const downloads = [];
  page.on('download',file => downloads.push(file));
  await desktop.page.setViewportSize({width:1366,height:900});
  await desktop.visit('client.html');
  await desktop.page.getByRole('button',{name:'Settings',exact:true}).first().click();
  await desktop.page.getByRole('button',{name:'Manage sessions'}).click();
  const devices = desktop.page.getByRole('dialog',{name:'Signed-in devices'});
  await devices.getByText('Other browser').waitFor();
  await open('openLeaseDocument',{lease_document_path:user.id + '/' + randomUUID() + '/sample.pdf'});
  await save.waitFor();
  await devices.getByRole('button',{name:'Sign out other devices'}).click();
  await devices.getByText('Other devices signed out.').waitFor();
  await save.click();
  await page.getByRole('button',{name:'Sign in',exact:true}).waitFor();
  assert.equal(files.length,1);
  assert.equal(calls.filter(c => c.path.endsWith('/can_download_private_file')).length,1);
  assert.equal(downloads.length,0);
  assert.equal(await page.evaluate(k => localStorage.getItem(k),sessionKey),null);
  assert.equal(await desktop.page.evaluate(k => JSON.parse(localStorage.getItem(k)).refresh_token,sessionKey),current.refresh_token);
});

test('payment proof controls require their own permission even for a payment reviewer', async t => {
  const {page,files} = await privateFiles(t);
  const flags = await page.evaluate(() => {
    const app = mushavoApp();
    app.profile = {role:'staff'};
    const proof = {proof_file_path:'account/record/proof.pdf'};
    return [[true,false],[false,true],[true,true]].map(([payments,proofs]) => {
      app.permissions = app.permissionStateFromRow({
        can_view_payments:payments,can_verify_payments:true,can_view_payment_proofs:proofs
      });
      const visible = Boolean(app.paymentProofPath(proof));
      if (!visible) app.openPaymentProof(proof);
      return visible;
    });
  });
  assert.deepEqual(flags,[false,false,true]);
  assert.equal(files.length,0);
});

test('Change tenant keeps the current lease and draft after cancellation or a rejected replacement', async t => {
  const property = {id:randomUUID(),landlord_id:user.id,name:'North House'};
  const unit = {id:randomUUID(),property_id:property.id,properties:property,unit_number:'A2',
    status:'occupied',bedrooms:2,bathrooms:1,monthly_rent:750};
  const tenants = ['Current Resident','Next Resident'].map(full_name => ({
    id:randomUUID(),profile_id:randomUUID(),landlord_id:user.id,invite_accepted:true,full_name
  }));
  const lease = {id:randomUUID(),landlord_id:user.id,unit_id:unit.id,tenant_id:tenants[0].id,
    status:'active',start_date:'2026-01-01',end_date:'2026-12-31',monthly_rent:750,
    deposit_amount:0,tenants:tenants[0],units:unit};
  const replace = '/rest/v1/rpc/replace_unit_tenant';
  const repairId = randomUUID();
  const {page,visit,calls} = await journey(t,{session:session(),respond(call) {
    if (call.path === replace) return healthy({code:'23514',message:'The active lease changed.'},400);
    if (call.path === '/rest/v1/maintenance_requests' && call.method==='GET' && call.url.searchParams.has('unit_id')) {
      return healthy([{id:repairId,unit_id:unit.id,description:'Test kitchen tap',priority:'medium',status:'open',
        created_at:'2026-01-15T09:00:00Z'}]);
    }
    if (call.path.endsWith('/rpc/unit_assigned_staff')) return healthy([]);
    if (call.method === 'GET') {
      if (call.path === '/rest/v1/properties') return healthy([property]);
      if (call.path === '/rest/v1/units') return healthy([unit]);
      if (call.path === '/rest/v1/tenants') return healthy(tenants);
      if (call.path === '/rest/v1/leases') return healthy([lease]);
    }
    return accountReads(call,'landlord');
  }});
  const writes = () => calls.filter(c => !['GET','HEAD'].includes(c.method) &&
    [replace,'/rest/v1/leases','/rest/v1/units','/rest/v1/rpc/change_unit_occupancy'].includes(c.path));
  const button = name => page.getByRole('button',{name,exact:true});
  await page.setViewportSize({width:1366,height:900});
  await visit('client.html');
  await button('Properties').first().click();
  await button('Open Units').click();
  await page.getByRole('row').filter({hasText:'A2'}).getByRole('button',{name:'View',exact:true}).click();
  await page.getByText('Test kitchen tap',{exact:true}).locator('..').getByRole('button',{name:'View'}).click();
  const close = page.getByRole('button',{name:'Close maintenance details'});
  await measureEditor(t,page,close,'Maintenance details');
  await page.setViewportSize({width:360,height:640});
  const box = await close.evaluate(el=>el.closest('section').getBoundingClientRect().toJSON());
  assert.ok(box.width>0 && box.height>0 && box.left>=0 && box.right<=360 && box.top>=0 && box.bottom<=640,JSON.stringify(box));
  await close.click();
  await page.setViewportSize({width:1366,height:900});
  await button('Change Tenant').click();
  const form = page.locator('form').filter({has:button('Assign')});
  const picker = form.getByRole('combobox');
  await picker.selectOption(tenants[1].id);
  await form.getByLabel('Start date').fill('2027-01-01');
  await form.getByLabel('End date').fill('2027-12-31');
  await form.getByLabel('Monthly rent').fill('820.5');
  await measureEditor(t,page,form,'Assign tenant');
  const dialog = page.getByRole('dialog',{name:'Change tenant',exact:true});
  await button('Assign').click();
  await measureEditor(t,page,dialog,'Confirm');
  const cancel = dialog.getByRole('button').first();
  const confirm = dialog.getByRole('button').last();
  assert.ok(await cancel.evaluate(el=>el===document.activeElement));
  await page.keyboard.press('Shift+Tab');
  assert.ok(await confirm.evaluate(el=>el===document.activeElement));
  await page.keyboard.press('Tab');
  assert.ok(await cancel.evaluate(el=>el===document.activeElement));
  await dialog.waitFor();
  await page.keyboard.press('Escape');
  await dialog.waitFor({state:'hidden'});
  assert.equal(writes().length,0);
  assert.equal(await picker.inputValue(),tenants[1].id);
  await button('Assign').click();
  const denied = page.waitForResponse(response => response.request().method() === 'POST' && new URL(response.url()).pathname === replace);
  await dialog.getByRole('button',{name:'End lease and change tenant',exact:true}).click();
  assert.equal((await denied).status(),400);
  const warning = page.getByRole('alert').filter({hasText:'The active lease changed.'});
  await warning.waitFor();
  const refreshed = page.waitForResponse(response => response.request().method() === 'POST' && new URL(response.url()).pathname === '/rest/v1/rpc/unit_assigned_staff');
  await button('Refresh').first().click();
  await refreshed;
  await warning.waitFor();
  assert.deepEqual(writes().map(c => [c.method,c.path,c.body.p_unit_id,c.body.p_expected_lease_id,c.body.p_tenant_id]),
    [['POST',replace,unit.id,lease.id,tenants[1].id]]);
  await page.getByText(tenants[0].full_name,{exact:true}).waitFor();
  assert.equal(await picker.inputValue(),tenants[1].id);
  assert.equal(await form.getByLabel('Monthly rent').inputValue(),'820.5');
  assert.equal(await button('Assign').isEnabled(),true);
});

test('staff can edit bedrooms without reading or overwriting the unit rent', async t => {
  const owner = randomUUID();
  const property = {id:randomUUID(),landlord_id:owner,name:'North House'};
  const unit = {id:randomUUID(),property_id:property.id,properties:property,unit_number:'A2',
    status:'vacant',bedrooms:2,bathrooms:1,monthly_rent:850};
  const units = '/rest/v1/units';
  const {page,visit,calls} = await journey(t,{session:session(),respond(call) {
    if (call.method === 'GET') {
      if (call.path === '/rest/v1/profiles') return healthy([{id:user.id,role:'staff',staff_type:'landlord',
        landlord_id:owner,email:user.email,full_name:'Unit Editor',country_id:country.id}]);
      if (call.path === '/rest/v1/staff_permissions') return healthy([{id:randomUUID(),staff_profile_id:user.id,
        landlord_id:owner,status:'approved',all_properties:true,can_view_properties:true,can_view_units:true,
        can_edit_units:true,can_view_finance:false,can_view_payments:false,can_verify_payments:false}]);
      if (call.path === '/rest/v1/landlord_subscriptions') return healthy([{status:'active',subscription_plan:'starter',expires_at:'2099-01-01'}]);
      if (call.path === '/rest/v1/properties') return healthy([property]);
      if (call.path === units) {
        const {monthly_rent,...visible} = unit;
        return healthy([visible]);
      }
    }
    if (call.path === units && call.method === 'PATCH') {
      Object.assign(unit,call.body);
      return call.url.searchParams.has('select') ? healthy([{id:unit.id}]) : healthy(null,204);
    }
    return accountReads(call,'staff');
  }});
  const button = name => page.getByRole('button',{name,exact:true});
  await page.setViewportSize({width:1366,height:900});
  await visit('client.html');
  await button('Properties').first().click();
  await button('Open Units').click();
  const row = page.getByRole('row').filter({hasText:'A2'});
  await row.getByRole('button',{name:'View',exact:true}).click();
  await button('Edit Unit').click();
  const form = page.locator('form').filter({has:button('Save Unit')});
  const bedrooms = form.getByLabel('Bedrooms',{exact:true});
  assert.equal(await bedrooms.inputValue(),'2');
  assert.equal(await form.getByRole('spinbutton',{name:'Monthly rent',exact:true}).count(),0);
  await bedrooms.fill('3');
  await button('Save Unit').click();
  await row.getByRole('cell',{name:'3',exact:true}).waitFor();
  const updates = calls.filter(c => c.path === units && c.method === 'PATCH');
  assert.equal(updates.length,1);
  assert.equal(updates[0].url.searchParams.get('id'),'eq.'+unit.id);
  assert.equal(Object.hasOwn(updates[0].body,'monthly_rent'),false);
  assert.deepEqual([unit.bedrooms,unit.bathrooms,unit.unit_number,unit.monthly_rent],[3,1,'A2',850]);
  for (const read of calls.filter(c => c.path === units && c.method === 'GET')) {
    assert.doesNotMatch(read.url.searchParams.get('select') || '*',/monthly_rent|\*/);
  }
});

test('IPM can keep a lease draft or discard its PDF before switching landlords', async t => {
  const portfolio = name => {
    const owner = randomUUID();
    const property = {id:randomUUID(),landlord_id:owner,name:'House '+name};
    const unit = {id:randomUUID(),property_id:property.id,properties:property,unit_number:name+'2',status:'vacant',currency_code:'USD',monthly_rent:850};
    const tenant = {id:randomUUID(),landlord_id:owner,profile_id:randomUUID(),invite_accepted:true,full_name:'Resident '+name};
    const grant = {id:randomUUID(),landlord_id:owner,landlord:{id:owner,full_name:'Owner '+name},
      staff_profile_id:user.id,status:'approved',all_properties:true,can_view_properties:true,can_view_units:true,
      can_view_tenants:true,can_view_leases:true,can_create_leases:true,can_view_lease_documents:true,can_upload_lease_documents:true};
    return {owner,property,unit,tenant,grant};
  };
  const a = portfolio('A'), b = portfolio('B');
  const change = '/rest/v1/rpc/switch_staff_landlord';
  let active = a;
  const {page,visit,calls} = await journey(t,{session:session(),respond(call) {
    if (call.path === change) {
      active = call.body.p_landlord_id === b.owner ? b : a;
      return healthy(null,204);
    }
    if (call.method === 'GET') {
      if (call.path === '/rest/v1/profiles') return healthy([{id:user.id,role:'staff',staff_type:'freelancer',
        landlord_id:active.owner,email:user.email,full_name:'Portfolio Manager',country_id:country.id}]);
      if (call.path === '/rest/v1/staff_permissions') return healthy([a.grant,b.grant]);
      if (call.path === '/rest/v1/properties') return healthy([active.property]);
      if (call.path === '/rest/v1/units') return healthy([active.unit]);
      if (call.path === '/rest/v1/tenants') return healthy([active.tenant]);
    }
    if (call.path === '/rest/v1/leases' && call.method === 'POST') return healthy({id:randomUUID(),...call.body},201);
    return accountReads(call,'staff');
  }});
  const uploads = [];
  await page.route(api.origin + '/storage/v1/**', route => {
    uploads.push(route.request().method());
    return route.abort();
  });
  const button = name => page.getByRole('button',{name,exact:true});
  await page.setViewportSize({width:1366,height:900});
  await visit('client.html');
  await button('Leases').first().click();
  const owner = page.locator('select:visible').filter({has:page.locator('option',{hasText:'Owner B'})});
  const form = page.locator('form').filter({has:page.locator('button[type="submit"]',{hasText:/^Add Lease$/})});
  const pdf = form.getByLabel('Lease agreement PDF');
  const paid = page.getByRole('checkbox',{name:/Full deposit already paid/});
  const draft = () => page.locator('[x-data="mushavoApp()"]').evaluate(el => Alpine.$data(el).tenantLease.leaseForm.documentFile?.name || '');
  const fill = async records => {
    await button('Add Lease').and(page.locator('button[type="button"]')).click();
    if (records === b) {
      assert.equal(await form.getByLabel('Start date').inputValue(),'');
      assert.equal(await paid.isChecked(),false);
    }
    await form.getByRole('combobox',{name:'Tenant',exact:true}).selectOption(records.tenant.id);
    await form.getByRole('combobox',{name:'Property',exact:true}).selectOption(records.property.id);
    await form.getByRole('combobox',{name:'Vacant unit',exact:true}).selectOption(records.unit.id);
    await form.getByLabel('Start date').fill('2027-01-01');
    await form.getByLabel('End date').fill('2027-12-31');
  };
  await fill(a);
  await measureEditor(t,page,form,'Add lease');
  for (const width of [390,768,1024,1366]) {
    await page.setViewportSize({width,height:860});
    const dates=await form.locator('input[type=date]').evaluateAll(rows=>rows.map(el=>el.getBoundingClientRect().top));
    assert.equal(dates.length,2);
    assert.equal(dates[0],dates[1],'Lease dates align at '+width);
    assert.equal(await form.getByLabel('Start date').inputValue(),'2027-01-01');
  }
  await form.getByLabel('Deposit',{exact:true}).fill('250');
  await paid.check();
  const {jsPDF} = require('jspdf');
  const buffer = Buffer.from(new jsPDF().text('Synthetic lease for Owner A',10,10).output('arraybuffer'));
  const firstInput = await pdf.elementHandle();
  await pdf.setInputFiles({name:'owner-a.pdf',mimeType:'application/pdf',buffer});
  assert.equal(await draft(),'owner-a.pdf');
  await owner.selectOption(b.owner);
  await button('Keep draft').click();
  assert.equal(calls.filter(c => c.path === change).length,0);
  assert.equal(await owner.inputValue(),a.owner);
  assert.equal(await form.getByRole('combobox',{name:'Tenant',exact:true}).inputValue(),a.tenant.id);
  assert.equal(await form.getByLabel('Deposit',{exact:true}).inputValue(),'250');
  assert.equal(await paid.isChecked(),true);
  assert.equal(await pdf.evaluate(el => el.files[0]?.name),'owner-a.pdf');
  assert.equal(await draft(),'owner-a.pdf');

  await owner.selectOption(b.owner);
  await button('Discard and switch').click();
  await form.waitFor({state:'hidden'});
  await fill(b);
  assert.equal(await firstInput.evaluate(input => input.isConnected),false);
  assert.deepEqual(calls.filter(c => c.path === change).map(c => c.body.p_landlord_id),[b.owner]);
  assert.equal(await owner.inputValue(),b.owner);
  assert.equal(await pdf.evaluate(el => el.files.length),0);
  assert.equal(await draft(),'');
  await form.getByRole('button',{name:'Add Lease',exact:true}).click();
  await form.waitFor({state:'hidden'});
  const leases = calls.filter(c => c.path === '/rest/v1/leases' && c.method === 'POST');
  assert.equal(leases.length,1);
  const row = leases[0].body;
  assert.deepEqual([row.landlord_id,row.tenant_id,row.unit_id,row.deposit_amount],[b.owner,b.tenant.id,b.unit.id,0]);
  assert.equal(row.deposit_paid,false);
  assert.equal(row.lease_document_path ?? null,null);
  assert.deepEqual(uploads,[]);
});

test('landlord manual payment starts a clean draft when the selected lease changes', async t => {
  const leases = [500,700].map((rent,i) => ({
    id:randomUUID(),tenant_id:randomUUID(),landlord_id:user.id,unit_id:randomUUID(),status:'active',
    units:{unit_number:String(i+1),properties:{name:'Synthetic Residence'}},tenants:{full_name:'Resident '+(i+1)},
    monthly_rent:rent,start_date:'2025-01-01',end_date:'2099-12-31'
  }));
  const paymentId = randomUUID();
  const {page,visit,calls} = await journey(t,{session:session(),respond(call) {
    if (call.path === '/rest/v1/leases') return healthy(leases);
    if (call.path.endsWith('/get_payment_form_rent_periods')) {
      if (call.url.searchParams.get('offset') !== '0') return healthy([]);
      const lease = leases.find(l => l.id === call.body.p_lease_id);
      return healthy([{lease_id:lease.id,period_start:'2025-01-01',due_date:'2025-01-01',
        charged:lease.monthly_rent,verified_paid:0,submitted:0}]);
    }
    if (call.path === '/rest/v1/payments' && call.method === 'POST') return healthy([{id:paymentId,lease_id:call.body.lease_id}],201);
    return accountReads(call,'landlord');
  }});
  const uploads = [];
  await page.route(api.origin + '/storage/v1/**', route => {
    uploads.push(route.request().method());
    return route.abort();
  });
  const button = name => page.getByRole('button',{name,exact:true});
  await page.setViewportSize({width:1366,height:900});
  await visit('client.html');
  await button('Payments').first().click();
  await button('Log Payment Manually').click();
  const form = page.locator('form').filter({has:button('Save Payment')});
  const picker = form.getByRole('combobox',{name:'Lease',exact:true});
  const date = form.getByLabel('Payment date'), method = form.getByLabel('Method');
  const notes = form.getByLabel('Notes'), proof = form.locator('input[type="file"]');
  const amount = form.getByRole('spinbutton');
  const pick = async lease => {
    await picker.selectOption(lease.id);
    await page.waitForFunction(([input,value]) => input.value === value,[await amount.elementHandle(),String(lease.monthly_rent)]);
  };
  await pick(leases[0]);
  const today = await date.inputValue();
  await date.fill('2025-01-12');
  await method.selectOption('bank_transfer');
  await notes.fill('First lease only');
  const {jsPDF} = require('jspdf');
  const buffer = Buffer.from(new jsPDF().text('Synthetic transfer for resident one',10,10).output('arraybuffer'));
  const input = await proof.elementHandle();
  await proof.setInputFiles({name:'first.pdf',mimeType:'application/pdf',buffer});
  assert.equal(await proof.evaluate(el => el.files[0]?.name),'first.pdf');
  await pick(leases[1]);
  assert.equal(await input.evaluate(el => el.isConnected),false);
  assert.equal(await proof.evaluate(el => el.files.length),0);
  assert.equal(await notes.inputValue(),'');
  assert.equal(await date.inputValue(),today);
  assert.equal(await method.inputValue(),'cash');
  await button('Save Payment').click();
  await form.waitFor({state:'hidden'});
  const writes = calls.filter(c => c.path === '/rest/v1/payments' && c.method === 'POST');
  assert.equal(writes.length,1);
  const row = writes[0].body;
  assert.deepEqual([row.lease_id,row.amount_paid,row.notes,row.payment_date,row.payment_method],
    [leases[1].id,700,null,today,'cash']);
  assert.deepEqual(uploads,[]);
  assert.ok(!calls.some(c => c.path.endsWith('/attach_payment_record_proof')));
});

test('landlord unit payment records a partial rent payment once while the response is pending', async t => {
  const property = {id:randomUUID(),landlord_id:user.id,name:'North House'};
  const unit = {id:randomUUID(),property_id:property.id,properties:property,unit_number:'A2',
    status:'occupied',bedrooms:2,bathrooms:1,monthly_rent:500};
  const tenant = {id:randomUUID(),profile_id:randomUUID(),landlord_id:user.id,invite_accepted:true,full_name:'Current Resident'};
  const lease = {id:randomUUID(),landlord_id:user.id,unit_id:unit.id,tenant_id:tenant.id,
    status:'active',start_date:'2025-01-01',end_date:'2099-12-31',monthly_rent:500,deposit_amount:0,tenants:tenant,units:unit};
  const payments = '/rest/v1/payments', writes = [];
  const {page,visit} = await journey(t,{session:session(),respond(call) {
    if (call.path.endsWith('/unit_assigned_staff')) return healthy([]);
    if (call.path.endsWith('/get_payment_form_rent_periods')) {
      if (call.url.searchParams.get('offset') !== '0') return healthy([]);
      return healthy([{lease_id:lease.id,period_start:'2025-01-01',due_date:'2025-01-01',
        charged:500,verified_paid:0,submitted:0}]);
    }
    if (call.method === 'GET') {
      if (call.path === '/rest/v1/properties') return healthy([property]);
      if (call.path === '/rest/v1/units') return healthy([unit]);
      if (call.path === '/rest/v1/tenants') return healthy([tenant]);
      if (call.path === '/rest/v1/leases') return healthy([lease]);
      if (call.path === payments) return healthy(writes);
    }
    return accountReads(call,'landlord');
  }});
  const release = Promise.withResolvers();
  await page.route(api.origin + payments + '**',async route => {
    const request = route.request();
    if (request.method() !== 'POST') return route.fallback();
    const row = request.postDataJSON();
    writes.push(row);
    await release.promise;
    await route.fulfill({status:201,headers:{'access-control-allow-origin':site},json:[row]});
  });
  const button = name => page.getByRole('button',{name,exact:true});
  await page.setViewportSize({width:1366,height:900});
  await visit('client.html');
  await button('Properties').first().click();
  await button('Open Units').click();
  await page.getByRole('row').filter({hasText:'A2'}).getByRole('button',{name:'View',exact:true}).click();
  await button('Log Payment').click();
  const form = page.locator('form').filter({has:page.locator('input[x-ref="unitPaymentProofInput"]')});
  const amount = form.getByRole('spinbutton');
  await page.waitForFunction(el => el.value === '500',await amount.elementHandle());
  await amount.fill('100');
  const submit = form.locator('button[type="submit"]');
  const sent = page.waitForRequest(r => r.method() === 'POST' && new URL(r.url()).pathname === payments);
  try {
    await submit.dblclick();
    await sent;
    assert.ok(await submit.isDisabled());
    await form.evaluate(f => f.requestSubmit());
  } finally {
    release.resolve();
  }
  await form.waitFor({state:'detached'});
  assert.equal(writes.length,1);
  assert.deepEqual([writes[0].lease_id,writes[0].amount_paid,writes[0].payment_purpose],[lease.id,100,'rent']);
  assert.match(writes[0].id,/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i);
});

test('a slower unit response cannot replace the selected unit’s records or evidence', async t => {
  const property = {id:randomUUID(),landlord_id:user.id,name:'Test House'};
  const units = ['A1','B2'].map(unit_number => ({id:randomUUID(),unit_number,property_id:property.id,
    properties:property,status:'occupied',monthly_rent:500,bedrooms:2,bathrooms:1}));
  const leases = units.map(u => ({id:randomUUID(),tenant_id:randomUUID(),unit_id:u.id,landlord_id:user.id,
    tenants:{full_name:'Tenant '+u.unit_number},status:'active',monthly_rent:500,start_date:'2025-01-01',end_date:'2099-12-31'}));
  const inspections = leases.map((l,i) => ({id:randomUUID(),unit_id:l.unit_id,lease_id:l.id,tenant_id:l.tenant_id,
    property_id:property.id,landlord_id:user.id,status:'locked',inspection_type:'routine',summary_notes:'Inspection '+units[i].unit_number,
    room_conditions:[{room:'Kitchen '+units[i].unit_number,condition:'Good'}]}));
  const {page,visit} = await journey(t,{session:session(),respond(call) {
    const p = call.url.searchParams, table = call.path.split('/').pop();
    if (table === 'properties') return healthy([property]);
    if (table === 'units') return healthy(units);
    if (table === 'leases') return healthy(leases);
    const i = units.findIndex((u,n) => p.get('unit_id') === 'eq.'+u.id || call.body?.p_unit_id === u.id
      || p.get('lease_id') === 'eq.'+leases[n].id || p.get('inspection_id')?.includes(inspections[n].id));
    if (i >= 0) {
      const u = units[i], n = u.unit_number;
      const row = {id:randomUUID(),unit_id:u.id,lease_id:leases[i].id};
      if (table === 'payments') return healthy([{...row,receipt_number:'Receipt '+n,amount_paid:100,payment_date:'2025-01-03',payment_method:'cash'}]);
      if (table === 'maintenance_requests') return healthy([{...row,description:'Repair '+n,status:'open',priority:'normal',created_at:'2025-01-05'}]);
      if (table === 'unit_assigned_staff') return healthy([{profile_id:randomUUID(),full_name:'Manager '+n,assignment_type:'staff'}]);
      if (table === 'property_inspections') return healthy([inspections[i]]);
      if (table === 'inspection_files') return healthy([{...row,inspection_id:inspections[i].id,landlord_id:user.id,
        property_id:property.id,tenant_id:leases[i].tenant_id,file_kind:'photo',caption:'Evidence '+n}]);
    }
    return accountReads(call,'landlord');
  }});
  const release = Promise.withResolvers();
  await page.route(api.origin+'/rest/v1/property_inspections**',async route => {
    if (route.request().url().includes(units[0].id)) await release.promise;
    return route.fallback();
  });
  const button = name => page.getByRole('button',{name,exact:true});
  await page.setViewportSize({width:1366,height:900});
  await visit('client.html');
  await button('Properties').first().click();
  await button('Open Units').click();
  const view = n => page.getByRole('row').filter({hasText:n}).getByRole('button',{name:'View',exact:true});
  await view('A1').waitFor();
  // Await the actual first load after releasing it, with no timing assumptions.
  const blocked = page.waitForRequest(r => r.url().startsWith(api.origin+'/rest/v1/property_inspections?') && r.url().includes(units[0].id));
  const first = page.locator('[x-data="mushavoApp()"]').evaluate((el,unit) => Alpine.$data(el).viewUnit(unit),units[0]);
  try {
    await blocked;
    await view('B2').click();
    await button('Evidence B2').waitFor();
  } finally {
    release.resolve();
    await first;
  }
  const panel = page.locator('section[x-show="propertyUnit.selectedUnit"]');
  const details = await panel.innerText();
  assert.match(details,/Unit B2/);
  for (const label of ['Tenant','Manager','Receipt','Repair','Inspection','Evidence']) {
    assert.ok(details.includes(label+' B2'),label+' for B2 missing');
    assert.ok(!details.includes(label+' A1'),label+' from A1 leaked');
  }
  const rooms = panel.locator('[data-unit-inspections] summary').filter({hasText:'Room conditions'});
  const kitchen = panel.getByText('Kitchen B2',{exact:true});
  assert.equal(await kitchen.isVisible(),false);
  await rooms.press('Enter');
  await kitchen.waitFor();
  assert.doesNotMatch(await panel.innerText(),/Kitchen A1/);
  await rooms.press('Space');
  await kitchen.waitFor({state:'hidden'});
});

test('Add Unit keeps numbers and rent with the original building on desktop and mobile', async t => {
  const properties = ['North House','South House'].map(name => ({id:randomUUID(),name,landlord_id:user.id}));
  const writes = [];
  const {page,visit} = await journey(t,{session:session(),respond(call) {
    if (call.path === '/rest/v1/properties' && call.method === 'GET') return healthy(properties);
    if (call.path === '/rest/v1/units' && call.method === 'POST') {
      writes.push(call.body);
      return healthy(null,204);
    }
    return accountReads(call,'landlord');
  }});
  await page.setViewportSize({width:1366,height:900});
  await visit('client.html');
  await page.getByRole('button',{name:'Properties',exact:true}).first().click();
  const building = name => page.locator('article').filter({hasText:name}).getByRole('button',{name:'Open Units'});
  const add = page.locator('button[type="button"]').filter({hasText:/^Add Unit$/});
  const save = page.getByRole('button',{name:'Add Unit',exact:true}).and(page.locator('button[type="submit"]'));
  const field = name => page.getByLabel(name,{exact:true}).filter({visible:true});
  await building('North House').click();
  await page.locator('[data-unit-toolbar]').getByText('North House',{exact:true}).waitFor();
  assert.ok(await page.locator('[data-property-grid]').evaluate(grid=>{
    const card = grid.querySelector('[aria-expanded=true]').closest('article');
    const list = grid.querySelector('[data-unit-list]');
    return Math.abs(card.getBoundingClientRect().right-grid.getBoundingClientRect().right)<=1 &&
      Math.abs(list.getBoundingClientRect().width-grid.getBoundingClientRect().width)<=1;
  }),'An open property fills the row above its unit list');
  await add.click();
  await field('Unit number').fill('N-12');
  await field('Monthly rent').fill('850');
  await field('Bedrooms').fill('3');
  await field('Bathrooms').fill('2');
  await page.setViewportSize({width:390,height:844});
  await building('South House').click();
  await add.click();
  assert.equal(await field('Unit number').inputValue(),'');
  assert.equal(await field('Monthly rent').inputValue(),'0');
  assert.equal(await field('Bedrooms').inputValue(),'1');
  assert.equal(await field('Bathrooms').inputValue(),'1');
  await field('Unit number').fill('S-15');
  await page.getByRole('button',{name:'Cancel',exact:true}).click();
  await field('Unit number').waitFor({state:'hidden'});
  await add.click();
  assert.equal(await field('Unit number').inputValue(),'');
  await building('North House').click();
  await add.click();
  assert.equal(await field('Unit number').inputValue(),'N-12');
  assert.equal(await field('Monthly rent').inputValue(),'850');
  assert.equal(writes.length,0);
  await save.click();
  await field('Unit number').waitFor({state:'hidden'});
  assert.deepEqual(writes,[{property_id:properties[0].id,unit_number:'N-12',bedrooms:3,bathrooms:2,monthly_rent:850,currency_code:'USD',status:'vacant'}]);
  await add.click();
  assert.equal(await field('Unit number').inputValue(),'');
});

test('switching IPM landlords clears the old lease, payment and document selection', async t => {
  const portfolios = ['A','B','C'].map(name => {
    const owner = randomUUID();
    const grant = {id:randomUUID(),landlord_id:owner,landlord:{id:owner,full_name:'Owner '+name},
      staff_profile_id:user.id,status:'approved',all_properties:true,can_view_properties:true,can_view_units:true,
      can_view_tenants:true,can_view_leases:true,can_view_payments:true,can_view_lease_documents:true,can_upload_lease_documents:true};
    const lease = {id:randomUUID(),tenant_id:randomUUID(),landlord_id:owner,unit_id:randomUUID(),status:'active',
      units:{unit_number:name,properties:{name:'House '+name}},tenants:{full_name:'Resident '+name},
      monthly_rent:600,start_date:'2025-01-01',end_date:'2099-12-31'};
    if (name==='B') {
      grant.can_edit_leases = true;
      Object.assign(lease,{currency_code:'MYR',deposit_amount:600,verified_deposit_total:500});
    }
    if (name==='C') Object.assign(grant,{can_view_payments:false,can_upload_lease_documents:false});
    const payment = {id:randomUUID(),lease_id:lease.id,receipt_number:'Receipt '+name,amount_paid:100,payment_date:'2025-01-02',payment_method:'cash'};
    return {owner,grant,lease,payment};
  });
  let active = portfolios[0];
  const {page,visit,calls} = await journey(t,{session:session(),respond(call) {
    if (call.path === '/rest/v1/rpc/switch_staff_landlord') {
      active = portfolios.find(p => p.owner === call.body.p_landlord_id);
      return healthy(null,204);
    }
    if (call.method === 'GET') {
      if (call.path === '/rest/v1/profiles') return healthy([{id:user.id,role:'staff',staff_type:'freelancer',
        landlord_id:active.owner,email:user.email,full_name:'Portfolio Manager',country_id:country.id}]);
      if (call.path === '/rest/v1/staff_permissions') return healthy(portfolios.map(p => p.grant));
      if (call.path === '/rest/v1/leases') return healthy([active.lease]);
      if (call.path === '/rest/v1/payments') return healthy([active.payment]);
      if (call.path === '/rest/v1/deposit_settlements' && active===portfolios[1]) {
        return healthy([{id:randomUUID(),lease_id:active.lease.id,status:'draft',deductions_amount:0,refund_amount:500}]);
      }
    }
    return accountReads(call,'staff');
  }});
  await page.setViewportSize({width:1366,height:900});
  await visit('client.html');
  await page.getByRole('button',{name:'Leases',exact:true}).first().click();
  const view = name => page.getByRole('row').filter({hasText:'Resident '+name}).getByRole('button',{name:'View',exact:true});
  const detail = page.locator('section[x-show="tenantLease.selectedLease"]');
  const history = detail.locator('[data-lease-history]');
  const report = history.getByRole('button',{name:'Download Rental History'});
  const checklist = detail.locator('[data-lease-checklist]');
  const release = Promise.withResolvers();
  const paymentsUrl = api.origin+'/rest/v1/payments';
  await page.route(paymentsUrl+'**',async route=>{
    if (route.request().url().includes(portfolios[0].lease.id)) await release.promise;
    return route.fallback();
  });
  try {
    await view('A').click();
    await history.getByRole('status').waitFor();
    assert.equal(await report.isDisabled(),true);
    assert.equal(await history.getByText('No payments.',{exact:true}).isVisible(),false);
  } finally {
    release.resolve();
  }
  await detail.getByText('Receipt A',{exact:true}).waitFor();
  await checklist.locator('summary').waitFor();
  assert.equal(await report.isEnabled(),true);
  await detail.getByRole('heading',{name:'Lease Detail',exact:true}).and(page.locator(':focus')).waitFor();
  await measureLedger(t,page,detail,'Lease detail');
  await measureLedger(t,page,history,'Lease history');
  const summary = detail.locator('[data-lease-summary]');
  assert.match(await summary.innerText(),/600[.,]00/);
  assert.match(await summary.innerText(),/Balance unavailable/);
  assert.equal(await detail.getByRole('button',{name:'Terminate Lease'}).count(),0);
  await page.setViewportSize({width:360,height:800});
  const receipt = history.getByRole('row').filter({hasText:'Receipt A'});
  await receipt.getByRole('button',{name:'Download Receipt'}).waitFor();
  await receipt.getByRole('button',{name:'Show details'}).click();
  assert.match(await receipt.innerText(),/Cash/);
  await receipt.getByRole('button',{name:'Hide details'}).click();
  const settlement = detail.locator('[data-lease-settlement]');
  const upload = detail.locator('[data-lease-upload]');
  const toggle = panel => panel.locator(':scope > summary').press('Enter');
  await toggle(checklist);
  await checklist.getByText('No checklist items yet.',{exact:true}).waitFor();
  assert.equal(await checklist.getByRole('button',{name:'Create Checklist'}).count(),0);
  await toggle(checklist);
  await toggle(settlement);
  assert.equal(await settlement.getByRole('spinbutton').isDisabled(),true);
  assert.equal(await settlement.getByRole('button',{name:'Save Settlement'}).count(),0);
  await toggle(settlement);
  const pdf = detail.locator('input[x-ref="selectedLeaseDocumentInput"]');
  assert.equal(await pdf.isVisible(),false);
  await toggle(upload);
  await pdf.waitFor();
  const {jsPDF} = require('jspdf');
  const buffer = Buffer.from(new jsPDF().text('Synthetic lease',10,10).output('arraybuffer'));
  await pdf.setInputFiles({name:'owner-a.pdf',mimeType:'application/pdf',buffer});
  await toggle(upload);
  assert.equal(await pdf.isVisible(),false);
  await toggle(upload);
  assert.equal(await pdf.evaluate(el=>el.files[0]?.name),'owner-a.pdf');
  assert.equal(await upload.getByRole('button',{name:'Save PDF'}).isEnabled(),true);
  await detail.getByRole('button',{name:'Back to leases',exact:true}).click();
  await view('A').and(page.locator(':focus')).waitFor();
  await page.setViewportSize({width:1366,height:900});
  const owner = page.locator('select:visible').filter({has:page.locator('option',{hasText:'Owner B'})});
  await owner.selectOption(portfolios[1].owner);
  await view('B').waitFor();
  // Alpine may hide the empty panel on the next frame. The records must be gone already.
  const cleared = await detail.evaluate(el => {
    const state = Alpine.$data(el).tenantLease;
    return {lease:state.selectedLease, payments:state.selectedLeasePayments.length,
      documents:state.selectedLeaseDocuments.length, upload:el.querySelector('input[type=file]').files.length,
      priorRecords:/Receipt A|Resident A/.test(el.innerText)};
  });
  assert.deepEqual(cleared,{lease:null,payments:0,documents:0,upload:0,priorRecords:false});
  await detail.waitFor({state:'hidden'});
  assert.equal(await detail.isVisible(),false);
  await view('B').click();
  await detail.getByText('Receipt B',{exact:true}).waitFor();
  assert.doesNotMatch(await detail.innerText(),/Receipt A|Resident A/);
  assert.equal(await pdf.evaluate(el => el.files.length),0);
  assert.match(await summary.innerText(),/Partially paid.*MYR 100[.,]00/);
  await settlement.locator('summary').filter({hasText:'Draft'}).waitFor();
  await toggle(settlement);
  await settlement.getByText(/Last recorded refund/).waitFor();
  const deductions = settlement.getByRole('spinbutton');
  await deductions.fill('40');
  await settlement.getByText(/MYR 460[.,]00/).first().waitFor();
  await toggle(settlement);
  await toggle(settlement);
  assert.equal(await deductions.inputValue(),'40');
  await owner.selectOption(portfolios[2].owner);
  await view('C').click();
  await checklist.locator('summary').waitFor();
  await history.getByText('Hidden by permission',{exact:true}).waitFor();
  assert.equal(await upload.isVisible(),false);
  assert.equal(await report.count(),0);
  assert.doesNotMatch(await detail.innerText(),/Receipt [ABC]|Last recorded refund|No payments\./);
  assert.equal(calls.some(c=>c.path==='/rest/v1/payments' && c.url.searchParams.get('lease_id')==='eq.'+portfolios[2].lease.id),false);
});

test('a partner status change keeps the limits and leaving Free requires a confirmed trial date', async t => {
  const ipm = {id:randomUUID(),role:'staff',staff_type:'freelancer',full_name:'Partner Test',email:'ipm@example.invalid',
    country_id:zw.id,staff_max_landlords:51,staff_max_properties_per_landlord:43,staff_subscription_status:'trial'};
  const owner = {id:randomUUID(),role:'landlord',full_name:'Owner Test',email:'owner@example.invalid',country_id:zw.id};
  const plan = {id:randomUUID(),country_id:zw.id,landlord_id:owner.id,status:'active',subscription_plan:'free',
    property_limit:1,unit_limit:1,personal_staff_limit:0,partner_connection_limit:1,
    expires_at:'2099-12-31T23:59:59.000Z',updated_at:'2026-01-01T12:00:00Z'};
  const {page,visit,calls} = await journey(t,{session:session(),respond(call) {
    if (call.path === '/rest/v1/countries') return healthy([zw]);
    if (call.path === '/rest/v1/profiles' && call.url.searchParams.get('role') === 'eq.staff') {
      if (call.method === 'PATCH') return healthy(Object.assign(ipm,call.body));
      return healthy([ipm]);
    }
    if (call.path === '/rest/v1/profiles' && call.url.searchParams.get('role') === 'eq.landlord') return healthy([owner]);
    if (call.path === '/rest/v1/landlord_subscriptions') {
      if (call.method === 'PATCH') return healthy(Object.assign(plan,call.body));
      return healthy([plan]);
    }
    return accountReads(call,'super_admin');
  }});
  const go = async name => {
    await page.getByRole('button',{name:'Open navigation'}).click();
    await page.getByRole('button',{name,exact:true}).first().click();
  };
  const field = key => page.locator('[x-model="admin.' + key + '"]');
  const save = () => page.getByRole('button',{name:'Save',exact:true}).click();
  await visit('client.html');
  await go('IPM');
  await page.getByRole('row').filter({hasText:ipm.full_name}).getByRole('button',{name:'Subscription',exact:true}).click();
  await field('staffLimitForm.planStatus').selectOption('custom:active');
  assert.equal(await page.getByLabel('Maximum landlords').inputValue(),'51');
  assert.equal(await page.getByLabel('Properties per landlord').inputValue(),'43');
  await page.getByLabel('Maximum landlords').fill('50');
  await save();
  const reduction = page.getByRole('dialog',{name:'Reduce subscription limits?'});
  await reduction.getByText(/51.*50/).waitFor();
  await reduction.getByRole('button',{name:'Cancel'}).click();
  assert.equal(calls.filter(c=>c.method==='PATCH').length,0);
  await page.getByLabel('Maximum landlords').fill('51');
  await save();
  await field('staffLimitForm.planStatus').waitFor({state:'detached'});
  assert.deepEqual([ipm.staff_subscription_status,ipm.staff_max_landlords,ipm.staff_max_properties_per_landlord],['active',51,43]);

  await page.getByRole('row').filter({hasText:ipm.full_name}).getByRole('button',{name:'Subscription',exact:true}).click();
  const ipmStatus = field('staffLimitForm.planStatus');
  assert.equal(await ipmStatus.inputValue(),'custom:active');
  await ipmStatus.selectOption('custom:trial');
  await save();
  await page.getByText(/Choose an expiry date of today or later/).waitFor();
  assert.equal(ipm.staff_subscription_status,'active');
  const trialEnd = new Date(Date.now()+20*86400000).toISOString().slice(0,10);
  await field('staffLimitForm.expiresAt').fill(trialEnd);
  await save();
  const partnerTrial = page.getByRole('dialog',{name:'Confirm trial end date'});
  await partnerTrial.getByText(new RegExp(trialEnd)).waitFor();
  await partnerTrial.getByRole('button',{name:'Save trial'}).click();
  await ipmStatus.waitFor({state:'detached'});
  assert.equal(ipm.staff_subscription_status,'trial');
  assert.equal(ipm.staff_subscription_expires_at,trialEnd);

  await go('Landlords');
  const manage = page.getByRole('row').filter({hasText:owner.full_name}).getByRole('button',{name:'Manage Subscription'});
  await manage.click();
  await field('subscriptionForm.planStatus').selectOption('starter:trial');
  const date = field('subscriptionForm.expiresAt');
  assert.equal(await date.inputValue(),'');
  await save();
  assert.ok(await date.evaluate(el=>el.validity.valueMissing));
  const end = new Date(Date.now()+14*86400000).toISOString().slice(0,10);
  await date.fill(end);
  await save();
  const confirm = page.getByRole('dialog',{name:'Confirm trial end date'});
  await confirm.getByText(new RegExp(end)).waitFor();
  assert.equal(plan.status,'active');
  await confirm.getByRole('button',{name:'Save trial'}).click();
  await date.waitFor({state:'detached'});
  assert.equal(plan.expires_at,end+'T23:59:59.000Z');
  await manage.click();
  assert.equal(await date.inputValue(),end);
});

test('a company repair follows the selected unit owner and retries a failed photo after reload', async t => {
  const company = {id:randomUUID(),leader_profile_id:user.id,company_name:'Fixture Company',subscription_status:'active'};
  const properties = ['A','B'].map(name=>({id:randomUUID(),landlord_id:randomUUID(),name}));
  const units = properties.map(p=>({id:randomUUID(),property_id:p.id,properties:p,unit_number:p.name+'1',status:'occupied'}));
  const leases = units.map(u=>({id:randomUUID(),unit_id:u.id,landlord_id:u.properties.landlord_id,status:'active'}));
  const grants = properties.map(p=>({id:randomUUID(),management_company_id:company.id,landlord_id:p.landlord_id,
    leader_profile_id:user.id,status:'approved',landlord:{id:p.landlord_id,full_name:'Owner '+p.name},all_properties:true,
    can_view_properties:true,can_view_units:true,can_view_leases:true,can_create_maintenance:true,can_manage_maintenance:true}));
  const rows=[], uploads=[], attachments=[];
  const {page,visit} = await journey(t,{session:session(),respond(call) {
    const table=call.path.split('/').pop();
    if (table==='management_companies') return healthy([company]);
    if (table==='management_landlord_permissions') return healthy(grants);
    if (table==='properties') return healthy(properties);
    if (table==='units') return healthy(units);
    if (table==='leases') return healthy(leases);
    if (table==='maintenance_requests') {
      if (call.method==='POST') {rows.push(call.body);return healthy(call.body,201);}
      return healthy(rows);
    }
    if (table==='attach_maintenance_photo') {
      attachments.push(call.body);
      rows[0].photo_path=call.body.p_path;
      return healthy(null);
    }
    return accountReads(call,'management_leader');
  }});
  const headers = {'access-control-allow-origin':site,'access-control-allow-headers':'*','access-control-allow-methods':'POST,OPTIONS'};
  await page.route(api.origin+'/storage/v1/**',route=>{
    if (route.request().method()==='OPTIONS') return route.fulfill({status:204,headers});
    uploads.push(new URL(route.request().url()).pathname);
    return route.fulfill({status:uploads.length===1?400:200,headers,json:uploads.length===1?{message:'Interrupted'}:{Key:'safe',Id:'fixture'}});
  });
  const button=name=>page.getByRole('button',{name,exact:true}).first();
  const file={name:'tap.png',mimeType:'image/png',buffer:Buffer.from('89504e470d0a1a0a','hex')};
  await page.setViewportSize({width:1366,height:900});
  await visit('client.html');
  await button('Maintenance').click();
  await button('Add Maintenance').click();
  const log=page.locator('form[\\@submit\\.prevent="logMaintenanceRequest"]');
  await log.locator('select').first().selectOption(units[1].id);
  await log.locator('textarea').fill('Dripping tap');
  await log.locator('input[type=file]').setInputFiles(file);
  await button('Save Request').click();
  await button('Save Request').waitFor({state:'hidden'});
  const retry=button('Retry photo upload');
  await retry.waitFor();
  assert.equal(rows.length,1);
  assert.equal(rows[0].landlord_id,properties[1].landlord_id);
  assert.equal(rows[0].lease_id,leases[1].id);
  assert.equal(rows[0].unit_id,units[1].id);
  // A has become view-only. B still authorises the original request and retry.
  grants[0].can_create_maintenance=false;
  await page.reload();
  await button('Maintenance').click();
  await retry.waitFor();
  await page.setViewportSize({width:390,height:844});
  const row=page.getByRole('row').filter({hasText:'Dripping tap'});
  await row.locator('input[type=file]').setInputFiles(file);
  await retry.click();
  await row.getByRole('button',{name:'Photo',exact:true}).waitFor();
  assert.equal(rows.length,1);
  assert.equal(attachments.length,1);
  assert.equal(attachments[0].p_request_id,rows[0].id);
  assert.equal(uploads.length,2);
  assert.ok(uploads.every(path=>path.startsWith('/storage/v1/object/maintenance-photos/'+properties[1].landlord_id+'/'+rows[0].id+'/')));
});

test('changing a tenant address removes the old recipient until a fresh search', async t => {
  const sent = [];
  const property = {id:randomUUID(),landlord_id:user.id,name:'North House'};
  const unit = {id:randomUUID(),property_id:property.id,properties:property,unit_number:'A2',
    status:'vacant',bedrooms:2,bathrooms:1,monthly_rent:750};
  const {page,visit} = await journey(t,{session:session(),respond(call) {
    if (call.path === '/rest/v1/properties') return healthy([property]);
    if (call.path === '/rest/v1/units') return healthy([unit]);
    if (call.path.endsWith('/rpc/unit_assigned_staff')) return healthy([]);
    if (call.path.endsWith('/search_tenant_by_email')) return healthy([{email:call.body.p_email,account_found:true}]);
    if (call.path.endsWith('/create_tenant_invite')) { sent.push(call.body.p_email); return healthy(randomUUID()); }
    return accountReads(call,'landlord');
  }});
  await page.setViewportSize({width:1366,height:900});
  await visit('client.html');
  const button = name => page.getByRole('button',{name,exact:true}).first();
  await button('Properties').click();
  await button('Open Units').click();
  await button('Assign Tenant').click();
  const email = page.getByLabel('Find or invite tenant by email');
  await email.fill('first@example.invalid');
  await button('Search Tenant').click();
  await button('Send Request').waitFor();
  await email.fill('second@example.invalid');
  await button('Send Request').waitFor({state:'hidden'});
  assert.equal(await page.getByText(/Tenant - first@example.invalid/).count(),0);
  await button('Search Tenant').click();
  await page.getByText(/Tenant - second@example.invalid/).waitFor();
  await button('Send Request').click();
  await button('Send Request').waitFor({state:'hidden'});
  assert.deepEqual(sent,['second@example.invalid']);
});

test('the mobile tenant inbox keeps old link and reference decisions above recent notices', async t => {
  const owner = randomUUID();
  const pending = ['tenant_link_request','tenant_reference_request'].map(type => ({
    id:randomUUID(),profile_id:user.id,landlord_id:owner,type,related_id:randomUUID(),response_status:'pending',
    is_read:true,message:'Decision required',created_at:'2026-01-02'
  }));
  const notices = Array.from({length:80},(_,i) => ({id:randomUUID(),profile_id:user.id,
    message:'Newer notice '+i,type:'reminder',is_read:true,created_at:'2026-02-01'}));
  const {page,visit} = await journey(t,{session:session(),respond(call) {
    const name = call.path.split('/').at(-1);
    if (name === 'notifications' && call.method === 'HEAD') return {...healthy(null),count:notices.filter(n=>!n.is_read).length};
    if (name === 'notifications' && call.method === 'PATCH' && call.url.searchParams.get('id')==='eq.'+notices[0].id) {
      notices[0].is_read = call.body.is_read;
      return healthy(null,204);
    }
    if (name === 'notifications' && call.method === 'GET') {
      return healthy(call.url.searchParams.get('response_status') === 'eq.pending' ? pending : notices);
    }
    if (name === 'tenant_reference_requests') return healthy([{id:pending[1].related_id,landlord_id:owner,
      requester_name:'Fixture Agent',requester_email:'agent@example.invalid',purpose:'Lease renewal',consent_status:'pending'}]);
    if (name === 'tenant_landlord_relationships' || name === 'tenant_unit_contacts') return healthy([]);
    return accountReads(call,'tenant');
  }});
  await visit('client.html');
  await page.getByRole('button',{name:'Notifications',exact:true}).first().click();
  for (const name of ['Accept','Approve Reference']) {
    const button = page.getByRole('button',{name,exact:true}).first();
    await button.waitFor();
    assert.ok(await button.isEnabled());
  }
  const text = await page.locator('body').innerText();
  assert.ok(text.indexOf('Fixture Agent') > 0 && text.indexOf('Newer notice 0') > text.indexOf('Fixture Agent'));
  await measureTenantPage(t,page,'Notifications');
  const inbox = page.locator('[data-tenant-alerts]');
  assert.equal(await inbox.locator('[data-tenant-alert]').count(),82);
  assert.equal(await inbox.locator('[data-decision=pending]').count(),2);
  assert.equal(await inbox.locator('[role=button] button').count(),0);
  assert.equal(await inbox.locator('[data-tenant-notice]').first().getAttribute('tabindex'),'0');
  assert.match(await inbox.locator('[data-tenant-alert-count]').innerText(),/\b0\b/);
  assert.equal(await inbox.getByRole('button',{name:'Mark All Read',exact:true}).isDisabled(),true);
  assert.equal(await inbox.getByRole('button',{name:'Reject',exact:true}).count(),2);
  await inbox.getByText('agent@example.invalid',{exact:true}).waitFor();
  await inbox.getByText('Lease renewal',{exact:true}).waitFor();
  notices[0].is_read = false;
  await page.locator('[x-data="mushavoApp()"]').evaluate(async el=>{
    const app = Alpine.$data(el);
    await app.loadNotifications();
    await app.loadUnreadCount(app.profile.id);
  });
  const unread = inbox.locator('[data-tenant-alert-count] strong');
  await unread.filter({hasText:'1'}).waitFor();
  await inbox.locator('[data-tenant-notice]').filter({hasText:'Newer notice 0'}).press('Space');
  await unread.filter({hasText:'0'}).waitFor();
  assert.equal(notices[0].is_read,true);
  assert.equal(await inbox.locator('[data-decision=pending]').count(),2);
});

test('accepted admin staff countries survive an interrupted save and retry together', async t => {
  const zw = {id:randomUUID(),name:'Zimbabwe',code:'ZW',currency_code:'USD'};
  const za = {id:randomUUID(),name:'South Africa',code:'ZA',currency_code:'ZAR'};
  const member = {id:randomUUID(),role:'admin_staff',full_name:'Test colleague',
    email:'team@example.invalid',country_id:zw.id,staff_subscription_status:'active'};
  let assigned = [zw.id,country.id], attempts = 0;
  const rpc = '/rest/v1/rpc/save_admin_staff_countries';
  const {page,visit,calls} = await journey(t,{session:session(),respond(call) {
    if (call.path === '/rest/v1/countries') return healthy([country,za,zw]);
    if (call.method === 'GET' && call.path === '/rest/v1/profiles' && call.url.searchParams.get('role') === 'eq.admin_staff') return healthy([member]);
    if (call.method === 'GET' && call.path === '/rest/v1/admin_staff_country_assignments') {
      return healthy(assigned.map(country_id=>({staff_profile_id:member.id,country_id})));
    }
    if (call.path === rpc) {
      if (++attempts === 1) return healthy({message:'Assignment interrupted'},400);
      assigned = call.body.p_country_ids;
      member.full_name = call.body.p_full_name;
      return healthy(member.id);
    }
    return accountReads(call,'super_admin');
  }});
  await visit('client.html');
  const button = name => page.getByRole('button',{name,exact:true}).first();
  await button('Open navigation').click();
  await button('Staff').click();
  const row = page.locator('#super-admin-team').getByRole('row').filter({hasText:member.email});
  await row.getByRole('button',{name:'Edit',exact:true}).click();
  const editor = page.locator('section').filter({has:page.getByRole('heading',{name:'Edit Admin Staff'})}).last();
  const check = name => editor.getByRole('checkbox',{name,exact:true});
  const fullName = editor.getByRole('textbox',{name:'Full name'});
  await fullName.fill('Updated colleague');
  await check(country.name).uncheck();
  await check(za.name).check();
  const save = editor.getByRole('button',{name:'Save',exact:true});
  await save.click();
  await editor.getByText('Assignment interrupted').waitFor();
  assert.equal(await fullName.inputValue(),'Updated colleague');
  assert.equal(await check(country.name).isChecked(),false);
  assert.ok(await check(zw.name).isChecked() && await check(za.name).isChecked());
  assert.deepEqual(assigned,[zw.id,country.id]);
  await save.click();
  await row.getByText('Updated colleague').waitFor();
  assert.match(await row.innerText(),/Zimbabwe, South Africa/);
  assert.equal(attempts,2);
  for (const {body} of calls.filter(c=>c.path===rpc)) {
    assert.equal(body.p_staff_id,member.id);
    assert.deepEqual(body.p_expected_country_ids,[zw.id,country.id]);
    assert.deepEqual(body.p_country_ids,[zw.id,za.id]);
  }
  assert.ok(!calls.some(c=>!['GET','HEAD'].includes(c.method) &&
    ['/rest/v1/profiles','/rest/v1/admin_staff_country_assignments'].includes(c.path)));
});

test('a PMC leader edits a B employee from portfolio A with only the assigned B properties', async t => {
  const company = {id:randomUUID(),leader_profile_id:user.id,company_name:'Fixture PMC',subscription_status:'active'};
  const owners = ['A','B'].map(name => ({id:randomUUID(),full_name:'Owner '+name}));
  const properties = ['A','B','Extra B'].map((name,i) => ({id:randomUUID(),name:'Building '+name,landlord_id:owners[i?1:0].id}));
  const grants = owners.map((o,i) => ({landlord_id:o.id,landlord:o,management_company_id:company.id,status:'approved',
    all_properties:i===0,property_ids:i ? [properties[1].id] : [],can_view_properties:true}));
  const employee = {id:randomUUID(),landlord_id:owners[1].id,full_name:'Employee',email:'employee@example.invalid'};
  const member = {...grants[1],id:randomUUID(),staff_profile_id:employee.id,staff_profile:employee};
  const writes = [];
  const {page,visit} = await journey(t,{session:session(),respond(call) {
    if (call.path === '/rest/v1/management_companies') return healthy([company]);
    if (call.path === '/rest/v1/management_landlord_permissions') return healthy(grants);
    if (call.path === '/rest/v1/properties') return healthy(properties);
    if (call.path === '/rest/v1/management_staff_permissions') {
      if (call.method==='PATCH') { writes.push(call.body); return healthy([{id:member.id}]); }
      return healthy([member]);
    }
    return accountReads(call,'management_leader');
  }});
  await page.setViewportSize({width:1366,height:900});
  await visit('client.html');
  const button = name => page.getByRole('button',{name,exact:true});
  await button('Staff').first().click();
  await page.getByRole('row').filter({hasText:employee.email}).getByRole('button',{name:'Edit',exact:true}).click();
  const box = name => page.getByRole('checkbox',{name,exact:true});
  await box('Building B').waitFor();
  assert.equal(await box('Building B').isChecked(),true);
  assert.equal(await box('All properties').isDisabled(),true);
  assert.equal(await box('Building A').count(),0);
  assert.equal(await box('Building Extra B').count(),0);
  await button('Save Permissions').click();
  await button('Save Permissions').waitFor({state:'hidden'});
  assert.deepEqual(writes.map(row=>row.property_ids),[[properties[1].id]]);
});

for (const mobile of [false,true]) for (const editing of [false,true]) {
  test('MC6.1 '+(mobile?'mobile':'desktop')+' downgrade locks and reviews a '+(editing?'foreign property edit':'new property draft'), async t => {
    const abroad = {id:randomUUID(),name:'South Africa',code:'ZA',currency_code:'ZAR'};
    const properties = editing ? [{id:randomUUID(),landlord_id:user.id,name:'Fixture House',address:'Original',
      city:'Cape Town',country_id:abroad.id,currency_code:'ZAR',effective_currency_code:'ZAR'}] : [];
    const growth = {landlord_id:user.id,status:'active',subscription_plan:'growth',property_limit:6,unit_limit:35,expires_at:'2099-12-31'};
    let plan = growth;
    const {page,visit,calls} = await journey(t,{session:session(),touch:mobile,respond(call) {
      if (call.path === '/rest/v1/countries') return healthy([country,abroad]);
      if (call.path === '/rest/v1/landlord_subscriptions') return healthy([plan]);
      if (call.path.endsWith('/rpc/property_market_settings')) {
        return healthy([{country_id:country.id,default_currency_code:'USD',multi_country:plan === growth}]);
      }
      if (call.path === '/rest/v1/properties') {
        if (call.method === 'GET') return healthy(properties);
        if (call.method === 'POST' && !editing) {
          properties.push({id:randomUUID(),...call.body,effective_currency_code:'USD'});
          return healthy(null,204);
        }
        if (call.method === 'PATCH' && editing) {
          Object.assign(properties[0],call.body);
          return healthy([{id:properties[0].id}]);
        }
      }
      return accountReads(call,'landlord');
    }});
    await page.setViewportSize({width:1366,height:900});
    await visit('client.html');
    await page.getByRole('button',{name:'Properties',exact:true}).first().click();
    if (mobile) await page.setViewportSize({width:360,height:760});
    if (editing) await page.getByRole('article').filter({hasText:'Fixture House'}).getByRole('button',{name:'Edit',exact:true}).click();
    else await page.getByRole('button',{name:'Add Property',exact:true}).click();
    const form = page.locator('[data-property-form]');
    const location = form.locator('[data-property-country]');
    const currency = form.locator('[data-property-currency]');
    const address = form.getByLabel('Address',{exact:true});
    const city = form.getByLabel('City',{exact:true});
    const submit = form.locator('[type=submit]');
    const writes = () => calls.filter(c => c.path === '/rest/v1/properties' && ['POST','PATCH'].includes(c.method));
    await currency.waitFor();
    await location.selectOption(editing ? country.id : abroad.id);
    await currency.selectOption('EUR');
    await form.getByLabel('Property name').fill('Draft House');
    await address.fill('25 Garden Road');
    await city.fill(editing ? 'Kuala Lumpur' : 'Cape Town');

    // The application reloads the subscription through the fixture. Leave the draft open.
    plan = {...growth,subscription_plan:'free',property_limit:1,unit_limit:1};
    await page.locator('[x-data="mushavoApp()"]').evaluate((el,subscription) => {
      Alpine.$data(el).handleRealtimeChange({table:'landlord_subscriptions',eventType:'UPDATE',new:subscription});
    },plan);
    const review = form.getByRole('checkbox');
    await review.waitFor();
    await page.waitForFunction(id => document.querySelector('[data-property-country]')?.value === id,editing ? abroad.id : country.id);
    assert.ok(await location.isDisabled());
    assert.equal(await currency.count(),0);
    assert.equal(await address.inputValue(),'25 Garden Road');
    assert.equal(await city.inputValue(),editing ? 'Kuala Lumpur' : 'Cape Town');
    assert.ok(await submit.isDisabled());
    assert.equal(await review.isChecked(),false);
    assert.ok(await form.evaluate(el => el.getBoundingClientRect().right <= innerWidth && document.documentElement.scrollWidth <= innerWidth));
    const lock = form.locator('[data-country-lock]');
    if (mobile) await lock.tap();
    else await lock.hover();
    await lock.getByRole('tooltip').filter({hasText:'Upgrade to use multiple countries.'}).waitFor();
    const corrected = editing ? 'Cape Town' : 'Kuala Lumpur';
    await city.fill(corrected);
    assert.equal(writes().length,0);
    await review.check();
    await submit.click();
    await form.waitFor({state:'hidden'});
    assert.equal(writes().length,1);
    const [write] = writes();
    const fields = {name:'Draft House',address:'25 Garden Road',city:corrected};
    assert.equal(write.method,editing ? 'PATCH' : 'POST');
    assert.deepEqual(write.body,editing ? fields : {...fields,landlord_id:user.id,country_id:country.id});
    if (editing) {
      assert.equal(write.url.searchParams.get('id'),'eq.'+properties[0].id);
      assert.equal(write.url.searchParams.get('landlord_id'),'eq.'+user.id);
      assert.deepEqual([properties[0].country_id,properties[0].currency_code],[abroad.id,'ZAR']);
    }
    assert.ok(!calls.some(c=>c.path === '/rest/v1/profiles' && c.method === 'PATCH'));
  });
}

for (const mobile of [false,true]) {
  for (const lease of [false,true]) {
    test(`MC6.1 ${mobile?'mobile':'desktop'} downgrade blocks stale ${lease?'lease and deposit':'unit rent'} amounts`, async t => {
      const owner = {...user,role:'landlord',country_id:country.id,full_name:'Test owner',default_currency_code:'MYR'};
      const away = {id:randomUUID(),name:'South Africa',code:'ZA',currency_code:'ZAR'};
      const property = {id:randomUUID(),landlord_id:owner.id,name:'Test House',country_id:away.id,currency_code:'ZAR'};
      const unit = {id:randomUUID(),property_id:property.id,unit_number:'A',status:'vacant',monthly_rent:7500,currency_code:'ZAR'};
      const tenant = {id:randomUUID(),landlord_id:owner.id,full_name:'Test resident',profile_id:randomUUID(),invite_accepted:true};
      const paid = {landlord_id:owner.id,status:'active',subscription_plan:'growth',expires_at:'2099-12-31',property_limit:6,unit_limit:35};
      const free = {...paid,subscription_plan:'free',property_limit:1,unit_limit:1};
      let plan = paid;
      const writes = [];
      const {page,visit} = await journey(t,{session:session(),touch:mobile,respond(call) {
        if (call.method === 'GET') {
          if (call.path === '/rest/v1/countries') return healthy([country,away]);
          if (call.path === '/rest/v1/profiles') return healthy([owner]);
          if (call.path === '/rest/v1/landlord_subscriptions') return healthy([plan]);
          if (call.path === '/rest/v1/properties') return healthy([{...property,effective_currency_code:plan===paid?'ZAR':'MYR'}]);
          if (call.path === '/rest/v1/units') return healthy(lease?[unit]:[]);
          if (call.path === '/rest/v1/tenants') return healthy([tenant]);
        }
        if (call.method==='POST' && call.path===(lease?'/rest/v1/leases':'/rest/v1/units')) {
          writes.push(call.body);
          return lease ? healthy({id:randomUUID(),landlord_id:owner.id},201) : healthy(null,204);
        }
        return accountReads(call,'landlord');
      }});
      await page.setViewportSize({width:1366,height:900});
      await visit('client.html');
      const button = name => page.getByRole('button',{name,exact:true});
      await button(lease?'Leases':'Properties').first().click();
      if (mobile) await page.setViewportSize({width:390,height:844});
      if (!lease) await button('Open Units').click();
      const label = lease?'Add Lease':'Add Unit';
      const open = button(label).and(page.locator('button[type="button"]'));
      const save = button(label).and(page.locator('button[type="submit"]'));
      const rent = page.getByLabel(lease?'Rent':'Monthly rent',{exact:true}).filter({visible:true});
      const form = save.locator('xpath=ancestor::form');
      const select = name => form.getByRole('combobox',{name,exact:true});
      const deposit = page.getByLabel('Deposit',{exact:true}).filter({visible:true});
      const depositPaid = page.getByRole('checkbox',{name:/Full deposit already paid/});
      await open.click();
      if (lease) {
        await select('Tenant').selectOption(tenant.id);
        await select('Property').selectOption(property.id);
        await select('Vacant unit').selectOption(unit.id);
        await form.getByLabel('Start date',{exact:true}).fill('2027-01-01');
        await form.getByLabel('End date',{exact:true}).fill('2027-12-31');
        await deposit.fill('3000');
        await depositPaid.check();
      } else {
        await page.getByLabel('Unit number',{exact:true}).filter({visible:true}).fill('A');
        await rent.fill('7500');
      }
      assert.equal(await rent.getAttribute('aria-description'),'ZAR');
      assert.equal(await rent.inputValue(),'7500');

      // Trigger the subscription handler without refreshing the property list or editing the draft.
      plan = free;
      await page.locator('[x-data="mushavoApp()"]').evaluate((el,event) => Alpine.$data(el).handleRealtimeChange(event),
        {table:'landlord_subscriptions',eventType:'UPDATE',old:paid,new:free});
      await page.waitForFunction(() => Alpine.$data(document.querySelector('[x-data="mushavoApp()"]')).subscription?.subscription_plan==='free');
      await save.click();
      await page.getByText(lease?/Select the unit again and enter the agreed rent/:/The property currency changed\. Cancel this draft/).filter({visible:true}).first().waitFor();
      assert.equal(writes.length,0);
      assert.equal(await rent.getAttribute('aria-description'),'ZAR');
      if (lease) {
        await select('Vacant unit').selectOption('');
        await select('Vacant unit').selectOption(unit.id);
        assert.equal(await deposit.inputValue(),'0');
        assert.equal(await depositPaid.isChecked(),false);
      } else {
        await button('Cancel').click();
        await rent.waitFor({state:'hidden'});
        await open.click();
        await page.getByLabel('Unit number',{exact:true}).filter({visible:true}).fill('A');
      }
      assert.equal(await rent.getAttribute('aria-description'),'MYR');
      assert.equal(await rent.inputValue(),lease?'':'0');
      await rent.fill('1800');
      await save.click();
      await save.waitFor({state:'hidden'});
      assert.equal(writes.length,1);
      assert.deepEqual([writes[0].monthly_rent,writes[0].currency_code],[1800,'MYR']);
      if (lease) assert.deepEqual([writes[0].deposit_amount,writes[0].deposit_paid],[0,false]);
    });
  }
}

for (const paid of [false,true]) {
  test((paid ? 'Paid' : 'Free')+' property country and currency stay with the property on create and edit', async t => {
    const second = {id:randomUUID(),name:'South Africa',code:'ZA',currency_code:'ZAR'};
    const properties = paid ? [{id:randomUUID(),landlord_id:user.id,name:'Home building',
      country_id:country.id,currency_code:null,effective_currency_code:'USD'}] : [];
    const {page,visit,calls} = await journey(t,{session:session(),touch:!paid,respond(call) {
      if (call.path === '/rest/v1/countries') return healthy([country,second]);
      if (call.path === '/rest/v1/landlord_subscriptions') return healthy([{
        landlord_id:user.id,status:'active',subscription_plan:paid?'growth':'free',
        property_limit:paid?5:1,expires_at:'2099-12-31'
      }]);
      if (call.path.endsWith('/rpc/property_market_settings')) {
        return healthy([{country_id:country.id,default_currency_code:'USD',multi_country:paid}]);
      }
      if (call.path === '/rest/v1/properties') {
        if (call.method==='GET') return healthy(properties);
        if (call.method==='PATCH') {
          const row = properties.find(p=>call.url.searchParams.get('id')==='eq.'+p.id);
          if (!row || call.url.searchParams.get('landlord_id')!=='eq.'+row.landlord_id) return healthy([]);
          Object.assign(row,call.body);
          row.effective_currency_code = row.currency_code || 'USD';
          return healthy([{id:row.id}]);
        }
        if (call.method==='POST') {
          properties.push({id:randomUUID(),...call.body,effective_currency_code:call.body.currency_code || 'USD'});
          return healthy(null,204);
        }
      }
      return accountReads(call,'landlord');
    }});
    await page.setViewportSize({width:1366,height:900});
    await visit('client.html');
    await page.getByRole('button',{name:'Properties',exact:true}).first().click();
    await page.getByRole('button',{name:'Add Property',exact:true}).click();
    const form = page.locator('[data-property-form]');
    const location = form.locator('select[data-property-country]');
    const currency = form.locator('select[data-property-currency]');
    await page.waitForFunction(id=>document.querySelector('[data-property-country]')?.value===id,country.id);
    if (paid) {
      await location.selectOption(second.id);
      // Choose a currency independent of both the account default and the property's local currency.
      await currency.selectOption('EUR');
      await page.setViewportSize({width:360,height:760});
    } else {
      const lock = form.locator('[data-country-lock]');
      const warning = lock.getByRole('tooltip').filter({hasText:'Upgrade to use multiple countries.'});
      assert.ok(await location.isDisabled());
      assert.equal(await currency.isVisible(),false);
      await lock.hover();
      await warning.waitFor();
      await page.mouse.move(0,0);
      await warning.waitFor({state:'hidden'});
      await lock.focus();
      await warning.waitFor();
      await form.getByLabel('Property name').focus();
      await warning.waitFor({state:'hidden'});
      await page.setViewportSize({width:360,height:760});
      await lock.tap();
      await warning.waitFor();
      assert.ok(await location.isDisabled());
    }
    assert.ok(await form.evaluate(el=>el.getBoundingClientRect().right<=innerWidth && document.documentElement.scrollWidth<=innerWidth));
    await form.getByLabel('Property name').fill('Garden House');
    await form.getByLabel('Address',{exact:true}).fill('1 Garden Road');
    await form.getByLabel('City',{exact:true}).fill(paid?'Cape Town':'Kuala Lumpur');
    await form.locator('[type="submit"]').click();
    await form.waitFor({state:'hidden'});
    const expected = paid?second:country;
    const card = page.getByRole('article').filter({hasText:'Garden House'});
    await card.waitFor();
    assert.ok((await card.innerText()).includes(expected.name));
    assert.ok((await card.innerText()).includes(paid?'EUR':'USD'));
    const writes = calls.filter(c=>c.method==='POST' && c.path==='/rest/v1/properties');
    assert.equal(writes.length,1);
    assert.equal(writes[0].body.country_id,expected.id);
    assert.equal(writes[0].body.currency_code ?? null,paid?'EUR':null);
    assert.equal(writes[0].body.landlord_id,user.id);
    assert.equal(calls.some(c=>c.method==='PATCH' && c.path==='/rest/v1/profiles'),false);
    if (paid) {
      await page.locator('[data-property-country-filter]').selectOption(second.id);
      assert.equal(await page.getByRole('article').filter({hasText:'Home building'}).count(),0);
    }
    await card.getByRole('button',{name:'Edit',exact:true}).click();
    await form.waitFor();
    await page.waitForFunction(id=>document.querySelector('[data-property-country]')?.value===id,expected.id);
    if (paid) {
      assert.equal(await currency.inputValue(),'EUR');
      await currency.selectOption('');
      await location.selectOption(country.id);
    } else assert.ok(await location.isDisabled());
    await form.getByLabel('Property name').fill('Garden Annex');
    await form.locator('[type="submit"]').click();
    await form.waitFor({state:'hidden'});
    const edited = page.getByRole('article').filter({hasText:'Garden Annex'});
    await edited.waitFor();
    assert.match(await edited.innerText(),/Malaysia.*USD/);
    const patch = calls.find(c=>c.method==='PATCH' && c.path==='/rest/v1/properties');
    if (paid) {
      assert.equal(patch.body.country_id,country.id);
      assert.equal(patch.body.currency_code,null);
    } else {
      assert.ok(!('country_id' in patch.body) && !('currency_code' in patch.body));
    }
    assert.equal(calls.some(c=>c.method==='PATCH' && c.path==='/rest/v1/profiles'),false);
  });
}

test('a zero property limit is visible and blocks creation without hiding existing property edits', async t => {
  const property = {id:randomUUID(),landlord_id:user.id,name:'Existing building',city:'City',address:'Street'};
  const {page,visit,calls} = await journey(t,{session:session(),respond(call) {
    if (call.path === '/rest/v1/landlord_subscriptions') return healthy([{
      landlord_id:user.id,status:'active',subscription_plan:'custom',expires_at:'2099-12-31',property_limit:0
    }]);
    if (call.path === '/rest/v1/properties' && call.method==='GET') return healthy([property]);
    return accountReads(call,'landlord');
  }});
  const button = name => page.getByRole('button',{name,exact:true});
  await page.setViewportSize({width:1366,height:900});
  await visit('client.html');
  await button('My Account').first().click();
  await page.locator('dt:has-text("Property Limit") + dd').filter({hasText:/^0$/}).waitFor();
  await button('Properties').first().click();
  const building = page.getByRole('article').filter({hasText:property.name});
  await building.waitFor();
  await page.setViewportSize({width:360,height:760});
  await button('Add Property').click();
  await page.getByText(/Property limit reached.*0 properties/).waitFor();
  assert.equal(await page.locator('[data-property-form]').isVisible(),false);
  await building.getByRole('button',{name:'Edit',exact:true}).click();
  assert.equal(await page.getByLabel('Property name',{exact:true}).inputValue(),property.name);
  assert.equal(calls.filter(c=>c.method==='POST' && c.path==='/rest/v1/properties').length,0);
});

test('a PMC employee cannot see property actions withheld by the owner', async t => {
  const owner = randomUUID();
  const company = {id:randomUUID(),subscription_status:'active'};
  const grant = {landlord_id:owner,management_company_id:company.id,status:'approved',all_properties:true,can_view_properties:true};
  const member = {...grant,company,staff_profile_id:user.id,can_add_properties:true,can_edit_properties:true,
    can_archive_properties:true,can_view_units:true};
  const {page,visit} = await journey(t,{session:session(),respond(call) {
    if (call.path === '/rest/v1/profiles' && call.url.searchParams.has('id')) {
      return healthy([{id:user.id,landlord_id:owner,role:'management_staff',email:user.email,full_name:'Employee'}]);
    }
    if (call.path === '/rest/v1/properties') return healthy([{id:randomUUID(),landlord_id:owner,name:'Building A'}]);
    if (call.path === '/rest/v1/management_staff_permissions') return healthy([member]);
    if (call.path === '/rest/v1/management_landlord_permissions') return healthy([grant]);
    return accountReads(call,'management_staff');
  }});
  await page.setViewportSize({width:1366,height:900});
  await visit('client.html');
  const button = name => page.getByRole('button',{name,exact:true});
  await button('Properties').first().click();
  await page.getByRole('article').filter({hasText:'Building A'}).waitFor();
  for (const name of ['Edit','Archive','Add Property','Open Units']) assert.equal(await button(name).count(),0,name);
});

test('an expired personal invitation does not block creating a replacement at a one-person limit', async t => {
  const {page,visit} = await journey(t,{session:session(),respond(call) {
    if (call.path === '/rest/v1/landlord_subscriptions') return healthy([{status:'active',subscription_plan:'starter',expires_at:'2099-01-01',personal_staff_limit:1}]);
    if (call.path === '/rest/v1/invite_tokens') return healthy([{id:randomUUID(),role:'staff',email:'old@example.invalid',
      created_at:'2000-01-01T00:00:00Z',expires_at:'2000-01-03T00:00:00Z',metadata:{staff_type:'landlord'}}]);
    return accountReads(call,'landlord');
  }});
  await page.setViewportSize({width:1366,height:900});
  await visit('client.html');
  const button = name => page.getByRole('button',{name,exact:true});
  await button('Staff').first().click();
  await page.getByRole('row').filter({hasText:'old@example.invalid'}).waitFor();
  await button('Invite Staff').click();
  await button('Create Invite').waitFor();
});

test('tenant review requires new typing after switching reports on mobile',async t => {
  const tenant = {id:randomUUID(),landlord_id:randomUUID(),profile_id:user.id,invite_accepted:true,full_name:'Fixture Tenant'};
  const lease = {id:randomUUID(),landlord_id:tenant.landlord_id,tenant_id:tenant.id,unit_id:randomUUID(),status:'active',
    units:{unit_number:'1',properties:{name:'Building'}},monthly_rent:500,start_date:'2025-01-01',end_date:'2099-01-01'};
  const reports = [1,2].map(i => ({id:randomUUID(),unit_id:lease.unit_id,lease_id:lease.id,tenant_id:tenant.id,
    status:'completed',inspection_type:'routine',revision_number:i,updated_at:'2026-01-0'+i+'T03:00:00Z'}));
  reports[1].revises_inspection_id = reports[0].id;
  const submitted = [];
  const {page,visit} = await journey(t,{session:session(),respond(call) {
    const name = call.path.split('/').pop();
    if (name === 'tenants') return healthy([tenant]);
    if (name === 'leases') return healthy([lease]);
    if (name === 'tenant_landlord_relationships') return healthy([{landlord_id:tenant.landlord_id,landlord_name:'Owner'}]);
    if (name === 'tenant_unit_contacts') return healthy([]);
    if (name === 'get_my_property_inspections') return healthy(reports);
    if (name === 'sign_inspection_version') {
      submitted.push(call.body);
      reports[1].tenant_signed_at = '2026-01-05T00:00:00Z';
      return healthy(reports[1]);
    }
    return accountReads(call,'tenant');
  }});
  await visit('client.html');
  const report = index => page.locator('#tenant-inspection-'+reports[index].id);
  const reviewLink = page.locator('[data-review-link]');
  await reviewLink.filter({hasText:'2'}).waitFor();
  assert.equal(await reviewLink.getAttribute('href'),'#tenant-review-'+reports[0].id);
  const open = index => report(index).getByRole('button',{name:'Review & Sign'}).click();
  const input = page.getByPlaceholder('Type your full name to sign');
  const sign = page.getByRole('button',{name:'Sign Inspection',exact:true});
  await open(0);
  assert.equal(await sign.isEnabled(),false);
  assert.equal(await report(0).getByRole('button',{name:'Hide Details'}).getAttribute('aria-expanded'),'true');
  await input.fill('First');
  await open(1);
  assert.equal(await input.inputValue(),'');
  assert.equal(await sign.isEnabled(),false);
  await input.fill('Revision');
  await report(1).getByText('View previous version and evidence').click();
  assert.equal(await input.inputValue(),'');
  await open(1);
  await input.fill('  ');
  assert.equal(await sign.isEnabled(),false);
  await input.fill('New input');
  await sign.click();
  await report(1).getByRole('button',{name:'View Details'}).waitFor();
  await reviewLink.filter({hasText:'1'}).waitFor();
  assert.deepEqual(submitted,[{p_inspection_id:reports[1].id,p_expected_updated_at:reports[1].updated_at,p_signature_name:'New input'}]);
});

test('move-out comparison offers only the current tenancy',async t => {
  const property = {id:randomUUID(),landlord_id:user.id,name:'Test House'};
  const unit = {id:randomUUID(),unit_number:'A3',property_id:property.id,properties:property,status:'occupied',monthly_rent:500,bedrooms:2,bathrooms:1};
  const lease = {id:randomUUID(),tenant_id:randomUUID(),unit_id:unit.id,landlord_id:user.id,tenants:{full_name:'Tenant A3'},
    status:'active',monthly_rent:500,start_date:'2025-01-01',end_date:'2099-12-31'};
  const current = {id:randomUUID(),unit_id:unit.id,lease_id:lease.id,tenant_id:lease.tenant_id,
    property_id:property.id,landlord_id:user.id,status:'locked',inspection_type:'move_in',summary_notes:'Current inspection'};
  const earlier = {...current,id:randomUUID(),lease_id:randomUUID(),tenant_id:randomUUID(),summary_notes:'Prior inspection'};
  const {page,visit} = await journey(t,{session:session(),respond(call) {
    const name = call.path.split('/').pop();
    if (name === 'properties') return healthy([property]);
    if (name === 'units') return healthy([unit]);
    if (name === 'leases') return healthy([lease]);
    if (name === 'unit_assigned_staff') return healthy([]);
    if (name === 'property_inspections') return healthy([earlier,current]);
    return accountReads(call,'landlord');
  }});
  await page.setViewportSize({width:1366,height:900});
  await visit('client.html');
  const button = name => page.getByRole('button',{name,exact:true}).first();
  await button('Properties').click();
  await button('Open Units').click();
  await page.getByRole('row').filter({hasText:'A3'}).getByRole('button',{name:'View',exact:true}).click();
  await page.getByText('Current inspection',{exact:true}).waitFor();
  await button('Move-out Inspection').click();
  const comparison = page.getByLabel('Compare with inspection');
  await comparison.waitFor();
  assert.deepEqual(await comparison.locator('option').evaluateAll(list=>list.map(o=>o.value)),['',current.id]);
  assert.equal(await comparison.inputValue(),current.id);
});

test('admin invitations expire separately from plans and only fresh links can be shared', async t => {
  const zw = {id:randomUUID(),name:'Zimbabwe',code:'ZW',currency_code:'USD'};
  const routes = [
    ['landlord','Landlords','landlord-management'], ['staff','IPM','staff'],
    ['management_leader','PMC','management'], ['admin_staff','Staff','team']
  ];
  const invites = routes.map(([role])=>({
    id:randomUUID(),role,email:role+'@example.invalid',country_id:country.id,token:randomUUID(),
    created_at:'2001-01-01T04:00:00Z',expires_at:'2001-01-03T04:00:00Z',used:false,
    metadata:{full_name:'Invitee',company_name:'Supplier',staff_type:'freelancer',country_ids:[country.id,zw.id]}
  }));
  const {page,visit,calls} = await journey(t,{session:session(),respond(call) {
    if (call.path === '/rest/v1/countries') return healthy([country,zw]);
    if (call.path === '/rest/v1/invite_tokens') {
      if (call.method === 'POST') {
        const fresh = {...call.body,id:randomUUID(),created_at:new Date().toISOString(),used:false};
        invites.push(fresh);
        return healthy(fresh,201);
      }
      const query = call.url.searchParams;
      return healthy(invites.filter(i=>'eq.'+i.role===query.get('role') &&
        (!query.has('id') || ('eq.'+i.id===query.get('id') && !i.used))));
    }
    return accountReads(call,'super_admin');
  }});
  await visit('client.html');
  const button = name => page.getByRole('button',{name,exact:true}).first();
  for (const [role,nav,id] of routes) {
    await button('Open navigation').click();
    await button(nav).click();
    const row = page.locator('#super-admin-'+id).getByRole('row').filter({hasText:role+'@example.invalid'});
    await row.getByText('Invite expired',{exact:true}).first().waitFor();
    const menu = row.locator('[data-row-actions] summary');
    if (await menu.isVisible()) await menu.click();
    assert.equal(await row.getByRole('button',{name:/^Copy|^QR$/}).count(),0);
    await row.getByRole('button',{name:'Replace invite'}).click();
    await page.locator('input[type=email]:visible').first().waitFor();
    assert.equal(await page.locator('input[type=email]:visible').first().inputValue(),role+'@example.invalid');
    if (role !== 'admin_staff') await button(role === 'landlord' ? 'Close' : 'Cancel').click();
  }
  for (const name of [country.name,zw.name]) assert.ok(await page.getByRole('checkbox',{name,exact:true}).isChecked());
  await button('Create Invite').click();
  await page.getByText('Invite link created',{exact:true}).waitFor();
  const fresh = invites.at(-1);
  assert.equal(fresh.role,'admin_staff');
  assert.deepEqual(fresh.metadata.country_ids,[country.id,zw.id]);
  assert.notEqual(fresh.token,invites[3].token);
  await button('View QR').click();
  const qr = page.getByRole('dialog');
  await qr.getByText('#invite='+fresh.token).waitFor();
  await measureEditor(t,page,qr,'Invite QR');
  fresh.used = true;
  await qr.getByRole('button',{name:'Copy Link'}).click();
  await qr.waitFor({state:'hidden'});
  await page.getByText('Refresh to check this invitation before continuing.').first().waitFor();
  assert.equal(await page.getByText('#invite='+fresh.token).count(),0);
  assert.deepEqual(calls.filter(c=>c.path.endsWith('/invite_tokens') && c.method!=='GET').map(c=>c.method),['POST']);
});

for (const partner of [false,true]) {
  test((partner ? 'IPM fees' : 'landlord rent')+' filter and export by ID when names match',async t => {
    const world = [500,700].map((amount,i) => {
      const id = randomUUID();
      const grant = {id:randomUUID(),landlord_id:id,landlord:{id,full_name:'Same name'},staff_profile_id:user.id,
        status:'approved',all_properties:true,can_view_properties:true,can_view_units:true,can_view_payments:true};
      const currency_code = i ? 'USD' : 'ZAR';
      const payment = {id:randomUUID(),currency_code,payment_date:'2026-01-12',amount_paid:amount,receipt_number:'Receipt '+i,
        payment_method:'cash',payment_purpose:'rent',notes:'Entry '+i,
        leases:{id:randomUUID(),landlord_id:user.id,tenants:{full_name:'Resident '+i},
          units:{id:randomUUID(),property_id:id,unit_number:'12',properties:{id,name:'Terrace'}}}};
      const fee = {id:randomUUID(),currency_code,landlord_id:id,partner_type:'ipm',partner_staff_id:user.id,amount_paid:amount,
        paid_at:'2026-01-12',period_start:'2026-01-01',period_end:'2026-01-31',notes:'Entry '+i};
      return {id,grant,payment,fee,amount,currency_code};
    });
    const {page,visit,calls} = await journey(t,{session:session(),respond(call) {
      if (call.path.endsWith('/record_audit_event')) return healthy(true);
      if (partner) {
        if (call.path==='/functions/v1/currency-rates') {
          return healthy({base:'USD',asOf:new Date().toISOString(),rates:{USD:1,ZAR:18}});
        }
        if (call.path === '/rest/v1/profiles') {
          if (call.url.searchParams.get('id')?.startsWith('in.')) return healthy(world.map(row=>row.grant.landlord));
          return healthy([{id:user.id,role:'staff',staff_type:'freelancer',landlord_id:world[0].id,
            email:user.email,full_name:'Portfolio Manager',country_id:country.id,default_currency_code:'ZAR',staff_subscription_status:'active'}]);
        }
        if (call.path === '/rest/v1/staff_permissions') return healthy(world.map(row=>row.grant));
        if (call.path === '/rest/v1/partner_payments') return healthy(world.map(row=>row.fee));
      } else if (call.path === '/rest/v1/payments') return healthy(world.map(row=>row.payment));
      return accountReads(call,partner?'staff':'landlord');
    }});
    await page.setViewportSize({width:1366,height:900});
    await visit('client.html');
    const button = name => page.getByRole('button',{name,exact:true});
    await button(partner?'Personal Finance':'Finance').first().click();
    const filter = page.locator('select[x-model="finance.filters.property"]');
    const options = filter.locator('option:not([value=""])');
    await options.nth(1).waitFor({state:'attached'});
    const labels = await options.allTextContents();
    assert.equal(new Set(labels).size,2);
    assert.ok(labels.every(label=>label.startsWith(partner?'Same name':'Terrace')));
    const total = page.getByRole('article').filter({hasText:partner?'Total Received':'Total Revenue'});
    assert.match(await total.innerText(),/ZAR 500/);
    assert.match(await total.innerText(),/USD 700/);
    if (partner) {
      for (const name of ['fee','statement']) {
        const currency = page.locator('select[data-'+name+'-currency]');
        assert.equal(await currency.inputValue(),'ZAR');
        await currency.selectOption('EUR');
        assert.equal(await currency.inputValue(),'EUR');
      }
      await page.locator('select[data-finance-target]').selectOption('USD');
      await page.locator('[data-convert-revenue]').click();
      await page.locator('[data-estimated-revenue]').filter({hasText:/USD 727\.78/}).waitFor();
      const rates = calls.filter(c=>c.path==='/functions/v1/currency-rates');
      assert.equal(rates.length,1);
      assert.deepEqual(rates[0].body.currencies.sort(),['USD','ZAR']);
      assert.deepEqual(Object.keys(rates[0].body),['currencies']);
      assert.match(await total.innerText(),/ZAR 500/);
      assert.match(await total.innerText(),/USD 700/);
    } else assert.equal(await page.locator('[data-convert-revenue]').isVisible(),false);
    const checkMobileNote = async i => {
      const note = page.getByText('Entry '+i,{exact:true});
      const row = page.locator('tbody tr').filter({has:note});
      const toggle = row.locator('[data-row-toggle]');
      await toggle.waitFor();
      if (await toggle.getAttribute('aria-expanded') === 'false') await toggle.click();
      await note.waitFor();
    };
    for (const [i,group] of world.entries()) {
      if (i) await page.setViewportSize({width:390,height:844});
      await filter.selectOption(group.id);
      if (i) await checkMobileNote(i);
      else await page.getByText('Entry '+i,{exact:true}).waitFor();
      assert.equal(await page.getByText('Entry '+(1-i),{exact:true}).count(),0);
      assert.match(await total.innerText(),new RegExp(String(group.amount)));
      const caption = await filter.locator('option:checked').innerText();
      const [download] = await Promise.all([page.waitForEvent('download'),button('Download CSV').click()]);
      const csv = fs.readFileSync(await download.path(),'utf8');
      assert.equal(csv.split('\n').length,2);
      assert.ok(csv.includes(caption));
      assert.ok(csv.includes('"'+group.currency_code+'","'+group.amount+'"'));
      assert.ok(csv.includes('Entry '+i));
      assert.ok(!csv.includes('Entry '+(1-i)));
    }
    // A refresh that loses the selected group must not broaden a report to everyone.
    const removed = world.pop();
    await button('Refresh').click();
    const unavailable = filter.locator('option[disabled]');
    await unavailable.waitFor({state:'attached'});
    assert.equal(await filter.inputValue(),removed.id);
    assert.equal(await button('Download CSV').isDisabled(),true);
    world.push(removed);
    await button('Refresh').click();
    await checkMobileNote(1);
    assert.equal(await filter.inputValue(),removed.id);
    assert.equal(await page.getByText('Entry 0',{exact:true}).count(),0);
  });
}

test('pending rent distinguishes exact proof from one cent short and keeps both balances due', async t => {
  const leases = ['Exact proof','Partial proof'].map((full_name,i) => ({
    id:randomUUID(),tenant_id:randomUUID(),landlord_id:user.id,unit_id:randomUUID(),status:'active',
    units:{unit_number:String(i+1),properties:{name:'Sample house'}},tenants:{full_name},
    monthly_rent:850.10,start_date:'2025-01-01',end_date:'2099-12-31'
  }));
  const {page,visit} = await journey(t,{session:session(),respond(call) {
    if (call.path === '/rest/v1/leases') return healthy(leases);
    if (call.path.endsWith('/get_active_rent_periods') && call.url.searchParams.get('offset') === '0') {
      return healthy(leases.map((lease,i) => ({lease_id:lease.id,period_start:'2025-01-01',
        charged:850.10,verified_paid:100.04,submitted:i ? 750.05 : 750.06})));
    }
    return accountReads(call,'landlord');
  }});
  await page.setViewportSize({width:1366,height:900});
  await visit('client.html');
  await page.getByRole('button',{name:'Payments',exact:true}).first().click();
  await page.getByRole('button',{name:/^Pending Rent/}).click();
  for (const [name,submission,status] of [
    ['Exact proof',/750[.,]06/,'Awaiting review'], ['Partial proof',/750[.,]05/,'Partially submitted']
  ]) {
    const row = page.getByRole('row').filter({hasText:name});
    await row.getByRole('button',{name:'Review submission'}).waitFor();
    const cells = row.getByRole('cell');
    assert.match(await cells.nth(5).innerText(),submission);
    assert.match(await cells.nth(6).innerText(),/750[.,]06/);
    assert.equal(await cells.nth(7).innerText(),status);
  }
  const rent = page.getByRole('heading',{name:'Pending Rent Details',exact:true}).locator('xpath=ancestor::section[1]');
  await measureLedger(t,page,rent,'Pending balances');
  const summary = page.locator('[data-pending-summary]');
  await measureLedger(t,page,summary.filter({hasText:'Currency unrecorded (2)'}),'Rent summary');
  const payments = page.locator('[data-owner-payments]');
  await measureLedger(t,page,payments,'Payments');
  const loaded = summary.filter({hasText:'Currency unrecorded (2)'});
  await loaded.waitFor();
  assert.deepEqual(await loaded.locator('dd').allTextContents(),['Currency unrecorded (2)','2','2','2']);
  await page.setViewportSize({width:768,height:900});
  const resume = Promise.withResolvers();
  await page.route(api.origin+'/rest/v1/rpc/get_active_rent_periods**',async route=>{
    await resume.promise;
    return route.fallback();
  });
  try {
    await payments.getByRole('button',{name:'Refresh',exact:true}).click();
    await summary.getByText('Loading...',{exact:true}).waitFor();
    assert.equal(await summary.getAttribute('aria-busy'),'true');
    assert.deepEqual(await summary.locator('dd').allTextContents(),['Loading...','—','—','—']);
    assert.equal(await rent.getByText('No pending rent payments.',{exact:true}).isVisible(),false);
  } finally {
    resume.resolve();
  }
  await loaded.waitFor();
  assert.deepEqual(await loaded.locator('dd').allTextContents(),['Currency unrecorded (2)','2','2','2']);
  await page.setViewportSize({width:320,height:800});
  const row = rent.getByRole('row').filter({hasText:'Partial proof'});
  await row.getByRole('button',{name:'Show details'}).waitFor();
  for (const value of [/750[.,]05/,/750[.,]06/,/Partially submitted/]) assert.match(await row.innerText(),value);
  await row.getByRole('button',{name:'Show details'}).click();
  assert.match(await row.innerText(),/100[.,]04/);
  await row.getByRole('button',{name:'Review submission'}).click();
  await payments.getByText('No pending payment submissions.',{exact:true}).waitFor();
  await payments.getByRole('button',{name:'Verified Payments',exact:true}).click();
  await payments.getByText('No verified payments.',{exact:true}).waitFor();
  assert.equal(await summary.isVisible(),false);
});

for (const role of ['super_admin','admin_staff']) {
  test(role + ' keeps dashboard totals and legacy payers independent of other page filters', async t => {
    const zw = {id:randomUUID(),name:'Zimbabwe',code:'ZW',currency_code:'USD'};
    const markets = [zw,country];
    const ipm = {id:randomUUID(),role:'staff',staff_type:'freelancer',full_name:'City Manager',email:'ipm@example.invalid',country_id:zw.id};
    const pmc = {id:randomUUID(),company_name:'River Homes',country_id:zw.id};
    const tenant = {id:randomUUID(),landlord_id:randomUUID(),full_name:'Resident'};
    const properties = markets.map(market=>({id:randomUUID(),landlord_id:tenant.landlord_id,country_id:market.id}));
    const receipts = markets.map((market,i) => ({
      id:randomUUID(),country_id:market.id,amount_paid:i ? 60 : 40,currency_code:'USD',paid_at:'2026-01-15'
    }));
    const tables = {
      countries:markets, platform_payments:receipts, properties, tenants:[tenant],
      leases:properties.map(p => ({id:randomUUID(),status:'active',tenant_id:tenant.id,landlord_id:p.landlord_id,units:{property_id:p.id}})),
      management_landlord_permissions:[{management_company_id:pmc.id,landlord_id:tenant.landlord_id,status:'approved',all_properties:false,property_ids:[properties[0].id]}],
      management_companies:[pmc,{...pmc,id:randomUUID(),country_id:country.id,company_name:'Another company'}],
      admin_staff_country_assignments:markets.map(market => ({country_id:market.id,staff_profile_id:user.id})),
      admin_platform_cash_report:[
        {country:zw.id,gross:'40.00',refunded:'0.00',net:'40.00',receipt_count:1,refund_count:0},
        {country:country.id,gross:'60.00',refunded:'9.00',net:'51.00',receipt_count:1,refund_count:1},
        {country:'all',gross:'100.00',refunded:'9.00',net:'91.00',receipt_count:2,refund_count:1}
      ].map(row => ({...row,currency:'USD',period:'all'}))
    };
    const {page,visit} = await journey(t,{session:session(),respond(call) {
      const table = call.path.split('/').pop();
      if (table === 'profiles' && call.url.searchParams.has('id')) return accountReads(call,role);
      if (table === 'profiles' && call.url.searchParams.get('role') === 'eq.staff') {
        return healthy([ipm,{...ipm,id:randomUUID(),country_id:country.id,full_name:'Another manager'}]);
      }
      if (tables[table]) return healthy(tables[table]);
      return accountReads(call,'super_admin');
    }});
    const mobile = role === 'admin_staff';
    if (!mobile) await page.setViewportSize({width:1366,height:900});
    await visit('client.html');
    const go = async name => {
      await page.getByRole('button',{name:'Open navigation'}).click();
      await page.getByRole('button',{name,exact:true}).first().click();
    };
    await go('Finance');
    const finance = page.locator('#super-admin-finance');
    await finance.getByRole('button',{name:/Zimbabwe/}).click();
    if (mobile) {
      const cards = await finance.locator('[data-market-options] > button:visible').evaluateAll(nodes=>
        nodes.map(el=>({top:el.getBoundingClientRect().top,overflow:el.scrollWidth-el.clientWidth})));
      assert.equal(cards.length,2);
      assert.equal(cards[0].top,cards[1].top,'Assigned countries share a row at 390px');
      assert.ok(cards.every(card=>card.overflow<=1));
    }
    const net = finance.getByRole('row',{name:/Net cash receipts/});
    await net.getByText('USD 40.00',{exact:true}).waitFor();
    await go('Dashboard');
    const dashboard = page.locator('#super-admin-dashboard');
    await dashboard.getByText(mobile ? /all your assigned countries/ : /all countries/).waitFor();
    await dashboard.getByText('USD 91.00',{exact:true}).waitFor();
    const market = dashboard.getByRole('combobox',{name:'Properties by country'});
    await market.selectOption(zw.id);
    assert.equal(await market.inputValue(),zw.id);
    assert.match(await market.locator('option:checked').textContent(),/Zimbabwe.*1/);
    await market.selectOption(country.id);
    assert.match(await market.locator('option:checked').textContent(),/Malaysia.*1/);
    await dashboard.getByText('USD 91.00',{exact:true}).waitFor();
    for (const amount of ['USD 40.00','USD 60.00']) await dashboard.getByRole('cell',{name:amount}).waitFor();
    await go('IPM');
    await page.locator('#super-admin-staff').getByRole('searchbox').fill('Other name');
    await page.getByText('No IPM accounts yet.').waitFor();
    await go('PMC');
    const companies = page.locator('#super-admin-management');
    const river = companies.getByRole('row').filter({hasText:'River Homes'});
    if (mobile) await river.getByRole('button',{name:'Show details'}).click();
    assert.equal(await river.getByRole('cell').nth(5).innerText(),'1');
    await companies.getByRole('combobox',{name:'Status'}).selectOption('pending');
    await companies.getByText('No PMCs yet.').waitFor();
    await go('Finance');
    await net.getByText('USD 40.00',{exact:true}).waitFor();
    const form = finance.locator('#admin-finance-form');
    await measureEditor(t,page,form,'Legacy '+role);
    const toggle = form.locator(':scope > summary');
    assert.equal(await form.locator('form').isVisible(),false);
    await toggle.click();
    await measureEditor(t,page,form,'Legacy open '+role);
    const payer = form.locator('select[x-model="admin.financeForm.accountId"]');
    for (const [type,id] of [['staff',ipm.id],['management',pmc.id]]) {
      await form.getByRole('combobox',{name:'Payment for',exact:true}).selectOption(type);
      await payer.selectOption(id);
      assert.equal(await payer.inputValue(),id);
      assert.deepEqual(await payer.locator('option').evaluateAll(options => options.map(o => o.value)),['',id]);
      await toggle.click();
      assert.equal(await payer.isVisible(),false);
      await toggle.click();
      assert.equal(await payer.inputValue(),id);
    }
  });
}

for (const kind of ['personal staff','IPM','PMC staff']) {
  test(kind+' see who manages staff without a directory or private rental totals', async t => {
    const owner = randomUUID(), company = {id:randomUUID(),subscription_status:'active'};
    const pmc = kind === 'PMC staff', personal = kind === 'personal staff';
    const profile = {id:user.id,role:pmc?'management_staff':'staff',staff_type:kind==='IPM'?'freelancer':'landlord',
      email:user.email,full_name:'Delegate',country_id:country.id,landlord_id:owner};
    const grant = {id:randomUUID(),landlord_id:owner,landlord:{id:owner,full_name:'Owner'},staff_profile_id:user.id,
      status:'approved',all_properties:true,can_view_properties:true,can_view_payments:true,can_manage_staff:true,can_view_finance:true};
    const {page,visit,calls} = await journey(t,{session:session(),respond(call) {
      if (call.path === '/rest/v1/profiles' && call.url.searchParams.has('id')) return healthy([profile]);
      if (call.path === '/rest/v1/staff_permissions') return healthy([grant]);
      if (call.path === '/rest/v1/management_staff_permissions') return healthy([{...grant,company,management_company_id:company.id}]);
      if (call.path === '/rest/v1/management_landlord_permissions') return healthy([{...grant,management_company_id:company.id}]);
      return accountReads(call,profile.role);
    }});
    const button = name => page.getByRole('button',{name,exact:true}).first();
    await page.setViewportSize({width:1366,height:900});
    await visit('client.html');
    await button('Staff').waitFor();
    const start = calls.length;
    await button('Staff').click();
    const message = page.getByRole('status').filter({hasText:pmc?/Only the PMC leader/:/Only the landlord/});
    await message.waitFor();
    assert.match(await message.innerText(),/staff list/);
    for (const name of ['Invite Staff','Regenerate','Edit','Delete']) assert.equal(await button(name).count(),0,name);
    assert.equal(await page.getByText(/No staff|Approve staff and PMC requests/).count(),0);
    assert.equal(calls.slice(start).some(call=>/\/(invite_tokens|staff_permissions|management_staff_permissions)$/.test(call.path)),false);
    if (personal) {
      await button('Finance').click();
      await page.setViewportSize({width:360,height:760});
      await page.getByText('Only the landlord can view rental income reports.',{exact:true}).waitFor();
      await page.locator('[x-data="mushavoApp()"]').evaluate(el => Alpine.$data(el).refreshCurrentPage());
      await button('View payments').waitFor();
      assert.equal(await button('Download CSV').count(),0);
      assert.equal(await page.getByText(/Total Revenue|Monthly Revenue|Revenue by Property|No revenue/).count(),0);
      assert.equal(calls.slice(start).some(call=>/\/(payments|partner_reconciliations|partner_payments)$/.test(call.path)),false);
      assert.equal(await page.evaluate(()=>document.documentElement.scrollWidth>innerWidth),false);
      await button('View payments').click();
      await page.getByRole('heading',{name:'Payments',exact:true}).first().waitFor();
    } else {
      await Promise.all([
        page.waitForResponse(response => response.url().startsWith(api.origin+'/rest/v1/partner_payments?')),
        button('Personal Finance').click()
      ]);
      await page.getByText('Total Received',{exact:true}).first().waitFor();
      const fees = calls.slice(start).find(call=>call.path === '/rest/v1/partner_payments');
      assert.equal(fees.url.searchParams.get(pmc?'management_company_id':'partner_staff_id'),'eq.'+(pmc?company.id:user.id));
      assert.equal(calls.slice(start).some(call=>call.path === '/rest/v1/payments'),false);
    }
  });
}

test('landlord invitation explains the limits of staff and finance permissions', async t => {
  const {page,visit} = await journey(t,{session:session(),respond(call) {
    if (call.path === '/rest/v1/landlord_subscriptions') return healthy([{status:'active',subscription_plan:'starter',expires_at:'2099-01-01',personal_staff_limit:2}]);
    return accountReads(call,'landlord');
  }});
  await page.setViewportSize({width:1366,height:900});
  await visit('client.html');
  const button = name => page.getByRole('button',{name,exact:true}).first();
  await button('Staff').click();
  await button('Invite Staff').click();
  await page.setViewportSize({width:360,height:760});
  for (const [name,scope] of [['Manage staff',/Opens the Staff page only.*Only the landlord/],
    ['View finance',/assigned properties.*Only the landlord can view rental income reports/]]) {
    const input = page.getByRole('checkbox',{name,exact:true});
    const description = page.locator('#'+await input.getAttribute('aria-describedby'));
    await description.scrollIntoViewIfNeeded();
    assert.match((await description.innerText()).replace(/\s+/g,' '),scope);
  }
});

for (const access of ['view only','log only','verify','verify without unit visibility']) {
  test('staff direct payment controls respect '+access+' permission on both pages', async t => {
    const hidden = access === 'verify without unit visibility';
    const owner = randomUUID();
    const property = {id:randomUUID(),landlord_id:owner,name:'Test House'};
    const unit = {id:randomUUID(),property_id:property.id,properties:property,unit_number:'P29',status:'occupied',monthly_rent:500};
    const tenant = {id:randomUUID(),profile_id:randomUUID(),landlord_id:owner,invite_accepted:true,full_name:'Test Resident'};
    const lease = {id:randomUUID(),landlord_id:owner,unit_id:unit.id,tenant_id:tenant.id,status:'active',units:unit,
      tenants:tenant,start_date:'2025-01-01',end_date:'2099-12-31',monthly_rent:500,deposit_amount:0};
    const permission = {id:randomUUID(),staff_profile_id:user.id,landlord_id:owner,status:'approved',
      all_properties:false,property_ids:[property.id],can_view_properties:true,can_view_units:true,
      can_view_leases:true,can_view_tenants:true,can_view_payments:true,
      can_log_payments:access==='log only',can_verify_payments:access==='verify' || hidden};
    if (hidden) {
      Object.assign(permission,{can_view_properties:false,can_view_units:false,can_view_leases:false,can_view_tenants:false});
      Object.assign(lease,{units:null,tenants:null});
    }
    const entry = {id:randomUUID(),lease_id:lease.id,leases:lease,tenants:tenant,currency_code:'MYR',
      payment_method:'bank_transfer',payment_date:'2025-01-05',rent_period_start:'2025-01-01'};
    const reference = 'Pending-'+'x'.repeat(70), notes = 'Verified-'+'y'.repeat(70);
    const {page,visit,calls} = await journey(t,{session:session(),respond(call) {
      if (call.path.endsWith('/unit_assigned_staff')) return healthy([]);
      if (/\/(get_payment_form_rent_periods|get_active_rent_periods)$/.test(call.path)) {
        if (call.url.searchParams.get('offset') !== '0') return healthy([]);
        return healthy([{lease_id:lease.id,period_start:'2025-01-01',due_date:'2025-01-01',charged:500,verified_paid:0,submitted:0}]);
      }
      if (call.method === 'GET') {
        if (call.path === '/rest/v1/profiles') return healthy([{id:user.id,role:'staff',staff_type:'landlord',
          landlord_id:owner,email:user.email,full_name:'Payments Staff',country_id:country.id}]);
        if (call.path === '/rest/v1/staff_permissions') return healthy([permission]);
        if (call.path === '/rest/v1/landlord_subscriptions') return healthy([{status:'active',subscription_plan:'starter',expires_at:'2099-01-01'}]);
        if (access==='view only' && call.path==='/rest/v1/payment_submissions') {
          return healthy([{...entry,amount_claimed:80,status:'pending',reference_note:reference}]);
        }
        if (access==='view only' && call.path==='/rest/v1/payments') {
          return healthy([{...entry,amount_paid:120,receipt_number:'MYR-120',notes}]);
        }
        if (call.path === '/rest/v1/properties') return healthy(hidden ? [] : [property]);
        if (call.path === '/rest/v1/units') return healthy(hidden ? [] : [unit]);
        if (call.path === '/rest/v1/tenants') return healthy(hidden ? [] : [tenant]);
        if (call.path === '/rest/v1/leases') return healthy([lease]);
      }
      return accountReads(call,'staff');
    }});
    const button = name => page.getByRole('button',{name,exact:true});
    const explanation = page.getByText(/You need the Verify payments permission/);
    await page.setViewportSize({width:1366,height:900});
    await visit('client.html');
    if (hidden) {
      await button('Payments').first().click();
      const label = 'Lease #'+lease.id.slice(0,8);
      const row = page.getByRole('row').filter({hasText:label});
      await row.getByRole('button',{name:'Log payment',exact:true}).click();
      const picker = page.getByRole('combobox',{name:'Lease',exact:true});
      assert.equal(await picker.inputValue(),lease.id);
      assert.ok((await picker.innerText()).includes(label));
      assert.doesNotMatch(await picker.innerText(),/Test House|Test Resident|P29/);
      return;
    }
    await button('Properties').first().click();
    await button('Open Units').click();
    await page.getByRole('row').filter({hasText:'P29'}).getByRole('button',{name:'View',exact:true}).click();
    await page.locator('[x-text*="propertyUnit.currentLease.tenant"]').filter({hasText:'Test Resident'}).waitFor();
    assert.equal(await button('Log Payment').count(),Number(access==='verify'));
    assert.equal(await explanation.isVisible(),access==='log only');
    if (access==='verify') {
      await button('Log Payment').click();
      await page.locator('input[x-ref="unitPaymentProofInput"]').waitFor();
    }
    await button('Payments').first().click();
    // Wait for the row action, since the unit text can appear before the permission controls.
    const pending = page.getByRole('row').filter({hasText:'P29'}).first();
    if (access==='verify') await pending.getByRole('button',{name:'Log payment',exact:true}).waitFor();
    else await pending.getByText('View only',{exact:true}).waitFor();
    assert.equal(await button('Log Payment Manually').count(),Number(access==='verify'));
    assert.equal(await button('Log payment').count(),Number(access==='verify'));
    assert.equal(await explanation.isVisible(),access==='log only');
    if (access==='verify') {
      await button('Log payment').click();
      await button('Save Payment').waitFor();
      assert.equal(await page.getByRole('combobox',{name:'Lease',exact:true}).inputValue(),lease.id);
    }
    if (access==='view only') {
      await page.setViewportSize({width:320,height:800});
      const payments = page.locator('[data-owner-payments]');
      for (const [name,label,amount] of [[/^Pending Submissions/,reference,/MYR 80[.,]00/],[/^Verified Payments/,notes,/MYR 120[.,]00/]]) {
        const tab = payments.getByRole('button',{name});
        await tab.click();
        const row = payments.getByRole('row').filter({hasText:label});
        const extra = row.getByText(label,{exact:true});
        const show = row.getByRole('button',{name:'Show details'});
        await show.waitFor();
        assert.equal(await tab.getAttribute('aria-pressed'),'true');
        assert.match(await row.innerText(),amount);
        assert.equal(await extra.isVisible(),false);
        await show.click();
        await extra.waitFor();
        assert.ok(await extra.evaluate(el=>el.scrollWidth<=el.clientWidth+1 && el.getBoundingClientRect().right<=innerWidth+1));
        assert.equal(await row.getByRole('button',{name:/^(Approve|Reject)$/}).count(),0);
      }
    }
    assert.equal(calls.filter(c=>c.method==='POST' && /\/(payments|payment_submissions|accept_payment_submission)$/.test(c.path)).length,0);
  });
}

test('ordinary sign-in and a later role change both discard stored super-admin Pricing for staff', async t => {
  let role = 'admin_staff';
  const active = session();
  const {page,visit,calls} = await journey(t,{respond(call) {
    if (call.path === '/auth/v1/token') return healthy(active);
    if (call.path === '/rest/v1/admin_staff_country_assignments') return healthy([{country_id:country.id,staff_profile_id:user.id}]);
    if (call.path === '/rest/v1/profiles' && call.url.searchParams.has('id')) return accountReads(call,role);
    return accountReads(call,'super_admin');
  }});
  const route = 'mushavo_current_page_' + user.id;
  await visit('client.html');
  await page.evaluate(k => sessionStorage.setItem(k,'admin-pricing'),route);
  await signIn(page,'fixture-sign-in');
  const dashboard = page.locator('#super-admin-dashboard');
  const pricing = page.locator('#super-admin-pricing');
  async function checkStaff() {
    await dashboard.waitFor();
    assert.equal(await pricing.count(),0);
    assert.deepEqual(await page.evaluate(k => [localStorage.getItem(k),sessionStorage.getItem(k)],route),
      ['admin-dashboard','admin-dashboard']);
    await page.getByRole('button',{name:'Open navigation'}).click();
    assert.equal(await page.getByRole('button',{name:'Pricing',exact:true}).count(),0);
  }
  await checkStaff();
  role = 'super_admin';
  await page.reload();
  await page.getByRole('button',{name:'Open navigation'}).click();
  await page.getByRole('button',{name:'Pricing',exact:true}).first().click();
  await pricing.waitFor();
  assert.equal(await page.evaluate(k => localStorage.getItem(k),route),'admin-pricing');
  role = 'admin_staff';
  await page.setViewportSize({width:1366,height:900});
  await page.reload();
  await checkStaff();
  assert.ok(calls.some(c => c.path === '/auth/v1/token'));
  assert.ok(!calls.some(c => c.path === '/rest/v1/pricing_plans' && c.method !== 'GET'));
});

test('admin pricing has just the account filter and keeps retired prices out of the plan list', async t => {
  const zw = {id:randomUUID(),name:'Zimbabwe',code:'ZW',currency_code:'USD'};
  const plan = {country_id:zw.id,country_code:'ZW',country_name:'Zimbabwe',currency_code:'USD',
    account_type:'landlord',plan_key:'growth',plan_name:'Growth',monthly_amount:10,description:'Growth plan',public_active:true};
  const prices = [
    {...plan,id:randomUUID(),country_id:country.id,country_code:'MY',country_name:'Malaysia',
      currency_code:'MYR',monthly_amount:59,public_active:false},
    {...plan,id:randomUUID()},
    {...plan,id:randomUUID(),account_type:'ipm',plan_key:'pro',plan_name:'Pro',public_active:false}
  ];
  const receipts = [1,2,3].map(month=>({id:randomUUID(),pricing_plan_id:prices[0].id,
    country_id:country.id,currency_code:'MYR',amount_paid:59,paid_at:`2026-0${month}-01`}));
  const {page,visit,calls} = await journey(t,{session:session(),respond(call) {
    if (call.path === '/rest/v1/countries') return healthy([country,zw]);
    if (call.path === '/rest/v1/platform_payments' && call.method === 'GET') return healthy(receipts);
    if (call.path === '/rest/v1/pricing_plans') {
      if (call.method === 'GET') return healthy(prices);
      if (call.method === 'PATCH' && call.url.searchParams.get('id') === 'eq.'+prices[1].id) {
        Object.assign(prices[1],call.body);
        return healthy(null,204);
      }
      if (call.method === 'POST') {
        prices.push({...call.body,id:randomUUID()});
        return healthy(null,204);
      }
    }
    return accountReads(call,'super_admin');
  }});
  await visit('client.html');
  await page.getByRole('button',{name:'Open navigation'}).click();
  await page.getByRole('button',{name:'Pricing',exact:true}).first().click();
  const list = page.locator('#super-admin-pricing');
  await list.getByText('Growth',{exact:true}).waitFor();
  for (const width of [390,1366]) {
    await page.setViewportSize({width,height:844});
    await list.locator('[data-list-sort]').waitFor({state:width === 390 ? 'visible' : 'detached'});
    assert.equal(await list.locator('select').count(),width === 390 ? 2 : 1);
    assert.equal(await list.locator('select:not([data-list-sort])').count(),1);
    assert.equal(await list.getByRole('combobox',{name:/Country/i}).count(),0);
    assert.equal(await list.getByRole('columnheader',{name:/Country/i}).count(),0);
    assert.doesNotMatch(await list.innerText(),/MYR|Malaysia|Zimbabwe/);
    assert.equal(await list.locator('tbody tr').count(),2);
    const filter = list.getByRole('combobox',{name:/Account type/i});
    await filter.selectOption('ipm');
    assert.equal(await list.locator('tbody tr').count(),1);
    assert.match(await list.locator('tbody').innerText(),/Pro/);
    await filter.selectOption('');
  }
  const writes = () => calls.filter(c=>c.path==='/rest/v1/pricing_plans' && c.method!=='GET');
  assert.deepEqual(writes(),[]);
  const save = page.getByRole('button',{name:'Save Plan',exact:true});
  const form = page.locator('form').filter({has:save});
  for (const edit of [true,false]) {
    if (edit) {
      await list.getByRole('row').filter({hasText:'Growth'}).getByRole('button',{name:'Edit'}).click();
    } else {
      await page.setViewportSize({width:390,height:844});
      await list.getByRole('button',{name:'Add Plan'}).click();
    }
    await form.waitFor();
    assert.equal(await form.getByLabel(/country/i).count(),0);
    assert.doesNotMatch(await form.innerText(),/Malaysia|Zimbabwe/);
    const currency = form.getByLabel(/Currency code/i);
    assert.equal(await currency.inputValue(),'USD');
    assert.equal(await currency.isEditable(),false);
    const key = form.getByLabel('Plan key',{exact:true});
    if (edit) assert.equal(await key.inputValue(),'growth');
    else await key.fill('enterprise');
    const name = edit?'Growth revised':'Enterprise';
    await form.getByLabel('Plan name',{exact:true}).fill(name);
    await form.getByLabel('Monthly amount',{exact:true}).fill(edit?'12':'35');
    await form.getByLabel('Description',{exact:true}).fill(name+' plan');
    await save.click();
    await form.waitFor({state:'hidden'});
    await list.getByText(name,{exact:true}).waitFor();
  }
  assert.deepEqual(writes().map(({method,body})=>[method,body.plan_key,body.monthly_amount,body.public_active]),
    [['PATCH','growth',12,true],['POST','enterprise',35,true]]);
  for (const {body} of writes()) {
    assert.deepEqual([body.country_id,body.country_code,body.country_name,body.currency_code],[zw.id,'ZW','Zimbabwe','USD']);
  }
  assert.ok(!calls.some(c=>c.path==='/rest/v1/platform_payments' && c.method!=='GET'));
  const linked = await list.evaluate(el=>Alpine.$data(el).admin.financePayments.map(row=>
    [row.id,row.pricing_plan_id,row.currency_code,row.amount_paid]));
  assert.deepEqual(linked,receipts.map(row=>[row.id,prices[0].id,'MYR',59]));
});

test('tenant settings keep profile edits when a notification refreshes the landlord list', async t => {
  let refresh = false;
  const profile = {id:user.id,role:'tenant',full_name:'Fixture Member',phone:'100',email:user.email,country_id:country.id};
  const {page,visit,calls} = await journey(t,{session:session(),respond(call) {
    if (call.path === '/rest/v1/profiles' && call.url.searchParams.has('id')) {
      if (call.method === 'PATCH') return healthy({...profile,...call.body});
      if (call.method === 'GET') return healthy([profile]);
    }
    if (call.path.endsWith('/tenant_landlord_relationships')) return healthy(refresh ?
      [{tenant_id:'tenant',landlord_id:'owner',landlord_name:'Updated landlord',can_drop:false}] : []);
    if (call.path.endsWith('/tenant_unit_contacts')) return healthy([]);
    return accountReads(call,'tenant');
  }});
  await visit('client.html');
  const button = name => page.getByRole('button',{name,exact:true});
  await button('Open navigation').click();
  await button('Settings').first().click();
  const name = page.getByLabel('Full name',{exact:true});
  const phone = page.getByLabel('Phone',{exact:true});
  await name.fill('Draft name');
  await phone.fill('200');
  refresh = true;
  await page.locator('[x-data="mushavoApp()"]').evaluate(el => Alpine.$data(el).handleRealtimeChange({table:'notifications'}));
  await page.getByText('Updated landlord',{exact:true}).waitFor();
  await measureTenantPage(t,page,'Settings');
  const settings = page.locator('[data-tenant-settings]');
  await settings.getByRole('button',{name:'Manage sessions',exact:true}).waitFor();
  const landlord = settings.locator('[data-tenant-relationships] article');
  assert.match(await landlord.innerText(),/Updated landlord/);
  assert.equal(await landlord.getByRole('button',{name:'Drop Landlord'}).count(),0);
  const password = settings.locator('[data-password-editor]');
  assert.equal(await password.locator('form').isVisible(),false);
  await password.locator('summary').press('Enter');
  await password.locator('form').waitFor();
  assert.equal(await password.locator('input:visible').count(),3);
  await password.locator('summary').press('Enter');
  assert.equal(await password.locator('form').isVisible(),false);
  assert.equal(await name.inputValue(),'Draft name');
  assert.equal(await phone.inputValue(),'200');
  await button('Cancel').click();
  assert.equal(await name.inputValue(),'Fixture Member');
  assert.equal(await phone.inputValue(),'100');
  await phone.fill('300');
  await button('Save Profile').click();
  await page.getByText('Profile updated.',{exact:true}).waitFor();
  assert.equal(await phone.inputValue(),'300');
  assert.ok(await button('Save Profile').isDisabled());
  assert.deepEqual(calls.filter(c=>c.method==='PATCH').map(c=>c.body),[{phone:'300'}]);
});

test('owner can review repairs and inspections for the chosen unit across screen sizes', async t=>{
  const property = {id:randomUUID(),landlord_id:user.id,name:'Cedar Court',currency_code:'MYR'};
  const unit = {id:randomUUID(),unit_number:'C21',property_id:property.id,properties:property,status:'occupied',monthly_rent:700};
  const lease = {id:randomUUID(),tenant_id:randomUUID(),unit_id:unit.id,landlord_id:user.id,tenants:{full_name:'Test Resident'},
    status:'active',monthly_rent:700,start_date:'2025-01-01',end_date:'2099-12-31'};
  const scope = {landlord_id:user.id,unit_id:unit.id,lease_id:lease.id};
  const repairs = ['Kitchen plumbing','Entry lock'].map((description,i)=>({...scope,id:randomUUID(),description,
    status:i?'resolved':'quote_sent',priority:i?'medium':'high',created_at:'2026-01-0'+(3-i)+'T09:00:00Z',currency_code:'MYR',
    resolution_notes:i?'Lock replaced':null,workflow_notes:i?null:'Awaiting approval'}));
  const quotes = repairs.map((row,i)=>({...scope,id:randomUUID(),maintenance_request_id:row.id,amount:i?220:160.5,
    currency_code:'MYR',vendor_name:i?'Lock team':'Plumbing team',status:i?'approved':'sent_for_approval',submitted_at:row.created_at}));
  const activity = repairs.map((row,i)=>({...scope,id:randomUUID(),maintenance_request_id:row.id,activity_type:'workflow_notes_updated',
    body:i?'Keys handed over':'Isolated water line',created_at:row.created_at}));
  const reports = ['routine','routine','move_in'].map((inspection_type,i)=>({...scope,id:randomUUID(),property_id:property.id,
    tenant_id:lease.tenant_id,inspection_type,status:i?'locked':'completed',tenant_signed_at:i?'2025-08-07T12:00:00Z':null,
    created_at:'2025-0'+(8-i)+'-01T09:00:00Z',summary_notes:['Check sink','Check fittings','Move in reviewed'][i],
    room_conditions:[{room:'Kitchen',condition:'good',notes:'Dry'},{room:'Hallway',condition:'good'}]}));
  const files = ['Sink photo','Kitchen video'].map((caption,i)=>({...scope,id:randomUUID(),inspection_id:reports[0].id,
    property_id:property.id,tenant_id:lease.tenant_id,caption,file_kind:i?'video':'photo',room_name:'Kitchen'}));
  const tables = {properties:[property],units:[unit],leases:[lease],maintenance_requests:repairs,maintenance_quotes:quotes,
    maintenance_activity:activity,property_inspections:reports,inspection_files:files,
    landlord_subscriptions:[{landlord_id:user.id,status:'active',subscription_plan:'growth',expires_at:'2099-12-31'}]};
  const {page,visit,calls} = await journey(t,{session:session(),respond(call) {
    const name = call.path.split('/').pop();
    if (name==='unit_assigned_staff'||name==='maintenance_assignable_staff') return healthy([]);
    if (name==='maintenance_assignable_units') return healthy([{unit_id:unit.id}]);
    if (call.method==='GET' && tables[name]) return healthy(tables[name]);
    return accountReads(call,'landlord');
  }});
  const button = name=>page.getByRole('button',{name,exact:true}).first();
  const measure = (section,name)=>measureLedger(t,page,section,name,'UI9');
  await page.setViewportSize({width:1366,height:900});
  await visit('client.html');
  await button('Maintenance').click();
  const filters = page.locator('[data-list-filters=maintenance]');
  const maintenance = page.locator('[data-maintenance-page]');
  const requests = maintenance.locator('[data-repair-table]');
  const rows = requests.locator('[data-request-row]');
  const openHistory = i=>rows.filter({hasText:repairs[i].description}).getByRole('button',{name:'History',exact:true});
  const history = maintenance.locator('[data-request-history]');
  const back = history.getByRole('button',{name:'Back to requests',exact:true});
  const fits = async area=>assert.ok(await area.evaluate(el=>{
    const box=el.getBoundingClientRect();
    return box.height>0 && box.left>=-1 && box.right<=innerWidth+1 && el.scrollWidth<=el.clientWidth+1;
  }));
  await openHistory(0).waitFor();
  assert.equal(await rows.count(),2);
  assert.equal(await history.isVisible(),false);
  await measure(maintenance,'Maintenance');
  await measure(filters,'Filters');
  await measure(requests,'Requests');
  await page.setViewportSize({width:320,height:844});
  await openHistory(0).click();
  await history.locator('[data-request-quotes]').getByText('Plumbing team',{exact:true}).waitFor();
  await history.locator('[data-request-activity]').getByText('Isolated water line',{exact:true}).waitFor();
  assert.match(await history.innerText(),/160[.,]50/);
  assert.doesNotMatch(await history.innerText(),/Keys handed over|Lock team/);
  await history.getByRole('button',{name:'Approve',exact:true}).waitFor();
  await fits(history);
  await back.click();
  await openHistory(0).and(page.locator(':focus')).waitFor();
  await page.setViewportSize({width:1366,height:900});
  await openHistory(1).click();
  await history.getByText('Lock team',{exact:true}).waitFor();
  assert.match(await history.innerText(),/Keys handed over/);
  assert.doesNotMatch(await history.innerText(),/Isolated water line|Plumbing team/);
  assert.equal(await history.getByRole('button',{name:'Approve',exact:true}).count(),0);
  const status = filters.locator('[x-model="maintenance.filters.status"]');
  await status.selectOption('quote_sent');
  await history.waitFor({state:'hidden'});
  assert.equal(await rows.count(),1);
  await openHistory(0).waitFor();
  await status.selectOption('');
  await openHistory(1).waitFor();
  await maintenance.getByRole('button',{name:'All history',exact:true}).click();
  await history.getByText('Plumbing team',{exact:true}).waitFor();
  await history.getByText('Lock team',{exact:true}).waitFor();
  for (const item of activity) assert.ok((await history.innerText()).includes(item.body));
  await back.click();
  await button('Properties').click();
  await button('Open Units').click();
  await page.getByRole('row').filter({hasText:'C21'}).getByRole('button',{name:'View',exact:true}).click();
  const inspections = page.locator('[data-unit-inspections]');
  const report = page.locator('#manager-inspection-'+reports[0].id);
  await report.getByRole('button',{name:'Sink photo'}).waitFor();
  await measure(inspections,'Inspection records');
  await measure(report,'Latest inspection');
  const old = page.locator('#manager-inspection-'+reports[1].id);
  const earlier = old.locator('[data-inspection-report]');
  assert.equal(await inspections.locator('[data-inspection-report][open]').count(),1);
  await report.getByText('Awaiting tenant signature',{exact:true}).waitFor();
  await report.getByRole('button',{name:'Kitchen video'}).waitFor();
  assert.equal(await report.locator('[data-inspection-gallery] button').count(),2);
  assert.equal(await earlier.evaluate(el=>el.open),false);
  assert.equal(await old.getByRole('button',{name:/^(Edit|Lock Record)$/}).count(),0);
  await page.setViewportSize({width:320,height:844});
  const toggle = earlier.locator(':scope > summary');
  await toggle.press('Enter');
  assert.equal(await earlier.evaluate(el=>el.open),true);
  assert.equal(await inspections.locator('[data-inspection-report][open]').count(),2);
  await fits(inspections);
  await toggle.press('Space');
  await report.getByRole('button',{name:'Edit',exact:true}).click();
  const form = page.locator('[data-inspection-editor]');
  await measure(form,'Inspection editor');
  const notes = form.getByLabel('Summary notes',{exact:true});
  assert.equal(await notes.inputValue(),'Check sink');
  await notes.fill('Inspect trap again');
  const upload = form.locator('[data-inspection-upload]');
  const picker = upload.locator('input[type=file]');
  assert.equal(await picker.isVisible(),false);
  await upload.locator('summary').press('Enter');
  await picker.setInputFiles({name:'sink.png',mimeType:'image/png',buffer:Buffer.from('89504e470d0a1a0a','hex')});
  await fits(form);
  await upload.locator('summary').click();
  assert.equal(await picker.isVisible(),false);
  await upload.locator('summary').getByText('sink.png',{exact:true}).waitFor();
  await upload.locator('summary').click();
  assert.equal(await picker.evaluate(el=>el.files[0].name),'sink.png');
  assert.equal(await notes.inputValue(),'Inspect trap again');
  await form.getByRole('button',{name:'Cancel',exact:true}).click();
  await form.waitFor({state:'detached'});
  assert.equal(calls.some(c=>c.method!=='GET' && c.method!=='HEAD' &&
    (c.path.startsWith('/rest/v1/maintenance_') || c.path.endsWith('/save_inspection_version'))),false);
});

test('inspection appointment keeps the local time when saved, reopened and cleared', async t => {
  const property = {id:randomUUID(),landlord_id:user.id,name:'Test House'};
  const unit = {id:randomUUID(),unit_number:'R33',property_id:property.id,properties:property,status:'occupied',monthly_rent:500};
  const lease = {id:randomUUID(),tenant_id:randomUUID(),unit_id:unit.id,landlord_id:user.id,tenants:{full_name:'Test Tenant'},
    status:'active',monthly_rent:500,start_date:'2025-01-01',end_date:'2099-12-31'};
  const row = {id:randomUUID(),unit_id:unit.id,lease_id:lease.id,tenant_id:lease.tenant_id,landlord_id:user.id,
    property_id:property.id,inspection_type:'routine',status:'draft',scheduled_for:'2027-07-12T00:00:00+00:00',updated_at:'v1'};
  const writes = [];
  const {page,visit} = await journey(t,{session:session(),respond(call) {
    const name = call.path.split('/').pop();
    if (name === 'properties') return healthy([property]);
    if (name === 'units') return healthy([unit]);
    if (name === 'leases') return healthy([lease]);
    if (name === 'unit_assigned_staff') return healthy([]);
    if (name === 'property_inspections') {
      const fields = call.url.searchParams.get('select').split(',');
      return healthy([Object.fromEntries(Object.entries(row).filter(([k]) => fields.includes(k)))]);
    }
    if (name === 'save_inspection_version') {
      const args = call.body;
      writes.push([args.p_scheduled_date,args.p_scheduled_for,args.p_expected_updated_at]);
      Object.assign(row,{scheduled_at:args.p_scheduled_for,scheduled_for:args.p_scheduled_date,
        inspected_at:args.p_inspected_at,updated_at:'v'+(writes.length+1)});
      return healthy(row);
    }
    return accountReads(call,'landlord');
  }});
  await page.setViewportSize({width:1366,height:900});
  await visit('client.html');
  const button = name => page.getByRole('button',{name,exact:true}).first();
  await button('Properties').click();
  await button('Open Units').click();
  await page.getByRole('row').filter({hasText:'R33'}).getByRole('button',{name:'View',exact:true}).click();
  const card = page.locator('#manager-inspection-'+row.id);
  const edit = card.getByRole('button',{name:'Edit',exact:true});
  const time = page.getByLabel('Scheduled for (local time)',{exact:true});
  await edit.click();
  await page.getByText('Saved date without a time',{exact:true}).waitFor();
  await page.getByText('2027-07-12',{exact:true}).waitFor();
  assert.equal(await time.inputValue(),'');
  await time.fill('2027-07-12T00:30'); // Europe/London in summer is one hour ahead of UTC.
  await button('Save Inspection').click();
  await card.getByText(/(?:00|12):30/).waitFor();
  assert.deepEqual(writes,[['2027-07-12','2027-07-11T23:30:00.000Z','v1']]);
  await edit.click();
  assert.equal(await time.inputValue(),'2027-07-12T00:30');
  await time.fill('');
  await button('Save Inspection').click();
  await time.waitFor({state:'hidden'});
  assert.deepEqual(writes[1],[null,null,'v2']);
});

for (const [plan,width] of [['free',390],['growth',1366]]) {
  test(plan+' owner sees public visibility and publishing responsibility from the dashboard', async t => {
    const listing = (title,scope,status,live=false) => ({
      landlord_id:user.id,property_id:randomUUID(),property_name:title+' Court',unit_id:randomUUID(),
      unit_number:'A1',unit_status:live?'occupied':'vacant',monthly_rent:650,country_id:country.id,
      currency_code:'ZAR',listing_id:randomUUID(),listing_title:title,listing_status:status,
      public_area:'Market Hill',listing_summary:'A quiet courtyard',
      availability_status:live?'available_soon':'available',public_visible:live,publishing_scope:scope,
      listing_eligible:true,lease_end_date:live?'2099-05-31':null,non_renewal_confirmed:live,
      enquiry_count:scope==='ipm'?7:0,enquiries_enabled:!live,
      can_publish:plan==='growth' && scope==='self'
    });
    const units = [
      listing('Live vacancy','ipm','published',true),listing('Hidden vacancy','pmc','published'),
      listing('Paused vacancy','pmc','paused'),listing('Private draft','self','draft'),
      listing('Managed draft','ipm','draft'),
      {...listing('Unrelated vacancy','self','published',true),landlord_id:randomUUID()}
    ];
    const {page,visit,calls} = await journey(t,{session:session(),respond(call) {
      if (call.path === '/rest/v1/landlord_subscriptions') return healthy([{landlord_id:user.id,
        status:'active',subscription_plan:plan,expires_at:'2099-01-01'}]);
      if (call.path.endsWith('/get_manageable_listing_units')) return healthy(units);
      // Simulate one stale managed response alongside the owner's legitimate self-managed enquiry.
      if (call.path.endsWith('/get_listing_leads')) return healthy([units[0],units[3]].map(unit=>({
        ...unit,lead_id:randomUUID(),status:'new',lead_name:unit.can_publish?'Direct contact':'Managed contact'
      })));
      return accountReads(call,'landlord');
    }});
    await page.setViewportSize({width,height:844});
    await visit('client.html');
    const summary = page.locator('#owner-listings-summary');
    await summary.getByRole('heading',{name:'Available Units',exact:true}).waitFor();
    for (const [status,count] of [['published',1],['draft',2],['paused',1],['hidden',1]]) {
      await summary.locator('[data-listing-count="'+status+'"]').filter({hasText:new RegExp('^'+count+'$')}).waitFor();
    }
    assert.equal(calls.some(c => c.path.endsWith('/get_listing_leads')),false);
    assert.equal(await page.evaluate(()=>document.documentElement.scrollWidth > innerWidth),false);
    await summary.getByRole('button',{name:'View listings',exact:true}).click();
    const cards = page.locator('article:visible').filter({has:page.locator('[data-listing-manager]')});
    await cards.filter({hasText:'Live vacancy'}).waitFor();
    assert.equal(await cards.count(),5);
    assert.equal(await cards.filter({hasText:'Unrelated vacancy'}).count(),0);
    for (const unit of units.slice(0,5)) {
      const card = cards.filter({hasText:unit.listing_title});
      const label = {ipm:'Managed by IPM',pmc:'Managed by PMC',self:'Self-managed'}[unit.publishing_scope];
      assert.equal(await card.locator('[data-listing-manager]').innerText(),label);
      assert.equal(await card.getByText('View only',{exact:true}).isVisible(),!unit.can_publish);
      assert.equal(await card.getByRole('button',{name:'Edit listing'}).count(),Number(unit.can_publish));
      assert.equal(await card.getByRole('link',{name:'View public page'}).count(),Number(unit.public_visible));
    }
    const live = cards.filter({hasText:'Live vacancy'});
    assert.match(await live.innerText(),/ZAR 650[.]00/);
    assert.match(await live.locator('[data-enquiry-count]').innerText(),/\b7\b/);
    assert.ok(await live.locator('[data-enquiry-unavailable]').isVisible());
    assert.equal(await live.getByRole('link',{name:'View public page'}).count(),1);
    assert.equal(await live.getByRole('button',{name:'Schedule'}).count(),0);
    assert.match(await live.innerText(),/Available soon/i);
    const paused = cards.filter({hasText:'Paused vacancy'});
    assert.ok(await paused.locator('[data-listing-paused]').isVisible());
    assert.doesNotMatch(await paused.innerText(),/Choose Edit listing/);
    assert.equal(await paused.getByRole('link',{name:'View public page'}).count(),0);
    await live.locator('summary').click();
    await live.getByText('Market Hill',{exact:true}).waitFor();
    await live.getByText('A quiet courtyard',{exact:true}).waitFor();
    await cards.filter({hasText:'Hidden vacancy'}).getByText('Hidden',{exact:true}).waitFor();
    assert.equal(calls.some(c => c.path.endsWith('/get_listing_leads')),plan==='growth');
    const names=page.locator('p[x-text="lead.lead_name"]:visible');
    if (plan==='growth') await names.filter({hasText:'Direct contact'}).waitFor();
    assert.deepEqual(await names.allInnerTexts(),plan==='growth'?['Direct contact']:[]);
    assert.equal(calls.some(c => c.path.endsWith('/upsert_unit_listing')),false);
    assert.equal(await page.evaluate(()=>document.documentElement.scrollWidth > innerWidth),false);
  });
}

test('an unavailable listing summary can be retried without losing other dashboard results', async t => {
  let attempts = 0;
  const {page,visit} = await journey(t,{session:session(),respond(call) {
    if (call.path.endsWith('/get_manageable_listing_units')) return ++attempts===1
      ? healthy({message:'Private details'},400) : healthy([]);
    return accountReads(call,'landlord');
  }});
  await visit('client.html');
  const summary = page.locator('#owner-listings-summary');
  const retry = summary.getByRole('button',{name:'Retry',exact:true});
  await retry.waitFor();
  await page.getByText('Total Properties',{exact:true}).first().waitFor();
  assert.doesNotMatch(await summary.innerText(),/Private details/);
  await retry.click();
  await summary.getByText('No unit listings have been saved yet.',{exact:true}).waitFor();
  assert.equal(attempts,2);
});

for (const [kind,role,scope] of [
  ['free landlord','landlord','ipm'], ['paid landlord','landlord','self'],
  ['personal staff','staff','self'], ['IPM','staff','ipm'],
  ['PMC leader','management_leader','pmc'], ['PMC staff','management_staff','pmc']
]) {
  test(kind+' sees only permitted listing actions on Available Units', async t => {
    const free = kind === 'free landlord', leads = kind === 'paid landlord';
    const owner = {id:role === 'landlord' ? user.id : randomUUID(),full_name:'Test landlord'};
    const profile = {id:user.id,role,email:user.email,full_name:'Listing test',country_id:country.id};
    if (role === 'staff' || role === 'management_staff') profile.landlord_id = owner.id;
    if (role === 'staff') profile.staff_type = kind === 'IPM' ? 'freelancer' : 'landlord';
    if (kind === 'IPM') profile.staff_subscription_status = 'active';
    const company = {id:randomUUID(),leader_profile_id:kind === 'PMC leader' ? user.id : randomUUID(),
      subscription_status:'active',company_name:'Test company'};
    const grant = {id:randomUUID(),landlord_id:owner.id,landlord:owner,staff_profile_id:user.id,status:'approved',
      all_properties:true,can_view_properties:true,can_view_units:true,can_publish_listings:true,can_manage_leads:false};
    const listing = (publishing_scope,can_publish) => ({
      landlord_id:owner.id,property_id:randomUUID(),property_name:'Fixture Court',unit_id:randomUUID(),
      unit_number:'A1',unit_status:'vacant',monthly_rent:650,country_id:country.id,currency_code:'MYR',
      listing_id:randomUUID(),listing_title:'Fixture '+publishing_scope,listing_status:'draft',
      publishing_scope,can_publish
    });
    const units = [listing(scope,!free)];
    if (leads) units.push(listing('ipm',false),listing('pmc',false));
    const {page,visit,calls} = await journey(t,{session:session(),respond(call) {
      if (call.path === '/rest/v1/profiles' && call.url.searchParams.has('id')) return healthy([profile]);
      if (call.path === '/rest/v1/landlord_subscriptions') return healthy([{landlord_id:owner.id,status:'active',
        subscription_plan:free?'free':'growth',expires_at:'2099-01-01'}]);
      if (call.path === '/rest/v1/staff_permissions') return healthy([grant]);
      if (call.path === '/rest/v1/management_companies') return healthy([company]);
      if (call.path === '/rest/v1/management_staff_permissions') return healthy([{...grant,company,management_company_id:company.id}]);
      if (call.path === '/rest/v1/management_landlord_permissions') return healthy([{...grant,management_company_id:company.id}]);
      if (call.path.endsWith('/get_manageable_listing_units')) return healthy(units);
      if (call.path.endsWith('/upsert_unit_listing')) return healthy(units[0].listing_id);
      return accountReads(call,role);
    }});
    const button = name => page.getByRole('button',{name,exact:true});
    await page.setViewportSize({width:1366,height:900});
    await visit('client.html');
    const open = button(leads?'Leads':'Listings').first();
    await open.waitFor();
    if (role!=='landlord') {
      assert.equal(await page.locator('#owner-listings-summary:visible').count(),0);
      assert.equal(calls.some(c => c.path.endsWith('/get_manageable_listing_units')),false);
    }
    await open.click();
    if (free) await page.setViewportSize({width:390,height:844});
    for (const unit of units) {
      const card = page.locator('article:visible').filter({hasText:unit.listing_title});
      await card.waitFor();
      assert.equal(await card.getByRole('button',{name:'Edit listing'}).count(),unit.can_publish?1:0);
    }
    assert.equal(calls.some(c => c.path.endsWith('/get_listing_leads')),leads);
    assert.equal(await page.locator('select[x-model="leads.filterStatus"]:visible').count(),leads?1:0);
    assert.equal(await button('Publish Unit Listing').count(),free?0:1);
    if (free) {
      assert.equal(await page.evaluate(()=>document.documentElement.scrollWidth > innerWidth),false);
    } else {
      await button('Edit listing').click();
      const picker = page.locator('select[x-model="leads.listingForm.unitId"]:visible');
      await picker.locator('option[value="'+units[0].unit_id+'"]').waitFor({state:'attached'});
      assert.deepEqual(await picker.evaluate(el => Array.from(el.options,o => o.value).filter(Boolean)),[units[0].unit_id]);
      assert.equal(await picker.inputValue(),units[0].unit_id);
      const title = 'Updated vacancy for ' + kind;
      await page.locator('input[x-model\\.trim="leads.listingForm.title"]:visible').fill(title);
      const save = button('Save Listing');
      // Edit scrolls the form into view. Finish scrolling before activating Save.
      await save.evaluate(el => el.scrollIntoView({behavior:'instant',block:'center'}));
      assert.equal(await save.isEnabled(),true);
      const [write] = await Promise.all([
        page.waitForRequest(req => req.method() === 'POST' && req.url() === api.origin + '/rest/v1/rpc/upsert_unit_listing'),
        kind === 'PMC staff' ? save.press('Enter') : save.click()
      ]);
      assert.equal(write.postDataJSON().p_title,title);
      await page.getByText('Listing saved. Check its visibility in My Unit Listings.',{exact:true}).waitFor();
      await button('Publish Unit Listing').waitFor();
      await picker.waitFor({state:'hidden'});
    }
    const writes = calls.filter(c => c.path.endsWith('/upsert_unit_listing'));
    assert.deepEqual(writes.map(c => c.body.p_unit_id),free?[]:[units[0].unit_id]);
  });
}

test('an occupied unit needs a separate lease decision before its locked date can be published', async t => {
  const row={landlord_id:user.id,property_id:randomUUID(),property_name:'Lease review',unit_id:randomUUID(),
    unit_number:'B2',unit_status:'occupied',monthly_rent:325,country_id:country.id,currency_code:'MYR',
    listing_id:null,publishing_scope:'self',can_publish:true,listing_eligible:false,non_renewal_confirmed:false,
    can_confirm_non_renewal:true,confirmation_lease_id:randomUUID(),lease_end_date:'2099-01-31',
    listing_block_reason:'The landlord or authorised manager must confirm non-renewal before publishing.'};
  const {page,visit,calls}=await journey(t,{session:session(),respond(call){
    if (call.path==='/rest/v1/landlord_subscriptions') return healthy([{landlord_id:user.id,status:'active',
      subscription_plan:'growth',expires_at:'2099-01-01'}]);
    if (call.path.endsWith('/get_manageable_listing_units')) return healthy([row]);
    if (call.path.endsWith('/set_listing_non_renewal')) {
      row.non_renewal_confirmed=call.body.p_confirmed;
      row.listing_eligible=row.non_renewal_confirmed;
      row.listing_block_reason=null;
      return healthy(null);
    }
    return accountReads(call,'landlord');
  }});
  await page.setViewportSize({width:1366,height:900});
  await visit('client.html');
  await page.getByRole('button',{name:'Leads',exact:true}).first().click();
  await page.setViewportSize({width:390,height:844});
  const decision=page.locator('[data-non-renewal]:visible');
  await decision.click();
  const dialog=page.getByRole('dialog');
  await dialog.getByRole('button',{name:'Confirm non-renewal',exact:true}).click();
  await decision.filter({hasText:'Withdraw confirmation'}).waitFor();
  assert.deepEqual(calls.filter(c=>c.path.endsWith('/set_listing_non_renewal')).map(c=>c.body),[{
    p_unit_id:row.unit_id,p_lease_id:row.confirmation_lease_id,p_end_date:row.lease_end_date,p_confirmed:true
  }]);
  await page.getByRole('button',{name:'Create listing',exact:true}).click();
  const available=page.locator('select[x-model="leads.listingForm.availabilityStatus"]:visible');
  const date=page.locator('input[x-model="leads.listingForm.availableFrom"]:visible');
  assert.equal(await available.inputValue(),'available_soon');
  assert.equal(await date.inputValue(),'2099-02-01');
  assert.ok(await date.isDisabled() && await available.isDisabled());
  assert.equal(calls.some(c=>c.path.endsWith('/upsert_unit_listing')),false);
  assert.equal(await page.evaluate(()=>document.documentElement.scrollWidth>innerWidth),false);
});

test('a replacement IPM checks a paused listing on mobile and confirms the final version before publishing', async t => {
  const owner={id:randomUUID(),full_name:'Test owner'};
  const grant={id:randomUUID(),staff_profile_id:user.id,landlord_id:owner.id,landlord:owner,
    status:'approved',all_properties:true,can_view_properties:true,can_view_units:true,
    can_publish_listings:true,can_manage_leads:false};
  const listing={landlord_id:owner.id,property_id:randomUUID(),property_name:'Courtyard',unit_id:randomUUID(),
    unit_number:'A1',unit_status:'vacant',monthly_rent:650,bathrooms:1,country_id:country.id,currency_code:'MYR',
    listing_id:randomUUID(),listing_title:'Handover vacancy',listing_status:'paused',listing_summary:'Quiet courtyard',
    public_area:'Market Hill',available_from:'2099-06-01',availability_status:'available',public_visible:false,
    photo_urls:['https://example.invalid/previous.jpg'],publishing_scope:'ipm',can_publish:true,enquiries_enabled:false};
  const {page,visit,calls} = await journey(t,{session:session(),respond(call) {
    if (call.path==='/rest/v1/profiles' && call.url.searchParams.has('id')) return healthy([{id:user.id,
      role:'staff',email:user.email,full_name:'New manager',country_id:country.id,landlord_id:owner.id,
      staff_type:'freelancer',staff_subscription_status:'active'}]);
    if (call.path==='/rest/v1/staff_permissions') return healthy([grant]);
    if (call.path==='/rest/v1/landlord_subscriptions') return healthy([{landlord_id:owner.id,status:'active',
      subscription_plan:'growth',expires_at:'2099-01-01'}]);
    if (call.path.endsWith('/get_manageable_listing_units')) return healthy([listing]);
    if (call.path.endsWith('/upsert_unit_listing')) {
      Object.assign(listing,{listing_status:call.body.p_status,public_visible:true,listing_title:call.body.p_title});
      return healthy(listing.listing_id);
    }
    return accountReads(call,'staff');
  }});
  const button = name=>page.getByRole('button',{name,exact:true});
  await page.setViewportSize({width:1366,height:900});
  await visit('client.html');
  await button('Listings').first().click();
  await page.setViewportSize({width:390,height:844});
  await page.locator('[data-listing-paused]:visible').waitFor();
  await button('Edit listing').click();
  const status=page.locator('select[x-model="leads.listingForm.status"]:visible');
  assert.equal(await status.inputValue(),'paused');
  await status.selectOption('published');
  const review=page.locator('input[data-listing-review]:visible');
  await review.waitFor();
  const publish=button('Publish Listing');
  assert.ok(await publish.isDisabled());
  await review.check();
  assert.ok(await publish.isEnabled());
  await page.locator('input[x-model\\.trim="leads.listingForm.title"]:visible').fill('Reviewed unit');
  assert.ok(await publish.isDisabled());
  assert.equal(await review.isChecked(),false);
  assert.equal(calls.some(c=>c.path.endsWith('/upsert_unit_listing')),false);
  assert.equal(await page.evaluate(()=>document.documentElement.scrollWidth>innerWidth),false);
  await review.check();
  await publish.click();
  await page.getByRole('link',{name:'View public page'}).waitFor();
  await page.locator('[data-enquiry-unavailable]:visible').waitFor();
  assert.deepEqual(calls.filter(c=>c.path.endsWith('/upsert_unit_listing')).map(c=>
    [c.body.p_unit_id,c.body.p_status,c.body.p_title]),[[listing.unit_id,'published','Reviewed unit']]);
  assert.equal(calls.some(c=>c.path.endsWith('/get_listing_leads')),false);
});

test('a PMC leader can schedule only for the authorized property in a mixed portfolio',async t => {
  const company={id:randomUUID(),leader_profile_id:user.id,company_name:'Fixture PMC',subscription_status:'active'};
  const leads=['Manage only','Can book','Booking paused'].map((name,index)=>({
    lead_id:randomUUID(),landlord_id:randomUUID(),property_id:randomUUID(),country_id:country.id,unit_id:randomUUID(),
    listing_id:randomUUID(),lead_name:name,property_name:'Test homes',unit_number:String(index+1),status:'new',
    can_schedule:index===1
  }));
  const grants=leads.map((lead,index)=>({
    id:randomUUID(),management_company_id:company.id,leader_profile_id:user.id,status:'approved',
    landlord_id:lead.landlord_id,landlord:{id:lead.landlord_id,full_name:'Owner '+index},
    all_properties:false,property_ids:[lead.property_id],can_view_properties:true,can_view_units:true,
    can_publish_listings:false,can_manage_leads:true,can_schedule_viewings:index>0
  }));
  const {page,visit,calls}=await journey(t,{session:session(),respond(call) {
    if (call.path==='/rest/v1/management_companies') return healthy([company]);
    if (call.path==='/rest/v1/management_landlord_permissions') return healthy(grants);
    if (call.path.endsWith('/get_listing_leads')) return healthy(leads);
    if (call.path.endsWith('/schedule_listing_viewing')) return healthy(null);
    return accountReads(call,'management_leader');
  }});
  await page.setViewportSize({width:1366,height:900});
  await visit('client.html');
  await page.getByRole('button',{name:'Leads',exact:true}).first().click();
  const row=lead=>page.getByRole('row').filter({has:page.getByText(lead.lead_name,{exact:true})});
  const schedule=lead=>row(lead).getByRole('button',{name:'Schedule',exact:true});
  for (const lead of leads) {
    await row(lead).waitFor();
    assert.equal(await schedule(lead).count(),Number(lead.can_schedule));
    assert.equal(await row(lead).locator('select option[value="viewing_scheduled"]').count(),0);
    assert.ok(await row(lead).getByRole('button',{name:'Follow Up',exact:true}).isVisible());
  }
  page.once('dialog',dialog=>dialog.accept('2099-06-01 13:00'));
  const [request]=await Promise.all([
    page.waitForRequest(req=>req.method()==='POST' && req.url()===api.origin+'/rest/v1/rpc/schedule_listing_viewing'),
    schedule(leads[1]).click()
  ]);
  assert.equal(request.postDataJSON().p_lead_id,leads[1].lead_id);
  assert.equal(calls.some(call=>call.path.endsWith('/set_listing_lead_status')),false);
});

for (const role of ['landlord','super_admin']) {
  test(role+' lead totals and rows follow the latest status even when an earlier response arrives last', async t => {
    const leads = ['new','viewing_requested','viewing_requested','viewing_scheduled','follow_up','converted']
      .map((status,i) => ({lead_id:randomUUID(),landlord_id:user.id,property_id:randomUUID(),
        country_id:country.id,status,lead_name:'Visitor '+i,can_schedule:true}));
    const {page,visit} = await journey(t,{session:session(),respond(call) {
      if (call.path === '/rest/v1/landlord_subscriptions') return healthy([{status:'active',subscription_plan:'starter',expires_at:'2099-01-01'}]);
      if (call.path.endsWith('/get_listing_leads')) {
        const status = call.body.p_status;
        if (status === 'lost') return unavailable();
        return healthy(leads.filter(lead => !status || lead.status === status));
      }
      return accountReads(call,role);
    }});
    const pending = Promise.withResolvers();
    const leadUrl = api.origin + '/rest/v1/rpc/get_listing_leads';
    const isSlow = req => req.method() === 'POST' && req.url() === leadUrl && req.postDataJSON().p_status === 'new';
    await page.route(leadUrl,async route => {
      if (!isSlow(route.request())) return route.fallback();
      await pending.promise;
      await route.fulfill({status:200,headers:{'access-control-allow-origin':site},json:[leads[0]]});
    });
    await page.setViewportSize({width:1366,height:900});
    await visit('client.html');
    if (role === 'super_admin') await page.getByRole('button',{name:'Open navigation'}).click();
    await page.getByRole('button',{name:'Leads',exact:true}).first().click();
    if (role === 'landlord') await page.setViewportSize({width:390,height:844});
    const status = page.locator('select[x-model="leads.filterStatus"]:visible');
    const totals = page.locator('p[x-text^="leadStats()"]:visible');
    await page.getByText('Visitor 5',{exact:true}).waitFor();
    assert.deepEqual(await totals.allInnerTexts(),['1','2','1','1']);
    const slow = page.waitForResponse(r => isSlow(r.request()));
    try {
      await Promise.all([page.waitForRequest(isSlow),status.selectOption('new')]);
      await status.selectOption('follow_up');
      await page.getByText('Visitor 4',{exact:true}).waitFor();
    } finally {
      pending.resolve();
    }
    await (await slow).finished();
    await page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(() => resolve()))));
    assert.equal(await status.inputValue(),'follow_up');
    assert.deepEqual(await totals.allInnerTexts(),['0','0','1','0']);
    assert.deepEqual(await page.locator('p[x-text="lead.lead_name"]:visible').allInnerTexts(),['Visitor 4']);
    await status.selectOption('lost');
    await page.getByText('Listing leads could not be loaded.',{exact:true}).waitFor();
    assert.equal(await page.locator('p[x-text="lead.lead_name"]:visible').count(),0);
    await status.selectOption('');
    await page.getByText('Visitor 5',{exact:true}).waitFor();
    assert.deepEqual(await totals.allInnerTexts(),['1','2','1','1']);
  });
}

test('a personal staff invitation on mobile keeps the draft until the landlord chooses property access',async t => {
  const building = {id:randomUUID(),landlord_id:user.id,name:'Maple Court'};
  const writes = [];
  const {page,visit} = await journey(t,{session:session(),respond(call) {
    if (call.path === '/rest/v1/landlord_subscriptions') return healthy([{status:'active',subscription_plan:'starter',
      expires_at:'2099-12-31',personal_staff_limit:1}]);
    if (call.path === '/rest/v1/properties') return healthy([building]);
    if (call.path === '/rest/v1/invite_tokens' && call.method === 'POST') {
      writes.push(call.body);
      return healthy([],201);
    }
    return accountReads(call,'landlord');
  }});
  await page.setViewportSize({width:1366,height:900});
  await visit('client.html');
  const button = name => page.getByRole('button',{name,exact:true});
  await button('Staff').first().click();
  await button('Invite Staff').click();
  await page.setViewportSize({width:360,height:760});
  const form = page.locator('form').filter({has:button('Create Invite')});
  const property = form.getByRole('checkbox',{name:building.name});
  await property.waitFor();
  const name = form.getByRole('textbox',{name:'Full name'});
  await measureEditor(t,page,form,'Staff permissions');
  const create = form.getByRole('button',{name:'Create Invite'});
  assert.ok(await create.evaluate(el=>el.getBoundingClientRect().bottom<=innerHeight));
  await page.setViewportSize({width:640,height:320});
  await create.scrollIntoViewIfNeeded();
  assert.ok(await create.evaluate(el=>el.getBoundingClientRect().top>=0 && el.getBoundingClientRect().bottom<=innerHeight));
  await page.setViewportSize({width:360,height:760});
  await name.fill('Example Employee');
  await form.getByRole('textbox',{name:'Email'}).fill('employee@example.invalid');
  assert.equal(await form.getByRole('checkbox',{name:'All properties'}).isChecked(),false);
  await button('Create Invite').click();
  await form.getByRole('alert').filter({hasText:/Select at least one property/}).waitFor();
  assert.equal(writes.length,0);
  assert.equal(await name.inputValue(),'Example Employee');
  await property.check();
  await button('Create Invite').click();
  await button('Create Invite').waitFor({state:'hidden'});
  assert.equal(writes.length,1);
  assert.equal(writes[0].metadata.all_properties,false);
  assert.deepEqual(writes[0].metadata.property_ids,[building.id]);
});

for (const [kind,role,initial] of [
  ['landlord','landlord',null], ['IPM','staff','ZAR'], ['PMC','management_leader','EUR'],
  ['personal staff','staff'], ['PMC staff','management_staff'], ['tenant','tenant']
]) {
  test(kind+' operating currency in Settings respects ownership and saved values',async t => {
    const owner = {id:randomUUID(),full_name:'Linked owner',default_currency_code:'BWP'};
    const company = {id:randomUUID(),leader_profile_id:kind==='PMC'?user.id:randomUUID(),
      company_name:'Example PMC',subscription_status:'active',default_currency_code:initial ?? 'ZAR'};
    const profile = {id:user.id,full_name:'Fixture member',email:user.email,role,country_id:country.id,
      default_currency_code:kind==='PMC'?null:initial};
    if (role==='staff') profile.staff_type = kind==='IPM'?'freelancer':'landlord';
    if (role==='staff' || role==='management_staff') profile.landlord_id = owner.id;
    const grant = {id:randomUUID(),landlord_id:owner.id,landlord:owner,staff_profile_id:user.id,
      status:'approved',all_properties:true,can_view_properties:true,can_view_finance:true};
    const writes = [];
    let reject = kind==='landlord';
    const {page,visit} = await journey(t,{session:session(),respond(call) {
      if (call.path.endsWith('/rpc/set_operating_currency')) {
        writes.push(call.body);
        if (reject) return healthy({code:'23514',message:'Currency update declined.'},400);
        const account = kind==='PMC'?company:profile;
        account.default_currency_code = call.body.p_currency_code;
        return healthy(account.default_currency_code);
      }
      if (call.method==='GET') {
        if (call.path==='/rest/v1/profiles' && call.url.searchParams.has('id')) return healthy([profile]);
        if (call.path==='/rest/v1/staff_permissions') return healthy([grant]);
        if (call.path==='/rest/v1/management_companies') {
          const fields = call.url.searchParams.get('select') || '*';
          return healthy([{...company,default_currency_code:fields==='*' || fields.includes('default_currency_code')
            ? company.default_currency_code:undefined}]);
        }
        if (call.path==='/rest/v1/management_landlord_permissions') return healthy([{...grant,management_company_id:company.id}]);
        if (call.path==='/rest/v1/management_staff_permissions') return healthy([{...grant,company,management_company_id:company.id}]);
      }
      if (call.path.endsWith('/tenant_landlord_relationships') || call.path.endsWith('/tenant_unit_contacts')) return healthy([]);
      return accountReads(call,role);
    }});
    const picker = page.locator('select[data-operating-currency]');
    const save = page.locator('button[data-save-currency]');
    const open = async () => {
      await page.getByRole('button',{name:'Settings',exact:true}).first().click();
      await page.getByRole('heading',{name:'Settings',exact:true}).waitFor();
    };
    await page.setViewportSize({width:1366,height:900});
    await visit('client.html');
    await open();
    const profileForm = page.locator('form').filter({has:page.getByRole('button',{name:'Save Profile',exact:true})});
    await measureEditor(t,page,profileForm,'Profile '+kind);
    const passwords = page.locator('[data-password-editor]');
    const toggle = passwords.locator('summary');
    assert.equal(await passwords.locator('form').isVisible(),false);
    await page.getByRole('button',{name:'Manage sessions',exact:true}).waitFor();
    await page.setViewportSize({width:360,height:760});
    await toggle.press('Enter');
    assert.equal(await passwords.locator('input[type=password]:visible').count(),3);
    assert.ok(await passwords.evaluate(el=>el.scrollWidth<=el.clientWidth+1));
    await toggle.press('Space');
    assert.equal(await passwords.locator('form').isVisible(),false);
    await page.setViewportSize({width:1366,height:900});
    if (initial===undefined) {
      assert.equal(await picker.isVisible(),false);
      assert.equal(await save.isVisible(),false);
      assert.deepEqual(writes,[]);
      return;
    }
    await picker.waitFor();
    assert.equal(await picker.inputValue(),initial || 'USD');
    await page.setViewportSize({width:360,height:760});
    assert.ok(await picker.evaluate(el=>el.getBoundingClientRect().right<=innerWidth && document.documentElement.scrollWidth<=innerWidth));
    await picker.selectOption('GBP');
    if (reject) {
      await save.click();
      await page.locator('[role="alert"]:visible, [x-text="settings.error"]:visible').first().waitFor();
      assert.equal(profile.default_currency_code,null);
      assert.deepEqual(writes,[{p_currency_code:'GBP'}]);
      reject = false;
      await picker.selectOption('GBP');
    }
    await save.click();
    await page.waitForFunction(()=>Alpine.$data(document.querySelector('[x-data="mushavoApp()"]')).operatingCurrency()==='GBP');
    assert.deepEqual(writes,Array(kind==='landlord'?2:1).fill({p_currency_code:'GBP'}));
    assert.equal(owner.default_currency_code,'BWP');
    await page.setViewportSize({width:1366,height:900});
    await page.reload();
    await open();
    await picker.waitFor();
    assert.equal(await picker.inputValue(),'GBP');
  });
}

for (const [kind,role] of [
  ['free landlord','landlord'], ['paid landlord','landlord'], ['personal staff','staff'], ['IPM','staff'],
  ['PMC leader','management_leader'], ['PMC staff','management_staff'], ['tenant','tenant'],
  ['super admin','super_admin'], ['admin staff','admin_staff']
]) {
  async function openAccount(t, dashboard = false, repairs = false, expirations = false, touch = false, drafting = false) {
    const admin = ['super_admin','admin_staff'].includes(role);
    const owner = {id:role === 'landlord' ? user.id : randomUUID(),full_name:'Fixture Owner'};
    const profile = {id:user.id,role,email:user.email,full_name:'Fixture Member',country_id:country.id};
    if (role === 'staff' || role === 'management_staff') profile.landlord_id = owner.id;
    if (role === 'staff') profile.staff_type = kind === 'IPM' ? 'freelancer' : 'landlord';
    if (kind === 'IPM') profile.staff_subscription_status = 'active';
    const otherOwner = {id:randomUUID(),full_name:'Second Fixture Owner'};
    if (kind === 'IPM') {
      owner.full_name = 'Fixture Owner of the Long Portfolio Name';
      profile.full_name = 'Fixture Member with a Long Account Name';
    }
    const property = {id:randomUUID(),name:'Fixture Court',landlord_id:owner.id,country_id:country.id};
    const company = {id:randomUUID(),leader_profile_id:kind === 'PMC leader' ? user.id : randomUUID(),
      country_id:country.id,subscription_status:'active',company_name:'Fixture Company'};
    const grant = {id:randomUUID(),landlord_id:owner.id,landlord:owner,staff_profile_id:user.id,status:'approved',
      all_properties:true,can_view_properties:true,can_view_units:true};
    if (drafting) Object.assign(grant,{can_view_leases:true,can_edit_leases:true});
    if (repairs) Object.assign(grant,{
      can_view_leases:true,can_manage_maintenance:kind!=='personal staff',
      can_create_maintenance:kind==='IPM' || kind==='PMC leader',
      can_assign_maintenance:kind==='PMC leader'
    });
    const tables = {
      properties:[property],admin_staff_country_assignments:[{country_id:country.id,staff_profile_id:user.id}],
      landlord_subscriptions:[{landlord_id:owner.id,status:'active',expires_at:'2099-01-01',
        subscription_plan:kind === 'free landlord' ? 'free' : 'growth'}],
      staff_permissions:[grant],management_companies:[company],
      management_landlord_permissions:[{...grant,management_company_id:company.id}],
      management_staff_permissions:[{...grant,company,management_company_id:company.id}]
    };
    if (repairs) {
      const unit = {id:randomUUID(),property_id:property.id,properties:property,unit_number:'Suite 21',
        bedrooms:2,bathrooms:1,status:'occupied'};
      const lease = {id:randomUUID(),unit_id:unit.id,tenant_id:randomUUID(),landlord_id:owner.id,
        start_date:'2025-01-01',end_date:'2099-12-31',status:'active'};
      tables.units = [unit];
      tables.leases = [lease];
      tables.property_inspections = [{id:randomUUID(),unit_id:unit.id,tenant_id:lease.tenant_id,lease_id:lease.id,
        landlord_id:owner.id,property_id:property.id,status:'draft',inspection_type:'routine',
        created_at:'2026-02-10',summary_notes:'Test kitchen seals'}];
      tables.maintenance_requests = grant.can_manage_maintenance ? [{id:randomUUID(),unit_id:unit.id,lease_id:lease.id,
        landlord_id:owner.id,description:'Replace kitchen seals',priority:'high',status:'open',created_at:'2026-02-11'}] : [];
    } else if (kind === 'IPM') {
      tables.staff_permissions.push({...grant,id:randomUUID(),landlord_id:otherOwner.id,landlord:otherOwner});
      tables.properties.push({...property,id:randomUUID(),name:'Second Court',landlord_id:otherOwner.id});
    }
    if (role === 'tenant') {
      const tenant = {id:randomUUID(),landlord_id:owner.id,profile_id:user.id,full_name:profile.full_name,invite_accepted:true};
      tables.tenants = [tenant];
      tables.leases = [{id:randomUUID(),landlord_id:owner.id,tenant_id:tenant.id,unit_id:randomUUID(),status:'active',
        units:{unit_number:'1',properties:property},monthly_rent:500,start_date:'2025-01-01',end_date:'2099-01-01'}];
    }
    if (dashboard && !admin && role !== 'tenant') {
      const statuses = kind === 'free landlord' ? ['vacant'] : ['occupied','vacant','occupied'];
      tables.units = statuses.map((status,i)=>({id:randomUUID(),property_id:property.id,status,
        unit_number:'Suite '+[21,3,12][i],bedrooms:2,bathrooms:1,monthly_rent:850}));
      tables.maintenance_requests = ['open','in_progress','resolved'].map(status=>({id:randomUUID(),status}));
    }
    if (expirations) {
      const sampleLease = (landlord,unit) => ({id:randomUUID(),landlord_id:landlord.id,monthly_rent:850,currency_code:'USD',
        start_date:'2025-01-01',end_date:'2099-01-01',status:'active',tenants:{full_name:'Test Resident',phone:'555123',email:'resident@example.invalid'},
        units:{unit_number:unit,property_id:property.id,properties:{name:'Test Court'}}});
      tables.leases = [sampleLease(owner,'Suite 21')];
      if (kind==='PMC leader') {
        const companyGrant = tables.management_landlord_permissions[0];
        companyGrant.can_view_leases = true;
        tables.management_landlord_permissions.push({...companyGrant,id:randomUUID(),landlord_id:otherOwner.id,
          landlord:otherOwner,can_view_tenants:true,can_view_payments:true});
        tables.leases.push(sampleLease(otherOwner,'Suite 22'));
      }
      if (kind==='PMC staff') {
        tables.management_landlord_permissions[0].can_view_leases = true;
        Object.assign(tables.management_staff_permissions[0],{can_view_leases:true,can_view_tenants:true,can_view_payments:true});
      }
      if (role==='landlord') tables.payment_submissions = [{id:randomUUID(),lease_id:tables.leases[0].id,tenant_id:randomUUID(),
        tenants:{full_name:'Dylan Test'},amount_claimed:1500,currency_code:'USD',payment_date:'2026-12-20',payment_method:'cash',
        rent_period_label:'December 2026',status:'pending',proof_image_path:'test/proof.png',leases:tables.leases[0]}];
    }
    if (drafting) tables.leases = [{id:randomUUID(),landlord_id:owner.id,monthly_rent:2789,currency_code:'USD',
      start_date:'2025-01-01',end_date:'2099-01-01',status:'active',tenants:{full_name:'Confidential Tenant'},
      units:{unit_number:'Suite 21',property_id:property.id,properties:property}}];
    if (dashboard && admin) {
      tables.admin_notes = ['open','done'].map(status=>({id:randomUUID(),assigned_to:user.id,created_by:user.id,status,title:'Test note'}));
    }
    const {page,visit,calls} = await journey(t,{touch,session:session(),respond(call) {
      const name = call.path.split('/').pop();
      if (drafting && name === 'lease-drafting') return healthy(call.body.action === 'preview'
        ? {provider:'OpenRouter',model:'first/model:free',backups:['next/model:free'],country:'Malaysia',version:1,token:'opaque',canSeeFinance:false,canSeeTenant:false}
        : {draft:'Fixture clause',usedModel:'next/model:free'});
      if (repairs && name === 'unit_assigned_staff') return healthy([]);
      if (repairs && name === 'maintenance_assignable_units') return healthy([{unit_id:tables.units[0].id}]);
      if (repairs && name === 'maintenance_assignable_staff') return healthy([
        {profile_id:randomUUID(),unit_id:tables.units[0].id,full_name:'Assigned technician'},
        {profile_id:randomUUID(),unit_id:randomUUID(),full_name:'Other unit technician'}
      ]);
      if (kind === 'IPM' && name === 'switch_staff_landlord') {
        assert.equal(call.body.p_landlord_id,otherOwner.id);
        profile.landlord_id = otherOwner.id;
        return healthy(true);
      }
      if (dashboard && name === 'get_manageable_listing_units') {
        return healthy([{landlord_id:user.id,listing_id:randomUUID(),listing_status:'draft',public_visible:false}]);
      }
      if (dashboard && name === 'properties' && call.method === 'HEAD') return {...healthy(null),count:1};
      if (name === 'profiles' && call.url.searchParams.has('id')) return healthy([profile]);
      if (call.method === 'GET' && tables[name]) return healthy(tables[name]);
      if (name === 'tenant_landlord_relationships') return healthy([{landlord_id:owner.id,landlord_name:owner.full_name}]);
      if (name === 'tenant_unit_contacts') return healthy([]);
      return accountReads(call,admin ? 'super_admin' : role);
    }});
    const shell = page.locator(admin ? '#super-admin-shell' : role === 'tenant' ? '#tenant-shell' : '#landlord-staff-shell');
    const header = shell.locator('header');
    const language = header.locator('.mushavo-language-control select');
    await visit('client.html');
    await language.waitFor();
    await page.evaluate(() => document.fonts.ready);
    return {page,shell,header,language,owner,otherOwner,admin,calls};
  }

  if (['IPM','PMC leader','PMC staff','personal staff'].includes(kind)) {
    test('AI1 lease drafting honors role and grant changes for '+kind, async t => {
      const {page,shell,calls} = await openAccount(t,false,false,false,false,true);
      await page.setViewportSize({width:1366,height:900});
      await shell.locator('#landlord-staff-sidebar').getByRole('button',{name:'Leases',exact:true}).click();
      await shell.getByRole('button',{name:/Prepare lease details/i}).click();
      await shell.getByRole('textbox',{name:/editable lease worksheet/i}).waitFor();
      const panel = shell.locator('[data-lease-ai]');
      if (kind === 'IPM' || kind === 'PMC leader') {
        await panel.getByRole('button',{name:'Review AI request'}).click();
        await panel.getByText('next/model:free',{exact:true}).waitFor();
        await panel.getByRole('button',{name:'Confirm and generate'}).click();
        const draft = panel.locator('textarea');
        await draft.waitFor();
        await panel.getByText('Model used',{exact:true}).waitFor();
        assert.match(await panel.innerText(),/next\/model:free/);
        assert.doesNotMatch(await draft.inputValue(),/Confidential Tenant|2789|2,789/);
        await panel.evaluate(el=>{ Alpine.$data(el).permissions.can_edit_leases = false; });
        await panel.waitFor({state:'detached'});
        assert.equal(await draft.count(),0);
        assert.equal(await panel.count(),0);
        assert.equal(await shell.evaluate(el=>Alpine.$data(el).assistedLease.text),'');
      } else {
        assert.equal(await panel.count(),0);
        assert.equal(calls.some(c=>c.path.endsWith('/lease-drafting')),false);
      }
    });

    test('UI9 inspection and repair actions respect the grants for '+kind, async t => {
      const {page,shell,calls} = await openAccount(t,false,true);
      const canManage = kind !== 'personal staff';
      const canAssign = kind === 'PMC leader';
      const button = (root,name) => root.getByRole('button',{name,exact:true});
      const menu = name => button(shell.locator('#landlord-staff-sidebar'),name).click();
      const fits = async area => {
        await page.setViewportSize({width:320,height:844});
        assert.ok(await area.evaluate(el=>{
          const r=el.getBoundingClientRect();
          return r.height>0 && r.left>=-1 && r.right<=innerWidth+1 && el.scrollWidth<=el.clientWidth+1;
        }), kind+' on mobile');
        await page.setViewportSize({width:1366,height:900});
      };
      await page.setViewportSize({width:1366,height:900});
      await menu('Properties');
      await button(shell,'Open Units').click();
      await button(shell.getByRole('row').filter({hasText:'Suite 21'}),'View').click();
      const inspections = shell.locator('[data-unit-inspections]');
      const report = inspections.locator('[data-inspection-card]');
      await report.getByText('Test kitchen seals',{exact:true}).waitFor();
      assert.equal(await button(inspections,'Routine Inspection').isVisible(),canManage);
      assert.equal(await button(report,'Edit').isVisible(),canManage);
      assert.equal(await button(report,'Lock Record').isVisible(),canManage);
      assert.equal(await button(report,'Create revision').isVisible(),false);
      assert.equal(await button(report,'Sign Inspection').isVisible(),false);
      await fits(inspections);

      await menu('Maintenance');
      const repairs = shell.locator('[data-maintenance-page]');
      const row = repairs.locator('[data-request-row]').filter({hasText:'Replace kitchen seals'});
      await repairs.waitFor();
      if (canManage) await row.waitFor();
      else assert.equal(await row.count(),0);
      assert.equal(await button(repairs,'Add Maintenance').isVisible(),kind==='IPM' || canAssign);
      assert.equal(await repairs.locator('[x-model="maintenance.filters.assignedTo"]').isVisible(),canAssign);
      assert.equal(await button(row,'Update').isVisible(),canAssign);
      assert.equal(await button(row,'Delete').isVisible(),false);
      assert.equal(calls.some(c=>c.path.endsWith('/maintenance_assignable_staff')),canAssign);
      await fits(repairs);
      if (canAssign) {
        await button(row,'Update').click();
        const staff = repairs.locator('[x-model="maintenance.editForm.assignedTo"]');
        await staff.waitFor();
        assert.deepEqual(await staff.locator('option').allTextContents(),['Unassigned','Assigned technician']);
      }
    });
  }

  test('UI10 navigation and access at desktop, tablet and phone widths for '+kind, async t => {
    const {page,shell,header,admin,calls} = await openAccount(t,true,false,false,true);
    const tenant = role === 'tenant', owner = role === 'landlord', supervisor = role === 'super_admin';
    const button = (area,name) => area.getByRole('button',{name,exact:true});
    const widths = [1366,768,360];
    const resize = width => page.setViewportSize({width,height:width===360 ? 780 : 900});
    const links = admin
      ? {Landlords:true,Notes:true,Finance:true,Audit:supervisor,Pricing:supervisor,Staff:supervisor,'AI Lease Drafting':supervisor}
      : tenant
        ? {Home:true,Payments:true,Maintenance:true,Properties:false,Finance:false,Staff:false,Audit:false}
        : {Properties:true,Leases:true,Maintenance:true,Audit:false,Leads:kind==='paid landlord',
           Listings:kind!=='paid landlord',Landlords:kind==='IPM' || kind==='PMC leader',
           'My Account':owner || kind==='IPM' || kind==='PMC leader'};
    if (tenant) await shell.getByText('Outstanding Rent',{exact:true}).waitFor();
    for (const width of widths) {
      await resize(width);
      if (admin && width===360) {
        const intro = shell.locator('#super-admin-dashboard > .flex').first();
        assert.ok(await intro.evaluate(el=>el.querySelector('button').getBoundingClientRect().top <
          el.firstElementChild.getBoundingClientRect().bottom),'Refresh fits beside the introduction');
      }
      const drawer = admin || width < (tenant ? 768 : 1024);
      if (drawer) await button(header,'Open navigation').tap();
      const nav = shell.locator('nav:visible');
      await nav.locator('button').first().waitFor();
      const labels = (await nav.locator('button:visible').allInnerTexts()).map(label=>label.trim());
      for (const [label,expected] of Object.entries(links)) {
        assert.equal(labels.includes(label),expected,kind+' '+label+' at '+width);
      }
      if (drawer) {
        await button(shell.locator('aside:visible'),'Close navigation').click();
        await shell.locator('aside:visible').waitFor({state:'hidden'});
      }
      if (tenant) {
        const actions = shell.locator('[data-tenant-actions]');
        for (const name of ['Submit Payment','New Maintenance Request']) {
          assert.ok(await button(actions,name).isVisible(),name+' at '+width);
        }
        assert.equal(await shell.getByRole('button',{name:/Verify Payment|Log Payment|Assign Tenant/}).count(),0);
      }
    }
    if (admin || tenant) return;

    // These delegated accounts have property and unit viewing access only.
    await button(header,'Open navigation').click();
    const checkRentRequest = (start,section) => {
      const selections = calls.slice(start).filter(c=>c.path.endsWith('/units'))
        .map(c=>c.url.searchParams.get('select') || '').filter(fields=>fields.includes('bedrooms'));
      assert.ok(selections.length && selections.every(fields=>fields.includes('monthly_rent')===owner),
        kind+' unit rent request in '+section);
    };
    const start = calls.length;
    await button(shell.locator('aside:visible'),'Properties').click();
    const card = shell.locator('[data-property-card]').filter({hasText:'Fixture Court'});
    await button(card,'Open Units').click();
    const row = shell.locator('table[data-units] tbody tr').filter({hasText:'Suite 21'});
    await button(row,'View').waitFor();
    checkRentRequest(start,'Properties');
    for (const width of widths) {
      await resize(width);
      for (const name of ['Edit','Archive']) {
        assert.equal(await button(card,name).isVisible(),owner,kind+' property '+name+' at '+width);
      }
      assert.ok(await button(row,'View').isVisible(),kind+' can view units at '+width);
      assert.equal(await row.locator('[data-row-actions] summary').isVisible(),owner,kind+' unit actions at '+width);
      assert.equal((await row.innerText()).includes('850'),owner,kind+' rent at '+width);
    }

    await button(header,'Open navigation').click();
    const leaseStart = calls.length;
    await button(shell.locator('aside:visible'),'Leases').click();
    await shell.locator('[data-lease-list]').getByText('No leases yet.',{exact:true}).waitFor();
    checkRentRequest(leaseStart,'Leases');
  });

  if (['paid landlord','PMC leader','PMC staff','personal staff'].includes(kind)) {
    test('UI10 dashboard uses the right owner grants for '+kind, async t => {
      const {page,shell,calls,owner,otherOwner} = await openAccount(t,true,false,true);
      const isOwner = role==='landlord';
      const leader = role==='management_leader';
      const table = shell.locator('[data-expirations] table');
      await shell.locator('[x-text="dashboard.stats.units"]').filter({hasText:'3'}).waitFor();
      const reads = calls.filter(c=>c.path.endsWith('/leases') &&
        c.url.searchParams.get('end_date')?.startsWith('gte.'));
      assert.equal(reads.length,leader?2:kind==='personal staff'?0:1);
      if (kind==='personal staff') {
        await table.getByText('Hidden by permission',{exact:true}).waitFor();
        assert.equal(await table.getByRole('button',{name:'View',exact:true}).count(),0);
        return;
      }
      const inspect = async (landlord,unit,permitted)=>{
        const read = reads.find(c=>c.url.searchParams.get('landlord_id')?.includes(landlord.id));
        assert.ok(read);
        const fields = read.url.searchParams.get('select');
        for (const field of ['tenants(', 'monthly_rent','deposit_amount']) assert.equal(fields.includes(field),permitted,kind+' '+field);
        const row = table.locator('tbody tr').filter({hasText:unit});
        await row.getByRole('button',{name:'View',exact:true}).click();
        const close = shell.getByRole('button',{name:'Close lease details'});
        await close.waitFor();
        const details = await close.locator('xpath=ancestor::section[1]').innerText();
        for (const field of ['resident@example.invalid','555123','Monthly Rent','Deposit']) assert.equal(details.includes(field),permitted,kind+' '+field);
        await close.click();
      };
      await page.setViewportSize({width:390,height:844});
      await inspect(owner,'Suite 21',isOwner);
      if (leader) await inspect(otherOwner,'Suite 22',true);
      if (!isOwner) return;
      const payment = shell.getByRole('row').filter({hasText:'Dylan Test'});
      await payment.waitFor();
      const status = payment.getByText('Pending',{exact:true});
      for (const width of [320,390,768,1024,1280,1366]) {
        await page.setViewportSize({width,height:850});
        assert.ok(await status.evaluate(el=>el.getBoundingClientRect().height<=parseFloat(getComputedStyle(el).lineHeight)+10),
          'Pending stays on one line at '+width);
        for (const row of [payment,table.locator('tbody tr').filter({hasText:'Suite 21'})]) {
          assert.ok(await row.evaluate(el=>{
            const box=el.closest('table').parentElement;
            return box.scrollWidth<=box.clientWidth+1 && [...el.querySelectorAll('button')].filter(b=>b.offsetWidth)
              .every(b=>b.getBoundingClientRect().right<=box.getBoundingClientRect().right+1 && b.scrollWidth<=b.clientWidth+1);
          }), 'Dashboard actions at '+width);
        }
      }
    });
  }

  test('UI1/UI2 compact controls and navigation for '+kind, async t => {
    const {page,shell,header,language,owner,otherOwner,admin} = await openAccount(t);
    for (const width of [390,320,360,640,641,768,1024,1366]) {
      await page.setViewportSize({width,height:width < 768 ? 844 : 900});
      const label = kind+' at '+width+'px';
      const bar = await header.evaluate(async el => {
        const row = el.firstElementChild;
        // Exclude the tenant's separately scrollable navigation strip.
        await Promise.allSettled(row.getAnimations({subtree:true}).filter(a=>a.effect.getTiming().iterations === 1).map(a=>a.finished));
        const controls = [...row.querySelectorAll('button, a, select, img')].filter(c=>c.getClientRects().length)
          .map(c=>({name:c.closest('.mushavo-language-control') ? 'Language' : c.getAttribute('aria-label') || c.tagName,
            ...c.getBoundingClientRect().toJSON()}));
        return {controls,overflow:el.scrollWidth-el.clientWidth,...el.getBoundingClientRect().toJSON()};
      });
      const maxHeight = width === 1024 && kind === 'IPM' ? 64 : width >= 1024 ? 112 :
        width === 768 && role === 'tenant' ? 110 : 80;
      if (kind==='IPM' && width===1024) t.diagnostic('UI10 IPM toolbar '+bar.height+'px');
      assert.ok(bar.height <= maxHeight,label+' header height '+bar.height);
      assert.ok(bar.left >= 0 && bar.right <= width+1 && bar.overflow <= 1,label+' header overflow');
      for (const [i,box] of bar.controls.entries()) {
        assert.ok(box.left >= bar.left-1 && box.right <= bar.right+1 && box.top >= bar.top-1 &&
          box.bottom <= bar.bottom+1,label+' outside header '+box.name);
        for (const other of bar.controls.slice(0,i)) {
          assert.ok(box.left >= other.right-1 || box.right <= other.left+1 || box.top >= other.bottom-1 ||
            box.bottom <= other.top+1,label+' overlap '+box.name+' / '+other.name);
        }
      }
      const menu = admin || width < (role === 'tenant' ? 768 : 1024);
      for (const name of ['Language',...(menu ? ['Open navigation'] : []),...(admin ? [] : ['Notifications'])]) {
        const found = bar.controls.filter(c=>c.name === name);
        assert.equal(found.length,1,label+' '+name);
        if (width <= 390 && name === 'Language') assert.ok(found[0].width <= 112,label+' language too wide');
        if (width <= 390 && name !== 'Language') assert.ok(found[0].width >= 44 && found[0].height >= 44,label+' '+name);
      }
      if (kind === 'IPM' && width === 1024) {
        // An IPM starts on Landlords. Open the dashboard before measuring its title.
        await shell.locator('#landlord-staff-sidebar').getByRole('button',{name:'Dashboard',exact:true}).click();
        const title = header.getByText('Dashboard',{exact:true});
        await title.waitFor();
        assert.ok(await title.evaluate(el => el.scrollWidth <= el.clientWidth + 1 &&
          el.getBoundingClientRect().height <= parseFloat(getComputedStyle(el).lineHeight) + 1),
          'IPM dashboard title fits on one line');
      }
      if (!menu) await shell.locator(role === 'tenant' ? 'header nav button' : '#landlord-staff-sidebar button').first().waitFor();
      if (width === 360) {
        for (const code of ['ms','zh','en']) {
          await language.selectOption(code);
          assert.equal(await page.locator('html').getAttribute('lang'),code === 'zh' ? 'zh-CN' : code);
        }
        if (kind === 'IPM') await header.locator('[data-identity]').getByText(owner.full_name).waitFor();
        await header.getByRole('button',{name:'Open navigation'}).click();
        const drawer = shell.locator('aside:visible');
        await drawer.locator('nav button').first().waitFor();
        await drawer.getByRole('button',{name:'Close navigation'}).click();
        await drawer.waitFor({state:'hidden'});
      }
    }
    if (kind === 'IPM') {
      const switcher = header.getByLabel('Active landlord');
      assert.equal(await switcher.inputValue(),owner.id);
      await switcher.selectOption(otherOwner.id);
      await page.setViewportSize({width:360,height:740});
      const active = header.locator('[data-identity]').getByText(otherOwner.full_name);
      await active.waitFor();
      await language.selectOption('ms');
      assert.equal(await active.getAttribute('title'),otherOwner.full_name);
    }
    if (kind !== 'paid landlord') return;
    await shell.getByRole('button',{name:'Finance',exact:true}).first().click();
    const fields = shell.locator('[data-finance-filters] :is(select, input)');
    await fields.first().waitFor();
    await shell.getByRole('heading',{name:'Finance',exact:true}).waitFor();
    await header.locator('[x-text="pageTitle"]').waitFor({state:'hidden'});
    for (const width of [1366,768,390]) {
      await page.setViewportSize({width,height:width === 390 ? 844 : 900});
      const sizes = await fields.evaluateAll(async nodes=>{
        await Promise.allSettled(nodes.flatMap(node=>node.getAnimations().map(a=>a.finished)));
        return nodes.map(node=>{
          const field = node.getBoundingClientRect();
          return {top:field.top,height:field.height,gap:field.top-node.closest('label').querySelector('span').getBoundingClientRect().bottom};
        });
      });
      assert.equal(sizes.length,4);
      assert.equal(sizes[1].top,sizes[2].top,'paired Finance dates at '+width);
      if (width === 768) {
        assert.equal(sizes[0].top,sizes[1].top,'property beside the date pair');
        assert.ok(sizes[3].top > sizes[0].top,'tablet search gets a full row');
      }
      const [min,max] = width < 1024 ? [44,48] : [36,40];
      for (const {height,gap} of sizes) {
        assert.ok(height >= min && height <= max,width+'px Finance field height '+height);
        assert.ok(gap >= 0 && gap <= 5,width+'px Finance label gap '+gap);
      }
    }
  });

  if (['paid landlord','personal staff','PMC leader'].includes(kind)) test('UI4 list layout for '+kind, async t => {
    const {page,shell,language} = await openAccount(t,true);
    const button = name => shell.getByRole('button',{name,exact:true});
    const widths = [320,360,390,768,1024,1366];
    const resize = width => page.setViewportSize({width,height:width < 768 ? 844 : 900});
    const empty = shell.getByText('No recent payments.',{exact:true});
    const sizes = {};
    if (kind === 'paid landlord') {
      await empty.waitFor();
      for (const width of widths) {
        await resize(width);
        sizes[width] = await empty.evaluate(el=>Math.round(el.closest('table').parentElement.getBoundingClientRect().height));
      }
      t.diagnostic('UI4 empty heights '+JSON.stringify(sizes));
      assert.ok(Object.values(sizes).every(size=>size>0 && size<=64));
    }
    await resize(1366);
    await shell.locator('#landlord-staff-sidebar').getByRole('button',{name:'Properties',exact:true}).click();
    if (kind === 'PMC leader') {
      const search = shell.locator('input[x-model\\.trim="propertyUnit.filters.search"]');
      await search.waitFor();
      const size = await search.evaluate(el=>Math.round(el.getBoundingClientRect().width));
      t.diagnostic('UI4 property search '+size);
      assert.ok(size>=240 && size<=576);
      await search.fill('Nobody');
      await shell.getByText('No properties yet.',{exact:true}).waitFor();
      await search.fill('Court');
      for (const width of widths) {
        await resize(width);
        assert.ok(await search.evaluate(el=>{
          const filters=el.closest('[data-list-filters]');
          return filters.scrollWidth<=filters.clientWidth+1 && filters.getBoundingClientRect().right<=innerWidth+1;
        }), 'Property filters at '+width);
      }
    }
    await button('Open Units').click();
    const row = shell.getByRole('row').filter({hasText:'Suite 21'});
    const table = shell.locator('table').filter({has:page.getByText('Suite 21',{exact:true})});
    await row.waitFor();
    await row.locator('td[data-actions]').waitFor();
    const measurements = {};
    for (const width of widths) {
      await resize(width);
      if (kind==='paid landlord' && width===768) {
        const vacant = table.getByRole('row').filter({has:page.getByText('Suite 3',{exact:true})});
        const vacantHeight = await vacant.evaluate(el=>el.getBoundingClientRect().height);
        const badgeHeight = await row.getByText('Occupied',{exact:true}).evaluate(el=>el.getBoundingClientRect().height);
        t.diagnostic('UI10 tablet vacant row '+vacantHeight+'px, occupied badge '+badgeHeight+'px');
        assert.ok(vacantHeight>0 && vacantHeight<=105,'Vacant unit actions fit on tablet');
        assert.ok(badgeHeight>0 && badgeHeight<=26,'Occupied fits on one line');
      }
      measurements[width] = await table.evaluate(el=>({
        overflow:el.parentElement.scrollWidth - el.parentElement.clientWidth,
        row:Math.round(el.tBodies[0].rows[0].getBoundingClientRect().height)
      }));
    }
    t.diagnostic('UI4 unit table '+kind+' '+JSON.stringify(measurements));
    for (const width of widths) {
      assert.ok(measurements[width].overflow<=1,'Unit list overflow at '+width);
    }
    const header = table.locator('thead th').first();
    const order = () => table.locator('tbody tr td:first-child').allTextContents();
    assert.equal(await table.locator('th[data-actions]').getAttribute('tabindex'),null);
    await header.press('Enter');
    assert.equal(await header.getAttribute('aria-sort'),'ascending');
    assert.deepEqual(await order(),['Suite 3','Suite 12','Suite 21']);
    await header.press('Space');
    assert.deepEqual(await order(),['Suite 21','Suite 12','Suite 3']);
    await resize(360);
    const sort = shell.locator('[data-list-sort]:visible');
    await sort.selectOption('0-asc');
    assert.deepEqual(await order(),['Suite 3','Suite 12','Suite 21']);
    const optionsFor = async column => {
      const index = await column.evaluate(el=>el.cellIndex);
      return sort.locator('option[value^="'+index+'-"]').count();
    };
    assert.equal(await optionsFor(table.locator('th[data-actions]')),0);
    const extra = row.locator('td[data-secondary]').first();
    assert.equal(await extra.isVisible(),false);
    await row.getByRole('button',{name:'Show details'}).click();
    assert.equal(await extra.isVisible(),true);
    const rent = row.locator('td[data-label="Rent"]');
    assert.equal(await rent.count(),1);
    const rentOptions = await optionsFor(rent);
    const menu = row.locator('[data-row-actions] summary');
    if (kind === 'personal staff') {
      assert.equal(await rent.isVisible(),false);
      assert.equal(rentOptions,0);
      assert.equal(await menu.isVisible(),false);
    } else if (kind === 'paid landlord') {
      assert.equal(await rent.isVisible(),true);
      assert.equal(rentOptions,2);
      await menu.click();
      const archive = row.getByRole('button',{name:'Archive',exact:true});
      await archive.waitFor();
      assert.ok(await archive.evaluate(el=>el.getBoundingClientRect().height>=44));
      await archive.press('Escape');
      assert.equal(await menu.evaluate(el=>el===document.activeElement && !el.parentElement.open),true);
      await menu.click();
      await extra.click();
      assert.equal(await archive.isVisible(),false);
    }
    for (const [code,heading] of [['ms','Bilik Tidur'],['zh','卧室'],['en','Bedrooms']]) {
      await language.selectOption(code);
      try {
        await row.locator('td[data-label="'+heading+'"]').waitFor();
      } catch (error) {
        t.diagnostic('Unit labels '+JSON.stringify(await table.evaluateAll(tables=>tables.map(el=>({
          language:document.documentElement.lang,
          headings:Array.from(el.tHead.rows[0].cells,c=>c.textContent.trim()),
          rows:Array.from(el.tBodies[0].rows,r=>[r.hasAttribute('data-expanded'),Array.from(r.cells,c=>c.dataset.label)])
        })))));
        throw error;
      }
      assert.ok(await table.evaluate(el=>el.parentElement.scrollWidth<=el.parentElement.clientWidth+1));
    }
    await row.getByRole('button',{name:'Hide details'}).click();
    assert.equal(await extra.isVisible(),false);
    assert.equal(await row.getByRole('button',{name:'View',exact:true}).isVisible(),true);
    if (kind === 'personal staff') {
      await row.getByRole('button',{name:'View',exact:true}).click();
      const panel = shell.locator('[data-unit-detail]');
      await panel.getByText('Tenant details are hidden by permission.',{exact:true}).waitFor();
      assert.doesNotMatch(await panel.innerText(),/850|Payment History|Assigned Staff/);
      assert.equal(await panel.getByRole('button',{name:/Edit Unit|Change Tenant|Log Payment|View Lease|Archive Unit/}).count(),0);
      assert.equal(await panel.locator('[data-unit-actions] summary:visible').count(),0);
      await button('Back to units').click();
      await row.locator('button:focus').waitFor();
    }
  });

  test('UI3 dashboard measurements for '+kind, async t => {
    const {page,shell,admin,calls,language} = await openAccount(t,true);
    const tenant = role === 'tenant';
    if (kind === 'IPM') {
      await page.setViewportSize({width:1366,height:900});
      await shell.locator('#landlord-staff-sidebar').getByRole('button',{name:'Dashboard',exact:true}).click();
    }
    if (admin) await shell.locator('#super-admin-dashboard [x-text="card.label"]').first().waitFor();
    else if (tenant) await shell.getByText('Outstanding Rent',{exact:true}).waitFor();
    else {
      const units = shell.locator('[x-text="dashboard.stats.units"]');
      await units.filter({hasText:kind === 'free landlord' ? /^1$/ : /^3$/}).waitFor();
      if (role === 'landlord') await shell.locator('[data-listing-count=draft]').filter({hasText:'1'}).waitFor();
      else {
        assert.equal(await shell.locator('#owner-listings-summary').count(),0);
        assert.ok(!calls.some(c=>c.path.endsWith('/get_manageable_listing_units')));
      }
    }
    const summary = shell.locator(admin ? '[data-admin-summary]' : tenant ? '[data-rent-summary]' : '[data-portfolio-summary]');
    await summary.waitFor();
    if (!admin && !tenant) {
      const metrics = await summary.locator('dd[x-text^="dashboard.stats."]').allTextContents();
      const free = kind === 'free landlord';
      assert.deepEqual(metrics,['1',free?'1':'3',free?'0':'2','1',role==='landlord'?'0':'—','1','1','1']);
      if (role !== 'landlord') assert.ok(!calls.some(call=>call.path.endsWith('/payment_submissions')));
    }
    const measured = {};
    for (const width of [320,360,390,768,1024,1366]) {
      await page.setViewportSize({width,height:width<768 ? 844 : 900});
      const height = await shell.evaluate((root,mode)=>{
        let first,last;
        if (mode === 'admin') {
          first = last = root.querySelector('#super-admin-dashboard [x-text="card.label"]').parentElement.parentElement;
        } else if (mode === 'tenant') {
          first = root.querySelector('[x-text="tenantBalanceLabel()"]').closest('section');
          last = first.nextElementSibling;
        } else {
          first = root.querySelector('[x-text="dashboard.stats.units"]').parentElement.parentElement;
          last = root.querySelector('[x-text="dashboard.stats.maintenanceResolved"]').closest('section');
        }
        return Math.round(last.getBoundingClientRect().bottom - first.getBoundingClientRect().top);
      }, admin?'admin':tenant?'tenant':'app');
      const phone = width < 704;
      const max = admin ? (phone ? 266 : width === 768 ? 180 : 164)
        : tenant ? (phone ? 320 : 200) : role === 'landlord' ? (phone ? 385 : 245) : (phone ? 270 : 180);
      assert.ok(height>0 && height <= max,kind+' summary at '+width+'px measured '+height+'px');
      assert.ok(await summary.evaluate(el=>el.scrollWidth <= el.clientWidth+1 && el.getBoundingClientRect().right <= innerWidth+1),
        kind+' dashboard width at '+width);
      if (tenant && width>=360) {
        const rent = await summary.locator(':scope > div').evaluateAll(rows=>rows.map(row=>row.getBoundingClientRect().top));
        assert.equal(rent.length,2);
        assert.equal(rent[0],rent[1],'The rent amounts share a row');
        const sizes = await shell.locator('[data-tenant-actions] button').evaluateAll(nodes=>nodes.map(node=>node.getBoundingClientRect().height));
        assert.ok(sizes.length===2 && sizes.every(size=>size>=44));
      }
      measured[width] = height;
    }
    t.diagnostic('Dashboard heights '+kind+' '+JSON.stringify(measured));
    await page.setViewportSize({width:360,height:780});
    for (const code of ['ms','zh','en']) {
      await language.selectOption(code);
      assert.ok(await summary.evaluate(el=>el.scrollWidth<=el.clientWidth+1),kind+' '+code+' fits on phones');
    }
    if (admin) {
      const notes = summary.locator('[data-open-notes]');
      await notes.getByText('Open Notes',{exact:true}).waitFor();
      assert.ok(await notes.evaluate(el=>el.getBoundingClientRect().height>=44));
      await notes.click();
      await shell.locator('#super-admin-notes').getByRole('heading',{name:'Notes',exact:true}).waitFor();
      await shell.locator('#super-admin-notes').getByRole('button',{name:'Add Note',exact:true}).click();
      const edit = shell.locator('[data-note-editor]');
      const assignment = edit.locator('select[x-model="admin.noteForm.assignedTo"]');
      await edit.waitFor();
      assert.equal(await assignment.isVisible(),false);
      assert.equal(await assignment.isDisabled(),true);
      await edit.locator('select[x-model="admin.noteForm.visibility"]').selectOption('assigned');
      await assignment.waitFor();
      assert.equal(await assignment.isEnabled(),true);
      assert.ok(await edit.evaluate(el=>el.scrollWidth<=el.clientWidth+1));
    }
  });
}

test('UI6 property, units and lease details fit from phone to desktop', async t => {
  const property = {id:randomUUID(),landlord_id:user.id,name:'Willow Park',address:'14 East Road',
    city:'Penang',country_id:country.id};
  const units = ['occupied','vacant'].map((status,i)=>({id:randomUUID(),property_id:property.id,
    properties:property,unit_number:['A12','B13'][i],status,bedrooms:2,bathrooms:1,monthly_rent:875}));
  const tenant = {id:randomUUID(),profile_id:randomUUID(),landlord_id:user.id,invite_accepted:true,full_name:'Fixture Resident'};
  const lease = {id:randomUUID(),landlord_id:user.id,unit_id:units[0].id,tenant_id:tenant.id,
    tenants:tenant,units:units[0],status:'active',monthly_rent:825,deposit_amount:400,start_date:'2025-01-02',end_date:'2099-12-31'};
  const {page,visit,calls} = await journey(t,{session:session(),touch:true,respond(call) {
    if (call.path.endsWith('/unit_assigned_staff')) return healthy([]);
    if (call.method==='GET') {
      if (call.path==='/rest/v1/properties') return healthy([property]);
      if (call.path==='/rest/v1/units') return healthy(units);
      if (call.path==='/rest/v1/tenants') return healthy([tenant]);
      if (call.path==='/rest/v1/leases') return healthy([lease]);
      if (call.path==='/rest/v1/landlord_subscriptions') return healthy([{status:'active',subscription_plan:'growth',expires_at:'2099-01-01'}]);
    }
    return accountReads(call,'landlord');
  }});
  const widths = [320,360,390,768,1024,1366];
  const resize = width => page.setViewportSize({width,height:width<768 ? 844 : 900});
  const button = name => page.getByRole('button',{name,exact:true});
  const view = number => page.getByRole('row').filter({hasText:number}).getByRole('button',{name:'View',exact:true});
  await resize(1366);
  await visit('client.html');
  await button('Properties').first().click();
  const card = page.locator('[data-property-card]');
  await card.waitFor();
  await page.evaluate(()=>document.fonts.ready);
  await card.getByText(/Penang.*Malaysia/).waitFor();
  const sizes = {};
  for (const width of widths) {
    await resize(width);
    sizes[width] = [await card.evaluate(el=>Math.round(el.getBoundingClientRect().height))];
    assert.ok(await card.evaluate(el=>el.scrollWidth<=el.clientWidth+1),'Property card at '+width);
  }
  await button('Open Units').click();
  await view('A12').click();
  const panel = page.locator('[data-unit-detail]');
  await panel.getByText(tenant.full_name,{exact:true}).waitFor();
  await panel.locator('[x-show="propertyUnit.detailLoading"]').waitFor({state:'hidden'});
  const list = page.locator('[data-unit-list]');
  assert.equal(await button('Close Units').getAttribute('aria-expanded'),'true');
  assert.equal(await list.getByRole('table',{name:/Willow Park/}).count(),1);
  assert.doesNotMatch(await list.locator('tbody').innerText(),/Willow Park/);
  await panel.getByRole('heading',{name:/Unit A12/}).and(page.locator(':focus')).waitFor();
  const detail = await panel.innerText();
  for (const value of ['Occupied','875','825','Balance unavailable','2025','2099']) assert.ok(detail.includes(value),value);
  for (const name of ['Edit Unit','Log Payment','Change Tenant','View Lease',
    'Move-in Inspection','Routine Inspection','Move-out Inspection']) {
    assert.equal(await panel.getByRole('button',{name,exact:true}).count(),1,name);
  }
  // Measure the closed card, open list, detail header, summary and full panel independently.
  const overflows = [];
  for (const width of widths) {
    await resize(width);
    const result = await page.locator('[data-property-expanded]').evaluate(el=>{
      const height = selector => Math.round(el.querySelector(selector).getBoundingClientRect().height);
      const bad = [...el.querySelectorAll('[data-unit-list], [data-unit-detail], [data-unit-summary], button, summary')]
        .filter(node=>node.getClientRects().length).filter(node=>{
          const r = node.getBoundingClientRect();
          return r.left < -1 || r.right > innerWidth+1 || node.scrollWidth > node.clientWidth+1;
        });
      return {overflow:bad.map(node=>[node.tagName,node.textContent.trim().slice(0,30),
        node.closest('details')?.open,node.getBoundingClientRect().left,node.getBoundingClientRect().right,
        node.clientWidth,node.scrollWidth]),
        heights:['[data-unit-list]','[data-unit-header]','[data-unit-summary]','[data-unit-detail]'].map(height)};
    });
    sizes[width].push(...result.heights);
    if (result.overflow.length) overflows.push([width,...result.overflow]);
  }
  t.diagnostic('UI6 heights '+JSON.stringify(sizes));
  for (const [width,heights] of Object.entries(sizes)) {
    assert.ok(heights.every(h=>h>0),'Missing property or unit section at '+width);
    assert.ok(heights[2]<=(width<768 ? 300 : 180),'Unit actions take too much space at '+width);
  }
  await resize(320);
  const language = page.locator('#landlord-staff-shell header .mushavo-language-control select');
  for (const [code,label] of [['ms','Kembali ke unit'],['zh','返回单位列表'],['en','Back to units']]) {
    await language.selectOption(code);
    await panel.getByRole('button',{name:label,exact:true}).waitFor();
    assert.ok(await panel.evaluate(el=>el.scrollWidth<=el.clientWidth+1),'Unit detail in '+code);
  }
  // Measure the actual open menus too, including the vacant row with just one option.
  const menus = page.locator('[data-property-expanded] details[data-row-actions] summary');
  assert.equal(await menus.count(),3);
  for (const menu of await menus.all()) {
    await menu.tap();
    const visible = menu.locator('..').locator('button:visible');
    await visible.first().waitFor();
    for (const action of await visible.all()) {
      const rect = await action.boundingBox();
      assert.ok(rect.height>=44 && rect.x>=0 && rect.x+rect.width<=321,JSON.stringify(rect));
    }
    await visible.first().press('Escape');
    assert.ok(await menu.evaluate(el=>!el.parentElement.open && document.activeElement===el));
  }
  const more = panel.locator('[data-unit-actions] summary');
  await more.tap();
  const archive = panel.getByRole('button',{name:'Archive Unit'});
  await archive.waitFor();
  assert.ok(await panel.getByRole('button',{name:'Mark Vacant'}).isVisible());
  assert.ok(await archive.evaluate(el=>el.getBoundingClientRect().height>=44 && el.getBoundingClientRect().right<=innerWidth+1));
  await archive.press('Escape');
  assert.ok(await more.evaluate(el=>el===document.activeElement && !el.parentElement.open));
  await button('Edit Unit').tap();
  const draft = panel.getByLabel('Unit number',{exact:true});
  await draft.fill('A12 unsaved');
  await button('Back to units').tap();
  await view('A12').and(page.locator(':focus')).waitFor();
  assert.equal(await draft.inputValue(),'A12 unsaved');
  await view('B13').tap();
  await panel.getByText('No active lease for this unit.',{exact:true}).waitFor();
  await panel.getByRole('heading',{name:'Unit B13',exact:true}).waitFor();
  await panel.locator('[x-show="propertyUnit.detailLoading"]').waitFor({state:'hidden'});
  assert.ok(await panel.getByRole('button',{name:'Assign Tenant'}).isVisible());
  const occupiedActions = panel.getByRole('button',{name:/^(Change Tenant|View Lease|Move-in Inspection|Routine Inspection|Move-out Inspection)$/});
  assert.deepEqual(await occupiedActions.allTextContents(),[]);
  assert.equal(await panel.locator('[data-inspection-toolbar] button').count(),0);
  assert.doesNotMatch(await panel.innerText(),/Fixture Resident|825|A12 unsaved/);
  await view('A12').tap();
  await panel.getByText(tenant.full_name,{exact:true}).waitFor();
  await panel.getByRole('button',{name:'Change Tenant',exact:true}).waitFor();
  assert.equal(await occupiedActions.count(),5);
  assert.equal(await panel.getByRole('button',{name:'Assign Tenant',exact:true}).count(),0);
  await button('Close Units').tap();
  await list.waitFor({state:'detached'});
  assert.equal(await button('Open Units').getAttribute('aria-expanded'),'false');
  assert.deepEqual(overflows,[],'Unit layout should fit at every width');
  assert.equal(calls.some(c=>!['GET','HEAD'].includes(c.method) && /\/(units|leases|properties)$/.test(c.path)),false);
});

test('AI1 Super Admin verifies a connection, saves limits and keeps the old key after a failed replacement', async t => {
  const ok = randomUUID(), bad = randomUUID();
  const rejected = 'Could not verify this key and model. Saved settings are unchanged.';
  const initial = {
    providers: [{id:'openai',name:'OpenAI',models:['gpt-5.4-mini','second-model']},
                {id:'google',name:'Google Gemini',models:['alternative-model']}],
    version:1,provider:'openai',model:'gpt-5.4-mini',enabled:false,configured:false,
    freeLimit:1,paidLimit:5,managerLimit:5,budgetUsd:0,usedUsd:0.025,requests:3,failures:1,
    history:[{time:new Date().toISOString(),action:'Test',provider:'openai',model:'gpt-5.4-mini',result:'Success'}]
  };
  let state = initial;
  const bodies = [];
  const {page,visit,calls} = await journey(t,{session:session(),respond(call){
    if (call.path !== '/functions/v1/lease-drafting') return accountReads(call,'super_admin');
    const {action,key,version,...changes} = call.body;
    bodies.push(call.body);
    if (action === 'admin' || action === 'test') return healthy(state);
    if (key === bad) return healthy({error:rejected});
    if (version !== state.version) return healthy({error:'Stale settings'});
    if (action === 'save') state = {...state,...changes,configured:key === ok || state.configured,version:version+1};
    else if (action === 'remove') state = {...state,configured:false,enabled:false,version:version+1};
    else return;
    return healthy(state);
  }});
  await visit('client.html');
  await page.getByRole('button',{name:'Open navigation'}).click();
  await page.getByRole('button',{name:'AI Lease Drafting',exact:true}).first().click();
  const panel = page.locator('#super-admin-ai-leases');
  const click = name => panel.getByRole('button',{name,exact:true}).click();
  const confirm = name => page.getByRole('dialog').getByRole('button',{name,exact:true}).click();
  const toggle = panel.getByRole('switch');
  const key = panel.locator('[data-ai-key]');
  const ready = message => panel.getByText(message,{exact:true}).waitFor();
  await ready('No key configured');
  assert.equal(await toggle.getAttribute('aria-checked'),'false');
  assert.equal(await toggle.isDisabled(),true);
  assert.equal(await key.getAttribute('type'),'password');
  assert.equal(await key.getAttribute('x-model'),null);
  await ready('0.0250');
  await ready('Success');
  await measureLedger(t,page,panel,'AI Lease Drafting','AI1');
  await key.fill(ok);
  await click('Test connection');
  await ready('Connection verified. Re-enter the key to save it.');
  assert.equal(await key.inputValue(),'');
  assert.equal(bodies.at(-1).key,ok);
  assert.equal(bodies.at(-1).action,'test');
  assert.equal(state.configured,false);
  await panel.getByLabel('Free landlords').fill('0');
  await panel.getByLabel('Paid landlords').fill('4');
  await panel.getByLabel('IPMs and PMC leaders').fill('9');
  const budget = panel.getByLabel('Platform monthly budget');
  await budget.fill('8.75');
  await panel.locator('select').last().selectOption('second-model');
  await key.fill(ok);
  await click('Test and save');
  await ready('AI settings saved.');
  assert.deepEqual(bodies.at(-1),{action:'save',key:ok,version:1,enabled:false,provider:'openai',
    model:'second-model',freeLimit:0,paidLimit:4,managerLimit:9,budgetUsd:8.75});
  assert.equal(await key.inputValue(),'');
  await toggle.click();
  await confirm('Enable drafting');
  await ready('AI drafting is on.');
  assert.equal(bodies.at(-1).key,'');
  assert.equal(await toggle.getAttribute('aria-checked'),'true');
  const original = state;
  await panel.locator('select').first().selectOption('google');
  await click('Test and save');
  await ready('Enter a key for the selected provider.');
  await key.fill(bad);
  await click('Test and save');
  await ready(rejected);
  assert.equal(bodies.at(-1).model,'alternative-model');
  assert.equal(await key.inputValue(),'');
  assert.ok(state === original);
  assert.equal(await toggle.getAttribute('aria-checked'),'true');
  assert.ok((await panel.innerText()).includes('second-model'));
  const visible = await page.evaluate(()=>JSON.stringify([localStorage,sessionStorage,document.body.innerText]));
  assert.ok(!visible.includes(ok) && !visible.includes(bad));
  // A pending replacement or invalid draft budget cannot interfere with switching off.
  await budget.fill('');
  await toggle.click();
  await ready('AI drafting is off.');
  assert.equal(state.configured,true);
  assert.equal(state.model,'second-model');
  assert.equal(state.budgetUsd,8.75);
  assert.equal(bodies.at(-1).key,'');
  assert.equal(await panel.locator('select').last().inputValue(),'second-model');
  await toggle.click();
  await confirm('Enable drafting');
  await ready('AI drafting is on.');
  await click('Remove key');
  await confirm('Remove key');
  await ready('Key removed. AI drafting is off.');
  assert.equal(await toggle.isDisabled(),true);
  assert.equal(state.configured,false);
  assert.equal(state.enabled,false);
  assert.ok(calls.some(c=>c.path.endsWith('/has_recent_sign_in')));
});

test('AI1.1 OpenRouter discovery, free model order, quota and fictional test stay in Super Admin', async t => {
  const credential = randomUUID();
  const models = ['north/long-model-name-for-narrow-displays:free','east/edit:free','west/write:free','south/draft:free'];
  const routerModels = models.map((id,n)=>({id,name:['Coastal','Mountain','Inland','River'][n]}));
  const quota = {limit:50,remaining:12,used:38};
  let settings = {
    providers:[{id:'openrouter',name:'OpenRouter',models},{id:'openai',name:'OpenAI',models:['paid-model']}],
    version:1,provider:'openrouter',model:'',backups:[],routerModels,quota:null,enabled:false,configured:false,
    freeLimit:1,paidLimit:5,managerLimit:5,budgetUsd:0,usedUsd:0,requests:0,failures:0,history:[]
  };
  const bodies = [];
  const {page,visit} = await journey(t,{session:session(),respond(call){
    if (call.path !== '/functions/v1/lease-drafting') return accountReads(call,'super_admin');
    const {action,key,version,...changes} = call.body;
    bodies.push(call.body);
    if (action === 'admin') return healthy(settings);
    if (action === 'refresh') return healthy({routerModels,quota});
    if (action === 'sample') return healthy({sample:'Fictional <b>clause</b>',quota:{...quota,remaining:11,used:39}});
    if (action === 'save' && version === settings.version) {
      settings = {...settings,...changes,configured:settings.configured || key === credential,version:version+1,quota};
      return healthy(settings);
    }
  }});
  await visit('client.html');
  await page.getByRole('button',{name:'Open navigation'}).click();
  await page.getByRole('button',{name:'AI Lease Drafting',exact:true}).first().click();
  const panel = page.locator('#super-admin-ai-leases');
  const ready = message => panel.getByText(message,{exact:true}).waitFor();
  const click = name => panel.getByRole('button',{name,exact:true}).click();
  const confirm = name => page.getByRole('dialog').getByRole('button',{name,exact:true}).click();
  const key = panel.locator('[data-ai-key]');
  const primary = panel.locator('[data-ai-primary]');
  const backups = panel.locator('[data-ai-backups] select');
  const search = panel.getByRole('searchbox');
  const toggle = panel.getByRole('switch');
  await ready('Free models only');
  assert.ok(await toggle.isDisabled());
  assert.ok(await panel.getByLabel('Platform monthly budget').isDisabled());
  assert.deepEqual(bodies,[{action:'admin'}]);
  await search.fill('coasT');
  await primary.locator('option[value="east/edit:free"]').waitFor({state:'detached'});
  await primary.selectOption(models[0]);
  await panel.locator('[data-ai-backups] summary').click();
  await search.fill('east/');
  await backups.nth(0).selectOption(models[1]);
  await backups.nth(1).selectOption(models[2]);
  await backups.nth(2).selectOption(models[3]);
  assert.equal(await backups.count(),3);
  assert.equal(await backups.nth(2).locator('option[value="east/edit:free"]').count(),0);
  await key.fill(credential);
  await click('Refresh models');
  await ready('12 / 50');
  assert.deepEqual(bodies.at(-1),{action:'refresh',provider:'openrouter',key:credential});
  assert.equal(await key.inputValue(),'');
  assert.equal(await primary.inputValue(),models[0]);
  await key.fill(credential);
  await click('Test model');
  assert.equal(bodies.some(b=>b.action==='sample'),false);
  await confirm('Test model');
  await ready('11 / 50');
  assert.deepEqual(bodies.at(-1),{action:'sample',provider:'openrouter',key:credential,model:models[0]});
  assert.equal(await panel.locator('[data-ai-sample]').innerText(),'Fictional <b>clause</b>');
  assert.equal(await panel.locator('[data-ai-sample] b').count(),0);
  assert.equal(await key.inputValue(),'');
  assert.equal(settings.configured,false);
  await measureLedger(t,page,panel,'OpenRouter controls','AI1.1');
  await key.fill(credential);
  await click('Test and save');
  await ready('AI settings saved.');
  assert.deepEqual(bodies.at(-1),{action:'save',provider:'openrouter',model:models[0],backups:models.slice(1),
    enabled:false,key:credential,version:1,budgetUsd:0,freeLimit:1,paidLimit:5,managerLimit:5});
  assert.equal(await key.inputValue(),'');
  await toggle.click();
  await confirm('Enable drafting');
  await ready('AI drafting is on.');
  assert.equal(settings.budgetUsd,0);
  assert.equal(settings.enabled,true);
  assert.equal(bodies.at(-1).key,'');
  await key.fill(credential);
  await panel.locator('select').first().selectOption('openai');
  assert.equal(await key.inputValue(),'');
  await toggle.click();
  await ready('AI drafting is off.');
  assert.equal(settings.enabled,false);
  assert.equal(settings.provider,'openrouter');
  assert.equal(await primary.inputValue(),models[0]);
  assert.deepEqual(settings.backups,models.slice(1));
  assert.equal(await page.evaluate(value=>JSON.stringify([localStorage,sessionStorage,document.body.innerText]).includes(value),credential),false);
});

test('AI1 admin staff cannot restore the Super Admin drafting screen or fetch its settings', async t => {
  const {page,visit,calls} = await journey(t,{session:session(),respond(call){
    if (call.path === '/rest/v1/admin_staff_country_assignments') return healthy([{country_id:country.id,staff_profile_id:user.id}]);
    if (call.path === '/rest/v1/profiles' && call.url.searchParams.has('id')) return accountReads(call,'admin_staff');
    return accountReads(call,'super_admin');
  }});
  const route = 'mushavo_current_page_' + user.id;
  await page.addInitScript(key=>sessionStorage.setItem(key,'admin-ai-leases'),route);
  await visit('client.html');
  await page.locator('#super-admin-dashboard').waitFor();
  await page.getByRole('button',{name:'Open navigation'}).click();
  await page.locator('nav:visible').getByRole('button',{name:'Landlords',exact:true}).waitFor();
  assert.equal(await page.getByRole('button',{name:'AI Lease Drafting',exact:true}).count(),0);
  assert.equal(await page.locator('#super-admin-ai-leases').count(),0);
  assert.ok(!calls.some(call=>call.path === '/functions/v1/lease-drafting'));
});

test('AI1 requires explicit review, sends only selections and discards late lease responses', async t => {
  const first = {
    id:randomUUID(),landlord_id:user.id,status:'active',monthly_rent:1400,deposit_amount:800,currency_code:'USD',
    start_date:'2026-01-01',end_date:'2027-01-01',tenant_id:randomUUID(),unit_id:randomUUID(),
    tenants:{full_name:'Synthetic Tenant'},units:{unit_number:'2A',property_id:randomUUID(),
      properties:{name:'Synthetic Residence',address:'Secret Road',city:'Fixture City'}}
  };
  const second = {...first,id:randomUUID(),tenant_id:randomUUID(),unit_id:randomUUID(),tenants:{full_name:'Second Tenant'}};
  const path = '/functions/v1/lease-drafting';
  const preview = {provider:'OpenAI',model:'gpt-4.1-mini',country:'Malaysia',version:1,token:'opaque',
    canSeeTenant:true,canSeeFinance:true,currency:'USD'};
  let enabled = false;
  const {page,visit,calls} = await journey(t,{session:session(),respond(call) {
    if (call.path === path) {
      if (!enabled) return healthy({error:'AI drafting is unavailable. You can still use the worksheet.'});
      return healthy(call.body.action === 'preview' ? preview : {draft:'Fixture clause <strong>plain text</strong>'});
    }
    if (call.path === '/rest/v1/leases') return healthy([first,second]);
    return accountReads(call,'landlord');
  }});
  const requests = () => calls.filter(c=>c.path===path).map(c=>c.body);
  await page.setViewportSize({width:1366,height:900});
  await visit('client.html');
  await page.getByRole('button',{name:'Leases',exact:true}).first().click();
  await page.getByRole('button',{name:/Prepare lease details/i}).click();
  const worksheet = page.getByRole('textbox',{name:/editable lease worksheet/i});
  const select = page.locator('[x-model="aiLease.form.leaseId"]');
  const section = page.locator('[data-lease-ai]');
  const button = name => section.getByRole('button',{name,exact:true});
  const review = button('Review AI request');
  const confirm = button('Confirm and generate');
  const draft = section.locator('textarea');
  await worksheet.fill('Local worksheet edit');
  await page.locator('[x-model="aiLease.form.pets"]').selectOption('allowed');
  await page.locator('[x-model="aiLease.form.includeInspection"]').check();
  await page.locator('[x-model="aiLease.form.utilities"]').fill('Private agreement');
  assert.deepEqual(requests(),[]);
  await review.click();
  await section.getByRole('alert').waitFor();
  assert.equal(await confirm.isVisible(),false);
  assert.equal(await worksheet.inputValue(),'Local worksheet edit');
  enabled = true;
  await review.click();
  await confirm.waitFor();
  assert.match(await section.innerText(),/Malaysia/);
  assert.match(await section.innerText(),/Move-in condition report/);
  await measureLedger(t,page,section,'Lease request','AI1');
  await button('Cancel').click();
  assert.deepEqual(requests(),Array(2).fill({action:'preview',leaseId:first.id}));
  await review.click();
  await confirm.click();
  await draft.waitFor();
  const request = requests().at(-1);
  assert.match(request.requestId,/^[a-f0-9-]{36}$/i);
  assert.deepEqual(request,{action:'generate',leaseId:first.id,token:'opaque',version:1,requestId:request.requestId,
    terms:{agreementType:'',pets:'allowed',smoking:'',furnishing:'',parking:'',includeInspection:true,
      includeDepositDeductions:false,includeAccessNotice:false,includeSubletting:false,includeNoiseRules:false}});
  const text = await draft.inputValue();
  assert.match(text,/Synthetic Tenant/);
  assert.match(text,/Private agreement/);
  assert.match(text,/Fixture clause <strong>plain text<\/strong>/);
  assert.equal(await section.locator('strong').count(),0);
  await measureLedger(t,page,section,'Editable draft','AI1');
  await draft.fill('Only this AI draft edit');
  const downloading = page.waitForEvent('download');
  await button('Download draft').click();
  const file = await downloading;
  assert.equal(file.suggestedFilename(),'mushavo-lease-draft.txt');
  assert.equal(fs.readFileSync(await file.path(),'utf8'),'Only this AI draft edit');
  assert.equal(await worksheet.inputValue(),'Local worksheet edit');
  await review.click();
  await confirm.waitFor();
  let release;
  const gate = new Promise(resolve=>{release=resolve;});
  await page.route(api.origin + path, async route=>{
    if (route.request().method()==='POST') await gate;
    return route.fallback();
  });
  const sending = page.waitForRequest(r=>r.method()==='POST' && r.url()===api.origin + path);
  const finished = page.waitForResponse(r=>r.request().method()==='POST' && r.url()===api.origin + path);
  await confirm.click();
  await sending;
  await select.selectOption(second.id);
  await draft.waitFor({state:'detached'});
  release();
  await (await finished).finished();
  await page.evaluate(()=>new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve))));
  assert.equal(await draft.count(),0);
  assert.equal(await confirm.isVisible(),false);
  assert.equal(await worksheet.inputValue(),'');
  assert.equal(await page.evaluate(()=>JSON.stringify([localStorage,sessionStorage]).includes('Fixture clause')),false);
});
