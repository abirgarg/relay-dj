const test=require("node:test"),a=require("node:assert/strict");
const {nextFadeAction,performanceMap,chooseRoute,performanceTiming,performanceFrames,rescueDecision,liveVerdict,fillPlan}=require("../Mac/DeckPlan.js");
const defaultFade={age:1,position:.33,readable:true,incoming:true,deadline:5};
const decide=(opts={})=>nextFadeAction({...defaultFade,...opts});
test("one playing, one paused is required for either transition direction",()=>{
 for (const x of [false,null,undefined]) {
   a.equal(chooseRoute({confirmedSource:true,confirmedIdle:x}),"stop");
   a.equal(chooseRoute({confirmedSource:x,confirmedIdle:true}),"stop");
 }
 for(const style of ["blend","drop","cut"])a.equal(chooseRoute({style,confirmedSource:true,confirmedIdle:true}),style==='cut'?'cut':'native');
});
test("an incoming deck can start while the fader remains stuck on the old side",()=>{
 a.equal(decide({age:.8,position:0}),"wait");
 a.equal(decide({age:1.6,position:0}),"finish");
 a.equal(decide({age:2.1,position:0,finishAge:.5}),"wait");
 a.equal(decide({age:2.7,position:0,finishAge:1.1}),"stuck");
 a.equal(decide({age:2.7,position:1,finishAge:1.1}),"landed");
});
test("native still running both decks until the endpoint",()=>{
 for(const side of [0,1]){
   let paused=[];
   for(const travel of [0,.02,.2,.55,.85,.955,1]){
     const position=side?1-travel:travel;
     let action=decide({position:side?1-position:position,age:.2+travel*4});
     if(action==="landed")paused.push(side);else a.equal(action,"wait");
   }
   a.deepEqual(paused,[side]);
 }
});
test("no play acknowledgement cannot be treated as a handoff",()=>{
 for(const p of [0,.2,.9,1]){
   a.equal(decide({position:p,incoming:false}),"wait");
   a.equal(decide({position:p,incoming:false,age:4.51}),"noPlayback");
 }
});
test("unreadable position never counts as measured and lost feedback aborts",()=>{
 a.equal(decide({readable:false,position:null,age:4.9}),"abort");
 a.equal(decide({readable:false,position:null,age:5}),"abort");
 a.equal(decide({readable:false,position:null,age:6,finishAge:.5}),"abort");
 for(const p of [NaN,undefined,null,1.2,-2])a.equal(decide({position:p}),"abort");
});
test("cancel, deadline, unknown state and pending pause never send extra toggles",()=>{
 const rescue=s=>rescueDecision({authorized:true,incoming:true,outgoing:true,...s});
 for(const s of [{authorized:false},{cancelled:true},{expired:true}])a.equal(rescue(s),"release");
 for(const s of [{pendingPause:true},{outgoing:undefined},{incoming:false}])a.equal(rescue(s),"isolateOnly");
 a.equal(rescue({landed:true}),"pauseOutgoing");a.equal(rescue({landed:false}),"pauseIncoming");
});
test("tone frames cut incoming bass, exchange lows then release the incoming channel",()=>{
 for(const style of ["drop","blend"])for(const sec of [1.25,2.6,4,7.5,11]){
   const frames=performanceFrames(sec,style);
   a.ok(frames[0][2]>=.7);a.equal(frames[0][1],0);a.equal(frames.at(-1)[2],0);
   a.ok(frames.at(-1)[1]>=.69);
   a.ok(frames[0][3]===0 && frames.at(-1)[3]<=.32);
   a.ok(frames.every(row=>row.length===6 && row.every(x=>x>=0&&x<=1)));
   for(let i=1;i<frames.length;i++) {
     a.ok(frames[i][1]>=frames[i-1][1]);a.ok(frames[i][2]<=frames[i-1][2]);
     a.ok(frames[i][1]+frames[i][2]>.55);
   }
 }
 a.throws(()=>performanceFrames(0,"blend"));
});
test("native fade deadline shrinks for a tempo clash and does not assume SYNC",()=>{
 const t=(b,c,synced=false,style="drop")=>performanceTiming(b,c,6,synced,style);
 a.equal(t(120,120).seconds,4);a.equal(t(120,120,true,"blend").seconds,8);
 a.equal(t(120,155).seconds,1.25);a.equal(t(120,155).syncEligible,false);
 a.ok(t(120,125).deadline<t(120,125,true).deadline);
 a.equal(t(0,0).syncEligible,false);a.equal(t(0,0).deadline,5.5);
});
function map(labels){
 return performanceMap({window:[0,0,2000,1200],bar:780,nodes:labels.map(([name,x,role="AXSlider",y=490,enabled=true],id)=>({id,labels:[name],names:[name],role,enabled,rect:[x,y,32,28]}))});
}
test("mixer inventory excludes other sources, hidden, disabled and duplicate controls",()=>{
 const m=map([["Bass",885],["Low EQ",1100],["Filter",910],["Filter",1100],["Filter",1150],["Master volume",100],["Low",900,"AXSlider",1000],["Bass",900,"AXSlider",490,false],["Deck 2 Low",780],["Neural Mix Bass",860]]);
 a.deepEqual(m.controls.low,[0,1]);a.deepEqual(m.controls.filter,[2,-1]);a.equal(m.counts.channel,0);
});
test("named sections are distinct from cue pads and generic FX labels",()=>{
 const m=map([["Drop",430,"AXButton",240],["Drop",1450,"AXButton",240],["Drop",1500,"AXButton",285],["Drop",180,"AXButton",740],["FX 1",355,"AXButton"],["Echo",520,"AXCheckBox"],["Jump forward 4 beats",590,"AXButton"],["Beat jump backward 4 beats",1660,"AXButton"]]);
 a.deepEqual(m.controls.drop,[0,-1]);a.deepEqual(m.controls.echo,[5,-1]);a.deepEqual(m.controls.jump4,[6,-1]);
});
test("loop build excludes unlabeled numbers, saved loops, loop roll and trial prompts",()=>{
 const m=map(["Loop 4","Loop 2 beats","1 beat loop","4","Loop Roll","Saved loop 4","Start Free Trial"].map(s=>[s,280,"AXButton"]));
 a.deepEqual(m.controls.loop4,[0,-1]);a.deepEqual(m.controls.loop2,[1,-1]);a.deepEqual(m.controls.loop1,[2,-1]);a.deepEqual(m.controls.roll,[4,-1]);
});
test("loop shortening requires readable inactive pads, tempo and explicit opt-in",()=>{
 const fill=s=>fillPlan({style:"drop",enabled:true,index:0,bpm:120,pads:true,loopOff:true,...s});
 a.deepEqual(fill({}),["loop4","loop2","loop1"]);
 for(const s of [{style:"blend"},{enabled:false},{pads:false},{loopOff:false},{bpm:0},{bpm:Infinity}])a.deepEqual(fill(s),[]);
 a.deepEqual(fill({index:1,echoOff:true}),["echo"]);a.deepEqual(fill({index:1,jump4:true}),["jump4"]);
});
function rehearsal(){
 const paths=[[0,.2,.41,.7,1],[0,.3,.7,.99]];
 const samples=paths.flatMap((path,side)=>path.slice(1).map((travel,i)=>({
   seconds:(i+1)*.35,fromDeck:side+1,travel,incomingPlaying:true
 })));
 const clockEvidence=[1,2,1,0].flatMap((live,i)=>[1,2].map(deck=>({
    deck,elapsed:1.8,expectedMoving:deck===live,
    readings:[{before:40,after:deck===live?42:40,previouslyMoving:i>0}]
 })));
 const probeResponses=[{id:0,min:0,max:1,left:0,right:1,again:0,writable:true}];
 return {completed:true,loaded:3,loadDecks:[1,2,1],handoffs:2,paused:true,initialMotion:true,verifiedCounters:2,
         finalStill:true,paths,samples,clockEvidence,probeResponses,probeID:0};
}
const measured=rehearsal();
test("Mac verifier requires three loads and independent clock evidence in both directions",()=>{
 a.equal(liveVerdict(measured),"PASS");
 a.equal(liveVerdict({...measured,assisted:true}),"ASSISTED");
 for(const s of [{dirty:true},{loaded:2},{handoffs:1},{completed:false},{paused:false}])a.equal(liveVerdict({...measured,...s}),"FAILED");
 for(const s of [{verifiedCounters:1},{initialMotion:false},{finalStill:false},{paths:[[],[]]},{paths:[[0,1],[0,1]]},{paths:[[0,.42,.1,1],[0,.4,.5,1]]}])a.equal(liveVerdict({...measured,...s}),"INCONCLUSIVE");
});

test("stale, reordered or incomplete readings cannot certify a live handoff",()=>{
 for(const change of [
   s=>{for(const r of s.samples.slice(0,2))r.incomingPlaying=false},
   s=>s.samples[0].seconds=8,
   s=>s.samples[0].travel=s.samples[1].travel,
   s=>s.samples.at(-1).incomingPlaying=false,
   s=>s.samples.splice(2,1),
   s=>s.clockEvidence[2].readings[0].previouslyMoving=false,
   s=>s.clockEvidence[6].readings[0].after=41,
   s=>s.clockEvidence[0].readings[0].after=40,
   s=>s.clockEvidence[5].readings=[],
   s=>s.loadDecks=[1,2,2],
   s=>s.probeID=9,
   s=>s.probeResponses[0].right=.25,
   s=>s.probeResponses.push({...s.probeResponses[0],id:5})
 ]){
    const s=rehearsal();change(s);
    a.equal(liveVerdict(s),"INCONCLUSIVE",String(change));
 }
});
test("repeated middle readings and an endpoint cannot certify gradual travel",()=>{
 const s=rehearsal();
 s.paths[0]=[0,.5,.5,.5,1];
 for(let i=0;i<3;i++)s.samples[i].travel=.5;
 a.equal(liveVerdict(s),"INCONCLUSIVE");
});
const {phrasePlan,technique,seekDistance,loopSequence,matchProbe}=require("../Mac/DeckPlan.js");
test("textual fader endpoints must span a recognized scale",()=>{
 const data={id:2,min:48,max:51,left:48,right:51,again:48,declaredRange:false,writable:false};
 a.equal(matchProbe([data]).id,undefined);
 a.equal(matchProbe([{...data,min:-100,max:100,left:100,right:-100,again:100}]).id,2);
});
test("estimated phrase boundary accounts for time already played and budget",()=>{
 const plan=(x)=>phrasePlan({bpm:120,elapsed:10,preferred:65,available:70,bars:16,...x});
 a.deepEqual(plan({}),{delay:54,bars:16});
 a.deepEqual(plan({available:20}),{delay:14,bars:4});
 a.deepEqual(plan({bpm:0}),{delay:55,bars:0});
 a.equal(plan({available:0}),null);
 for(let time=0;time<100;time+=.25){
   const p=plan({elapsed:time,available:10});
   a.ok(p.delay>=0 && p.delay<=10.001);
   if(p.bars)a.ok(Math.abs((p.delay+time)%(2*p.bars))<.002);
 }
});
test("adaptive mixing alternates compatible, repeat and peak moves and avoids long clashes",()=>{
 const plan=(opts={})=>technique({style:"adaptive",bpm:124,other:124,key:"1A",nextKey:"12A",index:0,...opts});
 a.equal(plan().accent,"layer");a.equal(plan({index:1}).accent,"repeat");
 a.equal(plan({nextKey:"8A"}).accent,"impact");a.equal(plan({other:155}).style,"cut");
 a.equal(plan({style:"blend",other:160}).style,"blend");
});
test("pad inventory requires an unambiguous size, direction, effect and safe recall verb",()=>{
 const labels=["Loop 8 beats","Loop 64","Beat jump backward 8 beats","Jump forward 16 beats","Reverb",
      "FX 2: Delay","Hot Cue 2","Go to hot cue 2","Set cue 3","Go to cue 5","Loop 4 PRO","Crossfader FX","Auto loop 16 beats"];
 const m=map(labels.map(name=>[name,400,"AXButton"]));
 for(const [k,i] of Object.entries({loop8:0,loop64:1,back8:2,jump16:3,reverb:4,delay:5,cue:6,recall2:7,recall5:9,loop16:12})){
   a.deepEqual(m.controls[k],[i,-1],k);
 }
 a.deepEqual(m.controls.recall3,[-1,-1]);a.equal(m.counts.loop4,0);
 for(const label of ["Pro","Unlocked with PRO","Subscribe","Neural Mix","Start trial","Purchase","Locked"]){
   const node={id:0,role:"AXButton",rect:[345,400,40,32],names:["Echo"],labels:["Echo",label]};
   a.equal(performanceMap({nodes:[node],window:[0,0,2000,1200],bar:780}).counts.echo,0);
 }
});
test("jump evidence requires the right sign on both kinds of clock",()=>{
 for(const direction of [1,-1])for(const beats of [4,-4,8,-16,32,-64]){
    const now=100+(beats*.5+.35)*direction;
    a.ok(seekDistance(100,now,.35,beats,120,direction));
    a.ok(!seekDistance(100,now,.35,-beats,120,direction));
    a.ok(!seekDistance(100,100+direction*.35,.35,beats,120,direction));
 }
});
test("loop and effect rotation respects budget, available sizes and opt-in",()=>{
 a.deepEqual(loopSequence(true,[1,2,4],0,"standard",8),["loop4","loop2","loop1"]);
 a.deepEqual(loopSequence(true,[16,32],2,"standard",12),[]);
 a.deepEqual(loopSequence(false,[1,2,4],0,"repeat",32),[]);
 const s={enabled:true,style:"drop",index:2,bpm:120,sizes:[8,16],budget:12,loopOff:true,effects:["delay"],jumps:["back4"]};
 a.deepEqual(fillPlan(s),["loop8"]);
 a.deepEqual(fillPlan({...s,index:1}),["delay"]);
 a.deepEqual(fillPlan({...s,index:3}),["back4"]);
 a.deepEqual(fillPlan({...s,enabled:false}),[]);
});
