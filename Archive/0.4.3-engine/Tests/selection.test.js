const test=require("node:test"),a=require("node:assert/strict");
const {libraryNames,rankSet,musicKey,harmony,mixWindow,crossCurve,deckPlan}=require("../Mac/DeckPlan.js");
const row=(name,group,selected=false)=>({role:"AXRow",name,labels:[name],group,selected});
const source=[row("Apple Music",1,true),row("Spotify",1),row("Songs",2),row("Recently Added",2),row("Session",2),row("Favourite Songs",2)];
test("list Apple Music sources from djay only",()=>{
  a.deepEqual(libraryNames(source),["Songs","Recently Added","Session","Favourite Songs"]);
  a.deepEqual(libraryNames(source.slice(1)),[]);
  a.deepEqual(libraryNames(source.concat(row("Other",3))),libraryNames(source));
});
test("exclude duplicates, disabled playlists and folders",()=>{
  a.deepEqual(libraryNames(source.concat(row("SESSION",2),{...row("Special",2),folder:true},{...row("Stale",2),enabled:false})),
     ["Songs","Recently Added","Favourite Songs"]);
});
const song=(title,artist,bpm,key,seconds=220)=>({title,artist,bpm,key,seconds});
const tracks=[song("Test one","A",120,"8A"),song("Test two","B",121,"8B"),song("Test three","C",160,"3B"),song("Test four","A",120,"8A")];
test("taste affects opener and keeps every choice inside the chosen source",()=>{
  const fav=[song("Different","C"),song("Only in favourites","C")];
  for(let seed=0;seed<20;seed++){
    let r=rankSet(tracks,fav,8,"flow",seed);
    a.equal(r.order[0],2);a.equal(r.fit,1);a.deepEqual([...r.order].sort(),[0,1,2,3]);
  }
});
test("follow opener with compatible tempo and key and avoid repeat artist",()=>{
  const r=rankSet(tracks,[tracks[0]],4,"flow",133);
  a.deepEqual(r.order.slice(0,2),[0,1]);
});
test("handle collaboration credits and absent BPM without inventing a reading",()=>{
  const r=rankSet([song("Track 1","F & G"),song("Track 2","H"),song("Track 3","J")],
                 [song("Different","G")],3,"lift",23);
  a.equal(r.order[0],0);a.equal(r.mode,"flow");a.equal(r.tempos,0);a.equal(r.keys,0);
});
test("remove duplicate names, disabled songs and tracks too short for a handoff",()=>{
  a.deepEqual(rankSet([tracks[0],{...tracks[0],artist:"B"},song("Demo","a",120,"8A",15),
  {...tracks[1],disabled:true}],[],4,"flow",26).order,[0]);
});
test("organize gradual tempo rise when data supports it",()=>{
 let songs=[150,110,120,130,140].map((b,i)=>song("song "+i,"artist "+i,b));
 let r=rankSet(songs,[],5,"lift",99);
 a.equal(r.mode,"lift");a.ok(songs[r.order[0]].bpm<songs[r.order.at(-1)].bpm);
});
test("musical and Camelot keys, equivalent sharps and flats, unknown values",()=>{
 a.deepEqual(musicKey("Am"),[8,"A"]);a.deepEqual(musicKey("C major"),[8,"B"]);
 a.deepEqual(musicKey("D♭"),musicKey("C#"));a.deepEqual(musicKey("10A"),[10,"A"]);
 a.equal(musicKey("unknown"),null);a.equal(harmony("7A",""),0);
 a.ok(harmony("12A","1A")<0);a.ok(harmony("1B","5A")>0);
});
test("reject invalid plans",()=>{
 a.throws(()=>rankSet([],[],0,"lift",8));a.throws(()=>rankSet([],[],15,"unsupported",8));
});
test("timer never starts blend with insufficient time",()=>{
 for (const bpm of [0,77,118,135,198]) for (let t=0;t<1000;t+=.25){
  const m=mixWindow(bpm,180,false,t,bpm+3,false);
  if(t<=m.fade+21)a.equal(m.interval,0);
  if(m.interval>0)a.ok(m.interval+m.fade+3.5<t);
 }
});
test("unlike tempos use a shorter overlap",()=>{
 const fixed=mixWindow(120,160,false,100,121,false),fast=mixWindow(120,160,false,100,160,false);
 a.ok(fast.fade<fixed.fade);a.equal(crossCurve(fast.fade).at(-1),1);
});
test("simulated sessions alternate, preload and stay inside their budgets",()=>{
 for(const limit of [60,300,900,5400]){
  let t=7,deck=0,fader=0,count=0;
  while(t<limit && count<170){
   const m=mixWindow(125,180,false,limit-t,126,false);
   if(!m.interval)break;
   a.equal(fader,deck);a.ok(m.interval>5);
   t+=m.interval;
   for(const x of crossCurve(m.fade)){fader=deck===0?x:1-x;}
   t+=m.fade;deck=1-deck;a.equal(fader,deck);count++;
  }
  a.ok(t<limit);a.ok(count>0);
 }
});
test("plan from 240-song source remains valid and local",()=>{
 const songs=Array.from({length:240},(_,i)=>song("T"+i,"A"+i%20,110+i%35,"8A"));
 const before=JSON.stringify(songs),r=rankSet(songs,[],170,"flow",42);
 a.equal(r.order.length,170);a.equal(new Set(r.order).size,170);a.equal(JSON.stringify(songs),before);
});
