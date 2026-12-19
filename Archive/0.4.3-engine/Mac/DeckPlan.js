"use strict";
// Pure observation planner for manual Two Decks sessions. Nothing here starts
// playback. A native guard checks foreground app, deadline and window per action.
function deckPlan(state) {
    const items=state.nodes;
    const text=s=>String(s || "").normalize("NFC").trim().toLowerCase().replace(/\s+/g," ").replace(/[’‘]/g,"'");
    const label=(e,regex)=>e.labels.some(v=>regex.test(text(v)));
    const same=(e,v)=>e.labels.some(a=>text(a)===text(v));
    const bad=message=>({ok:false,message});
    if(state.blocked)return bad("Close any dialog and turn off Automix in djay.");
    if(items.some(e=>label(e,/^stop automix$/) && e.role==="AXButton"))return bad("Turn off the separate Automix session first.");
    const [x,y,w,h]=state.window;
    if(!(w>0 && h>0))return bad("The djay window has no readable bounds.");
    const mid=e=>[e.rect[0]+e.rect[2]/2,e.rect[1]+e.rect[3]/2];
    const pressable=e=>["AXCheckBox","AXButton","AXToggle","AXRadioButton","AXSwitch"].includes(e.role);
    const restricted=e=>[...(e.names||[]),...e.labels].some(t=>/\b(?:pro|trial|upgrade|locked|unlock|subscribe|subscription|purchase|buy|automix|sampler|looper|stems?|neural mix)\b/i.test(t));
    const named=(e,re)=>(e.names?.length?e.names:e.labels).some(t=>re.test(text(t)));
    const side=e=>e.rect?(mid(e)[0]<x+w/2?0:1):
        named(e,/\b(?:deck ?1|left)\b/)?0:named(e,/\b(?:deck ?2|right)\b/)?1:-1;
    const plays=items.filter(e=>pressable(e) && !restricted(e) && side(e)>=0 &&
        named(e,/^(?:(?:left|right|deck ?[12])[, :–-]+)?(?:play|pause|play\s*(?:\/|,|or|and|&|\s)\s*pause)(?: button)?(?:[ ,:–(-]+(?:deck ?)?(?:1|2|0|left|right)\)?)?$/) &&
        !named(e,/\b(?:preview|trial|automix|sampler|playlist)\b/));
    // A transport pair in Two Decks is symmetric, one at either edge.
    // Never use a fader label as a prerequisite for finding Play.
    let pairs=[];
    for(const a of plays.filter(e=>side(e)===0))for(const b of plays.filter(e=>side(e)===1)){
        if(a.rect && b.rect){
            const [ax,ay]=mid(a),[bx,by]=mid(b);
            if(ax>x+.36*w || bx<x+.64*w || Math.abs(ay-by)>Math.max(22,.035*h))continue;
            if(Math.abs((ax+bx)/2-(x+w/2))>.10*w)continue;
            const edge=ax<x+w*.16 && bx>x+w*.84;
            pairs.push({play:[a,b],row:(ay+by)/2,edge});
        }else if(plays.length===2)pairs.push({play:[a,b],row:null,edge:false});
    }
    if(pairs.some(p=>p.edge))pairs=pairs.filter(p=>p.edge);
    if(pairs.length!==1)return bad("Can't distinguish the two Play buttons. Use Two Decks with both transports visible.");
    const {play,row}=pairs[0];
    // A fader candidate can ONLY be written after the native left/right/left
    // test identifies one changing value. Effect buttons and unrelated sliders
    // are never eligible, even if a help string mentions the crossfader.
    const candidatesForProbe=items.filter(e=>{
        if(!["AXSlider","AXValueIndicator"].includes(e.role) || restricted(e) || named(e,/\b(?:volume|tempo|speed|gain|pitch|monitor|cue|filter|effect|effects|fx|curve|headphones?|preview|pan|eq)\b/))return false;
        const explicit=e.crossfaderIdentifier===true || named(e,/\bcross[ -]?fader\b/);
        if(!e.rect)return explicit && e.role==="AXSlider";
        if(e.role==="AXValueIndicator" && !explicit)return false;
        const [cx,cy]=mid(e);
        const central=Math.abs(cx-x-w/2)<w*.085;
        const aligned=row===null || Math.abs(cy-row)<Math.max(50,.085*h);
        if(explicit)return Math.abs(cx-x-w/2)<w*.12 && cy>y+.12*h && (row===null || cy<row+.1*h);
        return central && aligned && e.rect[2]>1.25*e.rect[3] && cy>y+.22*h;
    });
    if(!state.probe && candidatesForProbe.length!==1)return bad("A shortcut check is required to identify the main fader.");
    const sync=[0,1].map(i=>items.filter(e=>side(e)===i && pressable(e) && !restricted(e) && e.enabled!==false &&
        named(e,/^(?:(?:left|right|deck ?[12])[: ]+)?sync(?: deck ?[12])?$/)));
    const result={ok:true,play:play.map(d=>d.id),sync:sync.map(s=>s.length===1?s[0].id:-1)};
    if(state.probe) {
        result.probes=candidatesForProbe.map(e=>e.id);
        result.bar=row===null?y+h*.70:row;
    } else result.fader=candidatesForProbe[0].id;
    if(!state.playlist)return result;
    const groups=new Set(items.filter(e=>e.role==="AXRow" && label(e,/^(songs|recently added)$/)).map(e=>e.group));
    const apple=items.filter(e=>e.role==="AXRow" && e.selected && same(e,"Apple Music") &&
        !groups.has(e.group) && items.some(f=>f.group===e.group && label(f,/^(spotify|my collection|local music|tidal|beatport|soundcloud|djay music)$/)));
    if(apple.length!==1)return bad("Select the Apple Music source in djay and expand your playlists.");
    if(groups.size!==1)return bad("Show a single Apple Music playlist sidebar.");
    const candidates=items.filter(e=>e.role==="AXRow" && groups.has(e.group) && !e.folder && e.enabled!==false && same(e,state.playlist));
    if(candidates.length!==1)return bad("Relay needs one visible matching playlist in the djay sidebar.");
    if(state.tracks.length!==1)return bad("Show one song table. Close split view and any extra library.");
    return {...result,row:candidates[0].id,table:state.tracks[0]};
}
// The probe observes only paused decks. A candidate must traverse most of
// its declared range twice, in opposite directions, and return to its start.
// Decide whether it's safe to send one default djay shortcut. Never repeat a
// toggle because the previous attempt was slow or its response was ambiguous.
function transportPlan(s) {
    if(typeof s?.want!=="boolean" || !Number.isFinite(s.elapsed) || s.elapsed<0)return "stop";
    const timeout=s.want?5:1.5;
    if(s.playing===s.want)return "changed";
    if(s.playing!==!s.want || s.busy===true)return s.elapsed>=timeout?"stop":"wait";
    if(s.enabled===false && s.elapsed<.12)return "wait";
    if(s.readyForKeys===true)return "key";
    return s.elapsed>=timeout?"stop":"wait";
}
// Counter comparisons work on an elapsed or remaining display. A static
// duration is not evidence of playback. Only a counter that was moving
// before Pause may establish a successful stop by going still.
function clockProof(before,after,dt,wasMoving) {
    if(!Number.isFinite(dt) || dt<0 || !Number.isFinite(before) || !Number.isFinite(after) ||
       before<0 || after<0)return "unknown";
    const delta=Math.abs(after-before);
    if(delta===0)return wasMoving && dt>=1.45?"still":"pending";
    if(delta>dt*2+1.1)return "jump";
    return "moving";
}
function matchProbe(records) {
    const matches=records.filter(({min,max,left,right,again,declaredRange})=>{
        if(![min,max,left,right,again].every(Number.isFinite)||!(max>min))return false;
        const width=max-min;
        // A textual value with no AX range must match an actual full-scale
        // endpoint pair. Do not normalize two nearby noisy readings to 0 and 1.
        if(declaredRange===false && !((min===0 || min===-max) && (max===100 || max===1)))return false;
        return [left,right,again].every(x=>x>=min && x<=max) &&
           Math.abs(right-left)>=width*.95 && Math.abs(again-left)<=width*.045;
    });
    if(new Set(matches.map(m=>m.id)).size!==1)return {mode:"keys"};
    const m=matches.find(m=>m.attribute==="AXValue") ?? matches[0];
    if(matches.length>1 && (matches.length!==2 || !matches.some(r=>r.attribute==="AXValueDescription") ||
        m.attribute!=="AXValue" || matches.some(r=>Math.sign(r.right-r.left)!==Math.sign(m.right-m.left))))return {mode:"keys"};
    const result={mode:m.writable?"direct":"keys",id:m.id,left:m.left,right:m.right};
    if(m.attribute)result.attribute=m.attribute;
    return result;
}
function keyCurve(from,seconds) {
    if(![0,1].includes(from)||!Number.isFinite(seconds)||seconds<1||seconds>16)throw new Error("Invalid crossfade");
    return [{time:seconds*.20,position:0.5},{time:seconds*.74,position:1-from}];
}
function crossCurve(seconds) {
    const n=Math.round(seconds*20);
    if(!Number.isFinite(n) || n<20 || n>320)throw new Error("Invalid fade");
    return Array.from({length:n+1},(_,i)=>{let p=i/n;return p*p*(3-2*p);});
}
function mixWindow(bpm, seconds, test, remaining, nextBpm, synced) {
    // Four-beat bars are a duration estimate. SYNC, if available, is handled by djay.
    const precise=Number.isFinite(bpm) && bpm>=65 && bpm<=200;
    const bar=precise?240/bpm:2;
    const gap=precise && nextBpm>=65 && nextBpm<=200 ? Math.abs(nextBpm/bpm-1) : null;
    let fade=test?5:Math.min(12,Math.max(4,bar*4));
    if(!test && synced===false && gap===null)fade=4;
    if(!test && gap!==null && gap>.065)fade=gap>.14?2.5:Math.max(3,bar*2);
    if(!test && !synced && gap!==null && gap>.018)fade=Math.min(fade,4);
    const limit=seconds>0?Math.max(0,seconds-fade-6):60;
    const target=test?8:Math.min(65,limit);
    const playFor=test?8:Math.floor(target/(bar*4))*bar*4;
    if(remaining===undefined)return {playFor,fade};
    const safe=Number.isFinite(remaining) && remaining>fade+21;
    const interval=safe?Math.min(playFor,Math.max(12,(remaining-fade-6)*.68)):0;
    return {playFor,fade,interval};
}

function cleanLabel(x) {
    return String(x||"").normalize("NFC").trim().replace(/[‘’]/g,"'").toLowerCase().replace(/\s+/g," ");
}
function libraryNames(items) {
    const rows=items.filter(r=>r.role==="AXRow");
    const matches=(r,rx)=>r.labels.some(x=>rx.test(cleanLabel(x)));
    const groups=new Set(rows.filter(r=>matches(r,/^(songs|recently added)$/)).map(r=>r.group));
    const sources=rows.filter(r=>r.selected && matches(r,/^apple music$/) && !groups.has(r.group) &&
        rows.some(s=>s.group===r.group && matches(s,/^(spotify|my collection|local music|tidal|beatport|soundcloud|djay music)$/)));
    if(sources.length!==1 || groups.size!==1)return [];
    const names=rows.filter(r=>groups.has(r.group) && !r.folder && r.enabled!==false)
        .map(r=>r.name || r.labels[0]).filter(n=>n && !/^(apple music|playlists|playlist|folder|music|row|library)$/.test(cleanLabel(n)));
    return names.filter(n=>names.filter(v=>cleanLabel(v)===cleanLabel(n)).length===1);
}
// Map musical keys to Camelot notation. Unknown labels carry no key penalty.
function musicKey(raw) {
    const v=String(raw||"").trim().replace(/♯/g,"#").replace(/♭/g,"b");
    const code=/^(1[0-2]|[1-9])\s*([AB])$/i.exec(v);
    if(code)return [+code[1],code[2].toUpperCase()];
    const note=/^([A-G])([#b]?)(?:\s*(maj(?:or)?|min(?:or)?|m))?$/i.exec(v);
    if(!note)return null;
    const minor=!!note[3] && (note[3]==="m" || note[3].toLowerCase().startsWith("min"));
    const pitch=({C:0,D:2,E:4,F:5,G:7,A:9,B:11})[note[1].toUpperCase()] + (note[2]==="#"?1:note[2]==="b"?-1:0);
    const major=((pitch+(minor?3:0))%12+12)%12;
    return [[8,3,10,5,12,7,2,9,4,11,6,1][major],minor?"A":"B"];
}
function harmony(a,b) {
    let x=musicKey(a),y=musicKey(b);
    if(!x || !y)return 0;
    const d=Math.abs(x[0]-y[0]);
    if(d===0)return x[1]===y[1] ? -2 : -1.7;
    return x[1]===y[1] && (d===1||d===11) ? -1.4 : 2.4;
}
function artists(name){
    return cleanLabel(name).split(/\s+(?:ft\.?|feat\.?|featuring|x|&|and)\s+|,\s+/).map(x=>x.trim()).filter(Boolean);
}
function weightedArtists(songs) {
    const map=new Map();
    for(const song of songs) for(const a of new Set(artists(song.artist)))map.set(a,1+(map.get(a)||0));
    return map;
}
function rankSet(songs,favorites,limit,shape,seed) {
    if(!Array.isArray(songs) || !Array.isArray(favorites) || !Number.isInteger(limit) || limit<1 || limit>200 ||
        !["flow","lift","arc"].includes(shape))throw new Error("Invalid set");
    const unique=new Set(), source=[];
    for(const [i,t] of songs.entries()) {
        const title=cleanLabel(t.title), a=artists(t.artist);
        if(!title || unique.has(title) || (t.seconds>0 && t.seconds<28) || t.disabled)continue;
        unique.add(title);
        source.push({...t,i,a,title,bpm:t.bpm>=65 && t.bpm<=200?t.bpm:0});
    }
    const interest=weightedArtists(favorites), local=weightedArtists(source);
    const overlap=(a,b)=>a.some(x=>b.includes(x));
    const taste=t=>Math.max(0,...t.a.map(x=>Math.min(4,1.8*Math.log2(1+(interest.get(x)||0)))+.45*Math.min(3,Math.log2(local.get(x)||1))));
    const liked=new Set(favorites.map(t=>cleanLabel(t.title)+"\t"+cleanLabel(t.artist)));
    const tempos=source.map(t=>t.bpm).filter(Boolean).sort((a,b)=>a-b);
    const energies=source.map(t=>t.energy).filter(e=>Number.isFinite(e) && e>=1 && e<=10).sort((a,b)=>a-b);
    const enough=Math.max(3,source.length*.4);
    const useEnergy=shape==="arc" && energies.length>=enough;
    const curve=shape!=="flow" && (tempos.length>=enough || useEnergy);
    let r=seed>>>0;
    const random=()=>{r=(Math.imul(1664525,r)+1013904223)>>>0;return r/4294967296};
    const count=Math.min(source.length,limit),order=[];
    const fit=source.filter(t=>t.a.some(a=>interest.has(a))).length;
    while(order.length<count){
        const pos=order.length;
        const recent=order.slice(-2);
        const prev=recent.at(-1);
        const progress=pos/Math.max(1,count-1);
        // Give the set a warm-up, a short breather, a peak, and a release.
        const arc=[.12,.36,.58,.41,.73,.98,.64];
        const phase=progress*(arc.length-1),i=Math.floor(phase);
        const level=shape==="arc" ? arc[i]+(arc[Math.min(i+1,arc.length-1)]-arc[i])*(phase-i) : .15+.7*progress;
        const values=useEnergy?energies:tempos;
        const target=curve ? values[Math.floor(level*(values.length-1))] : 0;
        let best=Infinity,choice=0;
        for(const [idx,t] of source.entries()){
            let score=random()*1.05-taste(t);
            if(liked.has(t.title+"\t"+cleanLabel(t.artist)))score-=1.5;
            if(curve){
                const value=useEnergy?t.energy:t.bpm;
                score+=value?Math.min(18,Math.abs(value-target)*(useEnergy?2.6:.47)):5;
            }
            if(prev){
                if(t.bpm && prev.bpm) {
                    const diff=Math.abs(Math.log2(t.bpm/prev.bpm));
                    score+=Math.min(24,Math.min(diff,Math.abs(diff-1)+.085)*69);
                } else if(prev.bpm && tempos.length>1)score+=3;
                if(prev.genre && t.genre && cleanLabel(t.genre)!==cleanLabel(prev.genre))score+=1.4;
                score+=harmony(prev.key,t.key);
                if(overlap(t.a,prev.a))score+=7;
                if(recent.length===2 && overlap(t.a,recent[0].a))score+=2.6;
            }
            if(score<best){best=score;choice=idx;}
        }
        order.push(source.splice(choice,1)[0]);
    }
    return {order:order.map(t=>t.i),mode:curve?shape:"flow",energySource:useEnergy?"energy":"tempo",tempos:tempos.length,fit,keys:order.filter(t=>musicKey(t.key)).length};
}
// Recognize only mixer controls on this window. The report inventories other
// performance tools; finding a label says nothing about the user's licence.
const loopSizes=[1,2,4,8,16,32,64];
const jumpSizes=[4,8,16,32,64];
const sectionNames=["drop","build","chorus","intro","verse","pre-chorus","post-chorus","outro","break","breakdown","groove","bridge","instrumental"];
const effectNames=["echo","delay","reverb"];
function blockedLabel(label){
    return /\b(pro|trial|upgrade|subscribe|subscription|unlock|locked|buy|purchase|master|headphones?|pre.?cue|neural|stems?|automix|cross.?fader|microphone|sampler|looper|monitor|preview|main output|gain|midi|record)\b/.test(cleanLabel(label));
}
function performanceMap(s) {
    const [x,y,w,h]=s.window;
    const keys=["low","mid","high","filter","channel","sync","phrase","loop","cue","jump","fx","drop","build","chorus","progress","roll","slice","slip","quantize","reverse","echo","jump4","pitch","lock","cueLoop","trigger","grid","matchKey","half","double","reloop","loopLength","tempo","phraseMeter","loopIn","loopOut"];
    keys.push(...loopSizes.map(n=>"loop"+n),...jumpSizes.flatMap(n=>["jump"+n,"back"+n]),
        ...sectionNames,...effectNames,...Array.from({length:8},(_,i)=>"recall"+(i+1)));
    const found=Object.fromEntries(keys.map(k=>[k,[[],[]]]));
    for(const e of s.nodes){
        if(!e.rect || e.role==="AXRow" || e.enabled===false || e.hidden || e.busy)continue;
        const [left,top,width,height]=e.rect,cx=left+width/2,cy=top+height/2;
        if(cx<x || cx>x+w || cy<y+.06*h || cy>s.bar+.045*h || Math.abs(cx-(x+w/2))<.009*w)continue;
        const deck=cx<x+w/2?0:1;
        const values=(e.names?.length?e.names:e.labels).map(cleanLabel);
        if([...values,...e.labels].some(blockedLabel))continue;
        if(values.some(q=>deck===0?/\b(right|deck ?2)\b/.test(q):/\b(left|deck ?1)\b/.test(q)))continue;
        const words=values.map(q=>q.replace(/^(?:left|right|deck ?[12])[\s,:-]+/,"")
            .replace(/[ ,:()_-]+(?:left|right|deck ?[12])\)?$/,"").trim());
        const is=rx=>words.some(v=>rx.test(v));
        const dial=e.role==="AXSlider" || e.role==="AXValueIndicator";
        const button=["AXButton","AXRadioButton","AXToggle","AXSwitch","AXCheckBox"].includes(e.role);
        const candidates=[];
        const add=(k,v)=>{if(v)candidates.push(k);};
        if(dial){
            add("tempo",is(/^(?:tempo|bpm|tempo slider|speed)$/));
            add("loopLength",is(/^loop (?:length|size)$/));
            add("phraseMeter",is(/^phrase (?:meter|position)$/));
            add("channel",is(/^(?:(?:deck |channel |line )?(?:volume|level|line fader|channel fader)|linefader|volume fader)$/));
            add("low",is(/^(?:eq[ -:]*)?(low|bass|lows)(?:[ -]eq)?$/));
            add("mid",is(/^(?:eq[ -:]*)?(mid|mids|middle)(?:[ -]eq)?$/));
            add("high",is(/^(?:eq[ -:]*)?(high|treble|highs)(?:[ -]eq)?$/));
            add("filter",is(/^(?:channel )?filter(?: knob)?$/));
            add("progress",is(/^(?:track position|playback position|playhead|seek|track progress|play position|song position|track time|progress)$/));
        }
        if(button){
            add("sync",is(/^(?:beat )?sync$/));
            add("phrase",is(/^phrase(?: sync)?$/));
            add("loop",is(/^(?:auto ?loop|loop on\/off|loop active|loop)$/));
            add("half",is(/^(?:halve loop|half loop length|loop half|loop ÷2)$/));
            add("double",is(/^(?:double loop length|loop double|loop ×2)$/));
            add("reloop",is(/^re-?loop$/));
            add("loopIn",is(/^loop in$/));
            add("loopOut",is(/^loop out$/));
            for(const n of loopSizes) {
                const labels=["loop "+n+" beats","loop "+n+" beat",n+" beat loop",n+" beats loop","auto loop "+n,"autoloop "+n,"loop "+n];
                add("loop"+n,words.some(v=>labels.includes(v) || v==="auto loop "+n+" beats"));
            }
            add("roll",is(/^(?:loop )?roll(?: .*)?$/));
            add("slice",is(/^(?:slice|slicer)(?: .*)?$/));
            add("slip",is(/^slip(?: mode)?$/));
            add("quantize",is(/^(?:quantize|quantise|snap to beat)$/));
            add("reverse",is(/^(?:reverse|censor|reverse playback)$/));
            add("pitch",is(/^pitch cue$/));
            add("lock",is(/^key lock$/));
            add("cueLoop",is(/^(?:cue loop|saved loop)(?: [1-8])?$/));
            add("trigger",is(/^pre-?trigger(?: mode)?$/));
            add("grid",is(/^(?:beat ?grid|edit beat ?grid)$/));
            add("matchKey",is(/^(?:match key|key match|key sync)$/));
            add("cue",is(/^(?:hot )?cue(?: point)?(?: [1-8])?$/));
            // Only explicit recall actions qualify. An unassigned hot cue can
            // write a new point, so a bare pad name is inventory only.
            for(let n=1;n<=8;n++){
                const cue=new RegExp("^(?:go to|jump to|recall) (?:hot )?cue(?: point)? "+n+"$");
                add("recall"+n,is(cue) && !e.labels.some(x=>/\b(set|save|delete|clear|empty|unassigned|edit)\b/i.test(x)));
            }
            const jump=words.find(v=>/^(?:beat )?jump (?:forward |backward |back |\+|-)(?:4|8|16|32|64) beats?$/.test(v));
            if(jump){
                const reverse=/back|minus|-/.test(jump);
                if(!words.some(w=>reverse?/forward|\+/.test(w):/back|minus|-/.test(w))){
                    add((reverse?"back":"jump")+jump.match(/\d+/)[0],true);
                }
            } else add("jump",is(/^(?:beat ?jump|skip (?:forward|backward))/));
            for(const effect of effectNames){
                add(effect,is(new RegExp("^(?:(?:fx [12])[: ]+)?"+effect+"(?: on/off)?$")));
            }
            add("fx",is(/^(?:fx(?: [12])?|effects?)$/));
            if(cy<y+.52*h && cy>y+.125*h && width<.40*w && !is(/cue|fx|loop/)){
                for(const section of sectionNames){
                    const word=section==="build"?"build[ -]?up":section;
                    add(section,is(new RegExp("^(?:song section[: ]+|section[: ]+)?"+word+"(?: [1-9])?$")));
                }
            }
        }
        if(candidates.length===1)found[candidates[0]][deck].push(e.id);
    }
    const controls={},counts={};
    for(const [k,byDeck] of Object.entries(found)){
        controls[k]=byDeck.map(a=>a.length===1?a[0]:-1);
        counts[k]=byDeck[0].length+byDeck[1].length;
    }
    return {controls,counts};
}
// The plain arrow is ONE native transition command. On this setup it
// also starts the incoming track. Never send a second Play with the arrow.
function chooseRoute(s) {
    if(s.confirmedSource!==true || s.confirmedIdle!==true)return "stop";
    return s.style==="cut" ? "cut" : "native";
}
// A position is a measured fraction travelled FROM the outgoing endpoint.
// A missing slider and a slider that stopped responding are different cases.
function nextFadeAction(s) {
    const {age,position,readable,incoming,deadline,finishAge}=s;
    if(!Number.isFinite(age)||age<0 || !Number.isFinite(deadline)||deadline<1 || deadline>14)return "abort";
    if(!readable || !Number.isFinite(position) || position<-.05 || position>1.05)return "abort";
    if(incoming!==true)return age>=4.5 ? "noPlayback" : "wait";
    if(position>=.985)return "landed";
    if(finishAge!=null){
        if(!Number.isFinite(finishAge)||finishAge<0)return "abort";
        return finishAge>=1.05?"stuck":"wait";
    }
    if(age>=deadline || (age>=1.35 && position<.025))return "finish";
    return "wait";
}
function ramp(a,b,p){const q=Math.min(1,Math.max(0,(p-a)/(b-a)));return q*q*(3-2*q);}
function performanceFrames(seconds,style) {
    if(!Number.isFinite(seconds)||seconds<1||seconds>16 || !["blend","drop","cut"].includes(style))throw new Error("Bad blend");
    const n=Math.ceil(20*seconds),drop=style==="drop";
    return Array.from({length:n+1},(_,i)=>{
        const t=i/n;
        const gain=drop ? .31*ramp(0,.61,t)+.69*ramp(.61,.81,t) : ramp(.02,.98,t);
        const incomingBass=drop ? .92*(1-ramp(.67,.74,t)):.74*(1-ramp(.46,.64,t));
        const outgoingBass=drop ? .89*ramp(.18,.64,t):.70*ramp(.32,.52,t);
        const sweep=(drop ? .32:.15)*ramp(.07,drop ? .69:.82,t);
        return [gain,outgoingBass,incomingBass,sweep,.19*(1-ramp(.15,.70,t)),.12*(1-ramp(.1,.47,t))];
    });
}
// Only use a tight sync window. Use short cuts for incompatible tempi instead
// of spending several seconds with two unrelated drum patterns playing.
function performanceTiming(bpm,other,requested,synced,style) {
    const valid=v=>Number.isFinite(v)&&v>=65&&v<=200;
    const measured=valid(bpm)&&valid(other);
    const diff=measured?Math.abs(other/bpm-1):null;
    const beats=style==="drop"?8:16;
    const tempoDuration=measured?beats*60/bpm:requested;
    let seconds=Math.min(11,Math.max(2,tempoDuration));
    if(!measured)seconds=style==="drop"?2.6:3.2;
    else if(diff>.095 || (!synced&&diff>.032))seconds=1.25;
    else if(!synced&&diff>.009)seconds=Math.min(2.3,seconds);
    // Native duration is controlled by djay. Give it extra time on
    // compatible tracks. End long clashes early with an endpoint shortcut.
    const deadline=!measured?5.5:seconds<=2.3?seconds:Math.min(12,seconds+1.4);
    return {seconds,deadline,syncEligible:measured && diff<=.075,beats};
}
function rescueDecision(s) {
    if(!s.authorized || s.expired || s.cancelled)return "release";
    if(s.pendingPause)return "isolateOnly";
    if(s.incoming===true && s.outgoing===true)return s.landed?"pauseOutgoing":"pauseIncoming";
    return "isolateOnly";
}

// Cross-check recorded values as well as session flags. A duplicate sample,
// a delayed endpoint, or a static track duration cannot certify a transfer.
function measuredTravel(path,samples) {
    if(!Array.isArray(path) || path.length!==samples.length+1 || path.length<4 ||
        path[0]>.05 || path.at(-1)<.985 || !samples.at(-1)?.incomingPlaying)return false;
    if(path.some((v,i)=>!Number.isFinite(v) || v<-.05 || v>1.05 || (i>0 && v<path[i-1]-.05)))return false;
    if(samples.some((r,i)=>!Number.isFinite(r.seconds) || r.seconds<=0 || r.travel!==path[i+1] ||
       (i>0 && r.seconds<=samples[i-1].seconds)))return false;
    const middle=samples.filter(row=>row.travel>.06 && row.travel<.94 && row.incomingPlaying===true);
    return middle.some((start,i)=>middle.slice(i+1).some(end=>
        end.travel-start.travel>=.08 && end.seconds-start.seconds>=.07));
}
function clockWindow(row,live,initial) {
    if(!row || !Number.isFinite(row.elapsed) || row.elapsed<1.45 || row.expectedMoving!==live ||
        !Array.isArray(row.readings) || !row.readings.length)return false;
    if(live)return row.readings.some(r=>clockProof(r.before,r.after,row.elapsed,false)==="moving" && Math.abs(r.after-r.before)>.001);
    return row.readings.every(r=>clockProof(r.before,r.after,row.elapsed,true)==="still") &&
        (initial || row.readings.some(r=>r.previouslyMoving===true));
}
function liveVerdict(s) {
    if(!s.completed || s.loaded!==3 || s.handoffs!==2 || s.paused!==true || s.dirty)return "FAILED";
    if(!Array.isArray(s.paths) || s.paths.length!==2 || s.verifiedCounters!==2 || !s.finalStill || !s.initialMotion)return "INCONCLUSIVE";
    if(!Array.isArray(s.loadDecks) || s.loadDecks.join(",")!=="1,2,1" || !Array.isArray(s.samples))return "INCONCLUSIVE";
    if(!Number.isInteger(s.probeID) || !Array.isArray(s.probeResponses) ||
        matchProbe(s.probeResponses).id!==s.probeID)return "INCONCLUSIVE";
    if(!Array.isArray(s.clockEvidence) || s.clockEvidence.length!==8)return "INCONCLUSIVE";
    for(const [index,active] of [1,2,1,0].entries()){
        for(const deck of [1,2]){
            const row=s.clockEvidence[index*2+deck-1];
            if(row?.deck!==deck || !clockWindow(row,deck===active,index===0))return "INCONCLUSIVE";
        }
    }
    for(const [side,path] of s.paths.entries()){
        const samples=s.samples.filter(row=>row.fromDeck===side+1);
        if(!measuredTravel(path,samples))return "INCONCLUSIVE";
    }
    return s.assisted ? "ASSISTED" : "PASS";
}

// Durations are estimates based on 4/4 time. Anchor the phrase to a moving
// playhead when possible, including a remaining-time counter after a seek.
function phrasePlan(s) {
    const {bpm,elapsed,available,preferred}=s;
    if(![elapsed,available,preferred].every(Number.isFinite) || elapsed<0 || available<=0 || preferred<=0)return null;
    const cap=Math.min(available,preferred-elapsed);
    if(!Number.isFinite(bpm) || bpm<65 || bpm>200 || cap<=0)return {delay:Math.max(0,cap),bars:0};
    for(const bars of [s.bars===16?16:8,4]){
        const phrase=bars*240/bpm;
        const boundary=Math.floor((elapsed+cap+.001)/phrase)*phrase;
        if(boundary>elapsed+.5)return {delay:boundary-elapsed,bars};
    }
    return {delay:Math.max(0,cap),bars:0};
}

// Favour a long, sparse blend for neighbouring keys, then break the pattern
// with a rhythmic repeat or a short bass exchange. Large clashes use a cut.
function technique(s) {
    const gap=s.bpm>0 && s.other>0 ? Math.abs(s.other/s.bpm-1) : null;
    const harmonic=harmony(s.key,s.nextKey);
    if(s.style!=="adaptive")return {style:s.style,bars:s.style==="blend"?16:8,accent:"standard"};
    if(gap!==null && gap>.095)return {style:"cut",bars:8,accent:"reset"};
    const peak=s.nextEnergy>s.energy && s.energy>0 || gap!==null && s.other>s.bpm*1.022;
    if(peak || harmonic>0 || s.index%4===3)return {style:"drop",bars:8,accent:"impact"};
    if(s.index%4===1)return {style:"drop",bars:8,accent:"repeat"};
    return {style:"blend",bars:16,accent:"layer"};
}
function seekDistance(before,after,elapsed,beats,bpm,direction) {
    if(![before,after,elapsed,beats,bpm,direction].every(Number.isFinite) ||
        before<0 || after<0 || elapsed<0 || elapsed>2 || ![1,-1].includes(direction) ||
        bpm<65 || bpm>200 || !jumpSizes.includes(Math.abs(beats)))return false;
    const displacement=(after-before)*direction-elapsed;
    const expected=beats*60/bpm;
    return Math.sign(displacement)===Math.sign(beats) && Math.abs(displacement)>1 &&
        Math.abs(displacement-expected)<=Math.min(1.02,Math.abs(expected)*.55);
}
function loopSequence(enabled,available,index,accent,budget) {
    if(!enabled || !Array.isArray(available) || !Number.isFinite(budget))return [];
    const sizes=loopSizes.filter(n=>available.includes(n) && n<=budget);
    const build=[4,2,1].every(n=>sizes.includes(n)) && budget>=8;
    if(build && (index%4===0 || accent==="repeat"))return ["loop4","loop2","loop1"];
    const long=sizes.filter(n=>n>=8);
    if(long.length && index%4===2)return ["loop"+long[Math.floor(index/4)%long.length]];
    if(sizes.includes(4))return ["loop4"];
    if(sizes.includes(2))return ["loop2"];
    if(sizes.includes(1))return ["loop1"];
    return long.length?["loop"+long[0]]:[];
}
function fillPlan(s) {
    if(!s.enabled || s.style!=="drop" || !Number.isFinite(s.bpm)||s.bpm<65||s.bpm>200)return [];
    const loops=loopSequence(s.loopOff,s.sizes ?? (s.pads?[1,2,4]:[]),s.index,s.accent,s.budget ?? 8);
    const effects=effectNames.filter(name=>s.effects?.includes(name) || (name==="echo" && s.echoOff));
    const fx=effects.length ? [effects[Math.floor(s.index/4)%effects.length]] : [];
    const jumps=(s.jumps ?? (s.jump4?["jump4"]:[])).filter(k=>/^(jump|back)(4|8|16|32|64)$/.test(k));
    const jump=jumps.length ? [jumps[Math.floor(s.index/4)%jumps.length]] : [];
    if(s.index%4===3 && jump.length)return jump;
    if(loops.length && (s.index%2===0 || s.accent==="repeat"))return loops;
    if(fx.length)return fx;
    if(jump.length && s.index%3===1)return jump;
    return loops;
}

if(typeof module!=="undefined")module.exports={measuredTravel,clockWindow,phrasePlan,technique,seekDistance,loopSequence,liveVerdict,fillPlan,nextFadeAction,performanceMap,chooseRoute,performanceFrames,performanceTiming,rescueDecision,clockProof,transportPlan,matchProbe,keyCurve,deckPlan,crossCurve,mixWindow,libraryNames,rankSet,musicKey,harmony};
