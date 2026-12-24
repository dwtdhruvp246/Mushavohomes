// No network, external modules, or live listing/tenant data.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const test = require('node:test');
const html = fs.readFileSync(path.join(__dirname, '..', 'available-units.html'), 'utf8');
const script = [...html.matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/gi)].map(m=>m[1]).find(s=>s.includes('function listingCard('));
new vm.Script(script); // also check the event wiring parses
const declarations = script.slice(0, script.indexOf("    el('filters').addEventListener"));
function fixture() {
  const nodes=new Map(), calls=[];
  const el=id=>{
    if(!nodes.has(id)) nodes.set(id,{value:'',classList:{add(){},remove(){}},replaceChildren(...cards){this.cards=cards;}});
    return nodes.get(id);
  };
  const fixtures={currency:async()=>({data:{currency_code:'MYR'}}), rows:async()=>({data:[]})};
  const client={
    from(table){ assert.equal(table,'countries'); return {
      select(fields){assert.equal(fields,'currency_code');return this;},
      eq(key,id){assert.equal(key,'id');this.id=id;return this;},
      is(key,v){assert.equal(key,'archived_at');assert.equal(v,null);return this;},
      maybeSingle(){calls.push(['currency',this.id]);return fixtures.currency(this.id);}
    }; },
    rpc(fn,params){
      assert.equal(fn,'get_public_unit_listings');
      const filters = {};
      calls.push(['listings',params,filters]);
      return {
        select(fields){ filters.select=fields; return this; },
        eq(field,value){ filters[field]=value; return this; },
        not(field,op,value){ assert.deepEqual([field,op,value],['monthly_rent','is',null]); filters.rent=true; return this; },
        order(field){ assert.equal(field,'currency_code'); filters.ordered=true; return this; },
        limit(size){ filters.limit=size; return this; },
        gt(field,value){ assert.equal(field,'currency_code'); filters.after=value; return this; },
        then(resolve,reject){ return fixtures.rows(params,filters).then(resolve,reject); }
      };
    }
  };
  const document={
    getElementById:el,
    createElement(tag){
      if (tag === 'p') return {};
      assert.equal(tag,'template');
      const button = {
        dataset:{lead:''},
        removeAttribute(name){assert.equal(name,'data-lead');delete this.dataset.lead;},
        after(note){this.note=note;}
      };
      const field={dataset:{field:'rent'}}, card={field,button,querySelectorAll(){return [field];},
        querySelector(selector){assert.equal(selector,'button');return button;}};
      return {content:{firstElementChild:card}};
    }
  };
  const Option = class { constructor(text,value) { Object.assign(this,{text,value}); } };
  const page=vm.runInNewContext(declarations + '\n({loadListings, listingRent, handleCountryChange, syncRentRange})',{document,Option,window:{supabase:{createClient:()=>client}}});
  return {...page, calls, el, fixtures};
}
const row=(country,id='a',show=true)=>({country_id:country,id,show_rent:show,monthly_rent:1000.25,photo_paths:[],photo_urls:[]});
test('only the selected eligible country is used; archived countries excluded and hidden rent remains hidden',async()=>{
  const {loadListings,el,calls,fixtures}=fixture();
  await loadListings(); assert.equal(calls.length,0);
  el('countryFilter').value='MY'; el('areaFilter').value='Nilai'; el('minRentFilter').value='100';
  fixtures.rows=async()=>({data:[row('MY'),row('MY','b',false),row('ZW','wrong-country')]});
  await loadListings();
  assert.equal(calls[0][1].p_area,'Nilai');assert.equal(calls[0][1].p_min_rent,null,'ignore rent ranges without a currency');assert.equal(calls[0][1].p_country_id,'MY');
  assert.deepEqual(calls[1],['currency','MY']);
  const cards=el('listings').cards;
  assert.equal(cards.length,2);assert.match(cards[0].field.textContent,/MYR/);assert.equal(cards[1].field.textContent,'On request');
});
test('unknown currency preserves the amount, without guessing USD; actual configured codes render',async()=>{
  const {listingRent,loadListings,el,fixtures}=fixture();
  for(const code of [null,undefined,'','?', 'XXX']) assert.match(listingRent(100,code),/currency not specified/);
  for(const code of ['USD','MYR','CAD']) assert.match(listingRent('1500.00',code.toLowerCase()),new RegExp(code));
  assert.equal(listingRent(null,'USD'),'Rent on request');
  assert.match(listingRent(0,'MYR'),/MYR/);
  el('countryFilter').value='ZW';fixtures.rows=async()=>({data:[row('ZW')]});
  for(const response of [()=>({data:null}), ()=>({error:{message:'unavailable'}}), ()=>{throw Error('network');}]){
    fixtures.currency=response;await loadListings();
    assert.match(el('listings').cards[0].field.textContent,/currency not specified/);
  }
});
test('a delayed country lookup cannot relabel another country’s results',async()=>{
  const {loadListings,el,fixtures}=fixture();
  let resolveOld;
  const late=new Promise(resolve=>{resolveOld=resolve;});
  fixtures.currency=id=>id==='ZW'?late:Promise.resolve({data:{currency_code:'MYR'}});
  fixtures.rows=async params=>({data:[row(params.p_country_id)]});
  el('countryFilter').value='ZW'; const oldSearch=loadListings();
  el('countryFilter').value='MY'; await loadListings();
  resolveOld({data:{currency_code:'USD'}});await oldSearch;
  assert.match(el('listings').cards[0].field.textContent,/MYR/);
});

test('the recorded unit currency takes priority over listing country and follows each offer',async()=>{
  const {loadListings,el,fixtures}=fixture();
  el('countryFilter').value='MY';
  fixtures.rows=async()=>({data:[{...row('MY'),currency_code:'ZAR',enquiries_enabled:true},
    {...row('MY','b'),currency_code:'BWP',enquiries_enabled:false}]});
  await loadListings();
  const cards=el('listings').cards;
  assert.match(cards[0].field.textContent,/ZAR/);
  assert.match(cards[1].field.textContent,/BWP/);
  assert.equal(cards[0].button.dataset.lead,'a');
  assert.equal(cards[1].button.disabled,true);
  assert.equal(cards[1].button.dataset.lead,undefined);
  assert.match(cards[1].button.note.textContent,/temporarily unavailable/);
});

test('mixed-currency rents require one currency for a range and a new market clears that range', async () => {
  const {handleCountryChange,loadListings,syncRentRange,el,calls,fixtures} = fixture();
  const country = el('countryFilter');
  const currency = el('rentCurrencyFilter');
  const min = el('minRentFilter');
  const max = el('maxRentFilter');
  country.value = 'MY';
  fixtures.rows = async () => ({data:[
    {...row('MY'),currency_code:'ZAR'},
    {...row('MY','b'),currency_code:'USD'},
    {...row('MY','c'),currency_code:'XXX'},
    {...row('MY','d',false),currency_code:'CAD'},
    {...row('ZW','e'),currency_code:'EUR'}
  ]});
  await handleCountryChange();
  assert.deepEqual(currency.cards.map(option => option.value),['','USD','ZAR']);
  assert.equal(currency.value,'');
  assert.equal(min.disabled,true);
  assert.equal(max.disabled,true);
  assert.equal(el('listings').cards.length,4);
  currency.value = 'ZAR';
  syncRentRange();
  assert.equal(min.disabled,false);
  min.value = '100';
  max.value = '2000.25';
  await loadListings();
  const params = calls.at(-2)[1];
  assert.equal(params.p_min_rent,100);
  assert.equal(params.p_max_rent,2000.25);
  assert.equal(el('listings').cards.length,1);
  assert.match(el('listings').cards[0].field.textContent,/ZAR/);
  currency.value = 'USD';
  syncRentRange();
  assert.equal(min.value,'');
  assert.equal(max.value,'');
  max.value = '3000';
  country.value = 'ZW';
  await handleCountryChange();
  assert.equal(currency.value,'EUR');
  assert.equal(max.value,'');
  assert.equal(max.disabled,false);
  country.value = '';
  await handleCountryChange();
  assert.equal(currency.disabled,true);
  assert.equal(max.disabled,true);
});

test('a rare currency after the API row cap can be discovered and searched without loading every card', async () => {
  const {handleCountryChange,loadListings,syncRentRange,el,calls,fixtures} = fixture();
  const offers = Array.from({length:1200},(_,id)=>({...row('MY',id),currency_code:'MYR'}));
  offers.push({...row('MY','rare'),currency_code:'ZAR'}, {...row('MY','private',false),currency_code:'USD'});
  fixtures.rows = async (params,filters) => {
    assert.equal(params.p_country_id,'MY');
    let results = offers;
    if (filters.show_rent && filters.rent) results = results.filter(r=>r.show_rent && r.monthly_rent != null);
    if (filters.currency_code) results = results.filter(r=>r.currency_code === filters.currency_code);
    if (filters.select) {
      assert.equal(filters.select,'currency_code');
      assert.equal(filters.ordered,true);
      results = results.filter(r=>r.currency_code > (filters.after || '')).map(({currency_code})=>({currency_code}));
    }
    return {data:results.slice(0,filters.limit || 1000)};
  };
  el('countryFilter').value='MY';
  await handleCountryChange();
  const currency = el('rentCurrencyFilter');
  assert.deepEqual(currency.cards.map(option=>option.value),['','MYR','ZAR']);
  assert.deepEqual(calls.filter(call=>call[2]?.select).map(call=>call[2].after),[undefined,'MYR','ZAR']);
  currency.value='ZAR';
  syncRentRange();
  await loadListings();
  assert.equal(el('listings').cards.length,1);
  assert.match(el('listings').cards[0].field.textContent,/ZAR/);
});
