const test=require('node:test'),assert=require('node:assert/strict');
const {deckPlan,crossCurve,mixWindow}=require('../Mac/DeckPlan.js');
const item=(id,role,name,rect,group,selected=false)=>({id,role,labels:[name],rect,group,selected});
function setup(){return {window:[0,0,2048,1330],playlist:"Session",tracks:[60],nodes:[
 item(1,"AXSlider","Crossfader",[910,750,228,65]),
 item(2,"AXButton","Play",[17,758,91,45]),item(3,"AXButton","Play",[1939,758,91,45]),
 item(4,"AXButton","Start Free Trial",[1310,30,120,40]),item(5,"AXButton","Start Automix",[1655,888,379,42]),
 item(6,"AXRow","Apple Music",null,1,true),item(7,"AXRow","Spotify",null,1),
 item(8,"AXRow","Songs",null,2),item(9,"AXRow","Session",null,2),
 item(10,"AXButton","Sync",[17,490,90,40]),item(11,"AXButton","Sync",[1935,490,90,40]) ]};}
test('find both decks on a 2048x1330 observation and ignore trial buttons',()=>{
 const r=deckPlan(setup());assert.deepEqual(r,{ok:true,fader:1,play:[2,3],sync:[10,11],row:9,table:60});
});
test('soundcheck needs no playlist',()=>{const s=setup();s.playlist="";s.tracks=[];assert.ok(deckPlan(s).ok)});
test('unnamed fader must be centered and flanked by transports',()=>{
 const s=setup();s.nodes[0].labels=[];assert.ok(deckPlan(s).ok);
 s.nodes[0].rect[0]=20;assert.equal(deckPlan(s).ok,false);
});
for(const [name,mutate] of Object.entries({
 "two faders":s=>s.nodes.push({...s.nodes[0],id:111}),
 "subscription dialog":s=>s.blocked=true,
 "ambiguous playlists":s=>s.nodes.push({...s.nodes[8],id:112}),
 "different stream":s=>s.nodes[5].selected=false,
 "multiple music tables":s=>s.tracks.push(61),
 "missing play":s=>s.nodes[1].labels=["Start Free Trial"],
 "only one deck":s=>s.nodes[2].rect[0]=220,
 "running Automix":s=>s.nodes[4].labels=["Stop Automix"]})){
 test('fail closed for '+name,()=>{const s=setup();mutate(s);assert.equal(deckPlan(s).ok,false)});
}
test("fade is monotonic, symmetric and ends on the correct deck",()=>{
 for (const seconds of [4,5,7.5,8,12]){const a=crossCurve(seconds);assert.equal(a[0],0);assert.equal(a.at(-1),1);
 for(let i=1;i<a.length;i++){assert.ok(a[i]>=a[i-1]);assert.ok(Math.abs(a[i]+a[a.length-1-i]-1)<1e-8);}}
});
test("uses measured BPM when available, protects short tracks",()=>{
 assert.deepEqual(mixWindow(128,160,false),{fade:7.5,playFor:60});
 assert.equal(mixWindow(0,180,false).fade,8);assert.equal(mixWindow(100,10,false).playFor,0);
});
test("reject crossfader effects in place of the fader",()=>{
 for(const label of ["Crossfader FX","Headphone","Crossfader Curve","Effect"]){
  const s=setup();s.nodes[0].labels=[label];assert.equal(deckPlan(s).ok,false);
 }
});
test("shorter blend when no tempos are available and SYNC is off",()=>{
 assert.equal(mixWindow(0,180,false,100,0,false).fade,4);
});
test("two different sidebar groups are unsafe",()=>{
 const s=setup();s.nodes.push(item(12,"AXRow","Songs",null,3));assert.equal(deckPlan(s).ok,false);
});
const {matchProbe,keyCurve}=require('../Mac/DeckPlan.js');
test("0.4.1 matches a simulated 18-slider, 2 crossfader-label layout",()=>{
 const s=setup();s.probe=true;
 s.nodes.push(item(12,"AXButton","Crossfader FX",[1150,754,39,39]));
 for(let i=0;i<17;i++)s.nodes.push(item(20+i,"AXSlider","Gain",[i*100,480,60,70]));
 s.nodes.push(item(51,"AXButton","Play preview",[450,850,25,26]));
 s.nodes.push(item(52,"AXButton","Sync settings",[689,412,10,10]));
 s.nodes.push(item(53,"AXButton","Sync settings",[1140,412,10,10]));
 let d=deckPlan(s);assert.equal(d.ok,true);assert.deepEqual(d.play,[2,3]);assert.deepEqual(d.probes,[1]);
});
test("two genuine crossfader candidates survive for movement check",()=>{
 const s=setup();s.probe=true;
 s.nodes.push({...s.nodes[0],id:111});
 const d=deckPlan(s);
 assert.equal(d.ok,true);assert.deepEqual(d.probes,[1,111]);
 const m=matchProbe([{id:1,min:-1,max:1,left:0,right:0,again:0,writable:true},
                      {id:111,min:-1,max:1,left:-1,right:1,again:-1,writable:true}]);
 assert.deepEqual(m,{mode:"direct",id:111,left:-1,right:1});
});
test("unreadable slider geometry and no sliders can both use shortcuts",()=>{
 const s=setup();s.probe=true;s.nodes[0].rect=null;
 assert.ok(deckPlan(s).ok);s.nodes.shift();
 const d=deckPlan(s);assert.equal(d.ok,true);assert.deepEqual(d.probes,[]);assert.deepEqual(d.play,[2,3]);
});
test("no response, two followers, invalid inputs or a partial change never authorize writes",()=>{
 const good={id:1,min:0,max:100,left:0,right:100,again:0,writable:true};
 for(const records of [[],[good,{...good,id:3}],[{...good,right:55}],[{...good,again:100}],[{...good,again:NaN}],[{...good,min:1}],[{...good,max:0}],[{...good,writable:false}]]){
  assert.equal(matchProbe(records).mode,"keys");
 }
});
test("inverted fader scales are supported",()=>{
 const x=matchProbe([{id:41,min:0,max:1,left:1,right:0,again:1,writable:true}]);
 assert.deepEqual(x,{mode:"direct",id:41,left:1,right:0});
});
test("key handoffs use center then opposite deck and finish before the timer",()=>{
 for(const d of [2.5,4,5,12])for(const from of [0,1]){
  const steps=keyCurve(from,d);
  assert.deepEqual(steps.map(v=>v.position),[.5,1-from]);
  assert.ok(steps[0].time>0 && steps[0].time<steps[1].time && steps[1].time<d);
 }
 assert.throws(()=>keyCurve(2,10));assert.throws(()=>keyCurve(0,-1));
});
test("two orthogonal Play/Pause buttons and a central preview button",()=>{
 const s=setup();s.probe=true;s.nodes[1].labels=["Play / Pause"];s.nodes[2].labels=["Play/Pause"];
 s.nodes.push(item(55,"AXButton","Play",[1024,780,40,30]));
 assert.deepEqual(deckPlan(s).play,[2,3]);
});
test("using key mode never waives playlist, dialog or duplicate-transport guards",()=>{
 for(const mutate of [s=>s.blocked=true,s=>s.nodes[5].selected=false,s=>s.nodes.push({...s.nodes[1],id:222}),s=>s.nodes[4].labels=["Stop Automix"]]){
  const s=setup();s.probe=true;mutate(s);assert.equal(deckPlan(s).ok,false);
 }
});
