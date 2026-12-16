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
    rpc(fn,params){assert.equal(fn,'get_public_unit_listings');calls.push(['listings',params]);return fixtures.rows(params);}
  };
  const document={
    getElementById:el,
    createElement(tag){
      assert.equal(tag,'template');
      const field={dataset:{field:'rent'}}, card={field,querySelectorAll(){return [field];},querySelector(){return {dataset:{}};}};
      return {content:{firstElementChild:card}};
    }
  };
  const page=vm.runInNewContext(declarations + '\n({loadListings, listingRent})',{document,window:{supabase:{createClient:()=>client}}});
  return {...page, calls, el, fixtures};
}
const row=(country,id='a',show=true)=>({country_id:country,id,show_rent:show,monthly_rent:1000.25,photo_paths:[],photo_urls:[]});
test('only the selected eligible country is used; archived countries excluded and hidden rent remains hidden',async()=>{
  const {loadListings,el,calls,fixtures}=fixture();
  await loadListings(); assert.equal(calls.length,0);
  el('countryFilter').value='MY'; el('areaFilter').value='Nilai'; el('minRentFilter').value='100';
  fixtures.rows=async()=>({data:[row('MY'),row('MY','b',false),row('ZW','wrong-country')]});
  await loadListings();
  assert.equal(calls[0][1].p_area,'Nilai');assert.equal(calls[0][1].p_min_rent,100);assert.equal(calls[0][1].p_country_id,'MY');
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
  fixtures.rows=async()=>({data:[{...row('MY'),currency_code:'ZAR'},{...row('MY','b'),currency_code:'BWP'}]});
  await loadListings();
  const cards=el('listings').cards;
  assert.match(cards[0].field.textContent,/ZAR/);
  assert.match(cards[1].field.textContent,/BWP/);
});
