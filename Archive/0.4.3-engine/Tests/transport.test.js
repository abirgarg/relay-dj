const test=require('node:test'),a=require('node:assert/strict');
const {transportPlan}=require('../Mac/DeckPlan.js');
const plan=(s={})=>transportPlan({elapsed:0,want:true,playing:false,enabled:true,readyForKeys:false,...s});
test('an empty or still loading deck cannot trigger playback',()=>{
 a.equal(plan({enabled:false}),'wait');
 a.equal(plan({enabled:false,elapsed:5}),'stop');
 a.equal(plan({enabled:false,elapsed:5}),'stop');
 a.equal(plan({playing:null,readyForKeys:true,elapsed:5}),'stop');
});
test('a streaming title may be present before a Play key is safe',()=>{
 a.equal(plan({enabled:false,elapsed:1.2}),'wait');
 a.equal(plan({enabled:true,readyForKeys:true,elapsed:1.6}),'key');
});
test('keyboard mode waits for loading and requires positive readiness',()=>{
 a.equal(plan({readyForKeys:true,enabled:false,elapsed:0.1}),'wait');
 a.equal(plan({readyForKeys:true,enabled:false,elapsed:1.55}),'key');
 a.equal(plan({readyForKeys:true,busy:true,elapsed:5}),'stop');
 a.equal(plan({readyForKeys:false,enabled:false,elapsed:5}),'stop');
});
test('no double toggle if target changed during a wait',()=>{
 for(const want of [false,true])a.equal(plan({want,playing:want,elapsed:2,readyForKeys:true}),'changed');
});
test('a target that never settles cannot be started by any input route',()=>{
 for(const playing of [null,undefined,1,"true"]){
   a.equal(plan({playing,elapsed:9,readyForKeys:true}),'stop');
 }
});
test('pause and play are independent of the opposite deck',()=>{
 a.equal(plan({want:false,playing:true}),'wait');
 a.equal(plan({want:false,playing:true,readyForKeys:true}),'key');
 a.equal(plan({want:false,playing:true,enabled:false,elapsed:2}),'stop');
});
const {clockProof}=require('../Mac/DeckPlan.js');
test('elapsed or remaining clock movement is evidence for a stale Play button',()=>{
 a.equal(clockProof(3,4,0.8,false),"moving");
 a.equal(clockProof(292,291,.4,false),"moving");
 a.equal(clockProof(288.2,288,.2,false),"moving");
});
test('static length, large seek or missing label cannot confirm Play',()=>{
 a.equal(clockProof(254,254,3,false),"pending");
 a.equal(clockProof(254,25,.3,false),"jump");a.equal(clockProof(null,24,.3,false),"unknown");
});
test('pause needs a previously moving counter that settles',()=>{
 a.equal(clockProof(20,20,1,true),"pending");
 a.equal(clockProof(20,20,1.6,true),"still");
 a.equal(clockProof(20,19,1.6,true),"moving");
});
test('individual paused decks with disabled controls can still use default keys',()=>{
 const sent=[];
 for(const [key,want] of [[1,true],[0,true],[1,false],[0,false]]){
  let delay=0;
  while(delay<6){
    const d=plan({elapsed:delay,want,playing:!want,readyForKeys:true,enabled:false});
    if(d==='key'){sent.push(key);break;}
    a.equal(d,"wait"); delay+=.16;
  }
 }
 a.deepEqual(sent,[1,0,1,0]);
});
