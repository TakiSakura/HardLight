const video=document.querySelector('video'),manualReset=$('reset').onclick,manualHint=$('hint').textContent;
const dist=(a,b)=>Math.hypot(a[0]-b[0],a[1]-b[1]),add=(a,b)=>[a[0]+b[0],a[1]+b[1]],mul=(a,t)=>a.map(x=>x*t);
let live=false,stream,worker,session=0,urls=[],busy=false,rafCam=0,debug=false,side=1,state,timeoutId;
const names=['Pinch with both hands','Lift and stretch','Change grip','Weave two cones','Roll and cross','Withdraw hand B','Balance on palm A','Crystal dismissed'];
const rules={pinch:.43,release:.60,lift:1.26,spread:.68,reopen:.59,close:.41,wide:3.05,near:1.32,cross:.12};
function fresh(){ignition=-1;state={i:0,hands:[],seen:[],pin:[false,false],start:null,pose:null,track:[],fps:0,msg:'Starting camera…',guide:'',timer:{}};p=0;twist=[0,0];active=0}
function stable(key,condition,ms,t){if(!condition){delete state.timer[key];return false}state.timer[key]??=t;return t-state.timer[key]>=ms}
function feature(raw,ar,old){
 let pts=raw.pts.map(v=>[(1-v.x)*ar,v.y]);
 // Keep the measured contacts separate from the points used for gesture decisions.
 const joints=pts;
 const measured=[pts[4],pts[8],pts[12],pts[20]];
 // Display-only filtering. No shared length, orientation, or centre drives the fingertips.
 const tips=[4,8].map((id,i)=>{
   const v=pts[id],prev=old?.tips?.[i];
   return prev?mix(prev,v,clamp(.58+dist(prev,v)*18,.58,1)):v
 });
 if(old)pts=pts.map((v,i)=>mix(old.pts[i],v,clamp(.39+dist(v,old.pts[i])*5,.39,.93)));
 let pt=i=>pts[i],palm=[0,5,9,13,17].reduce((x,i)=>add(x,mul(pt(i),.2)),[0,0]);
 let width=Math.max(.038,dist(pt(5),pt(17)),.77*dist(pt(0),pt(9)));
 let grab=mix(pt(4),pt(8),.5),gap=dist(pt(4),pt(8))/width;
 let oldCurl=[8,12,16,20].reduce((n,i)=>n+clamp((1.47-dist(pt(i),pt(0))/Math.max(.015,dist(pt(i-2),pt(0))))/.55),0)/4;
 // Estimate flexion in 3D. A foreshortened open palm can look closed in 2D.
 let xyz=raw.pts.map(v=>[ar*v.x,v.y,(v.z||0)*ar]);
 let flex=[8,12,16,20].map(i=>{
  let end=sub(xyz[i],xyz[i-2]),base=sub(xyz[i-2],xyz[i-3]);
  let cosine=end.reduce((a,v,k)=>a+v*base[k],0)/Math.max(.000001,Math.hypot(...end)*Math.hypot(...base));
  let ratio=Math.hypot(...sub(xyz[i],xyz[0]))/Math.max(.01,Math.hypot(...sub(xyz[i-2],xyz[0])));
  return .55*clamp((.58-cosine)/.84)+.45*clamp((1.2-ratio)/.26)
 }).sort((x,y)=>x-y);
 let curl=raw.pts[0].z==null?oldCurl:.4*flex[1]+.4*flex[2]+.2*flex[0];
 let ang=Math.atan2(pt(9)[1]-pt(0)[1],pt(9)[0]-pt(0)[0]);
 // Preserve the two-point grip for the original draw. The weave has its own three contacts.
 const tri=[4,12,20].map((id,j)=>{
   if(!j)return tips[0];
   const v=raw.pts[id],xy=[(1-v.x)*ar,v.y],last=old?.tri?.[j];
   return last?mix(last,xy,clamp(.58+dist(last,xy)*18,.58,1)):xy
 });
 const triDepth=[4,12,20].map((id,i)=>lerp(old?.triDepth?.[i]||0,clamp(-(raw.pts[id].z||0)*ar/width,-1,1),.55));
 const z0=(xyz[5][2]+xyz[9][2]+xyz[17][2])/3;
 const front=xyz.map(v=>(z0-v[2])/width);
 return {front,joints,measured,axial:wristFrame(xyz,old),pts,tips,tri,triDepth,palm,width,grab,gap,curl,ang,spread:clamp((gap-.26)/1.1),label:raw.label,score:raw.score,vel:old?sub(palm,old.palm):[0,0]}
}
const angleDiff=(a,b)=>Math.atan2(sin(a-b),cos(a-b));
function palmCenter(A,u){
 const knuckles=mix(mix(A.pts[5],A.pts[17],.5),mix(A.pts[9],A.pts[13],.5),.57);
 const anchor=mix(A.pts[0],knuckles,.73);
 return [anchor[0],anchor[1]-1.76*u]
}
// Exact underdamped spring response for a target held between camera measurements.
function turnSpring(s,key,target,dt,rate){
 const speed=key+'Speed',v=s[speed]||0,x=s[key]-target;
 const a=.70*rate,b=Math.sqrt(rate*rate-a*a),t=dt*.001,decay=Math.exp(-a*t);
 const c=cos(b*t),q=sin(b*t)/b;
 s[key]=target+decay*(x*c+(v+a*x)*q);
 s[speed]=decay*(v*c-(rate*rate*x+a*v)*q)
}
// After crossing is committed, only the captured rim geometry is needed to finish closing.
function advanceSeal(s,t){
 const q=clamp((t-s.sealAt)/s.sealMs);
 s.seal=.28*q+.72*ease(q);
 s.fold=lerp(s.fold0,1,s.seal);
}
// Lock the receiving hand by its pre-crossing identity, even when B is the last hand in view.
function receiver(raw,guess,ar,t){
 const s=state,prev=s.track[0],u=s.unit;
 // Once the handoff has finished, a wrist turning over can change the
 // classifier label for seconds. Associate by motion and palm geometry first.
 if(s.i===6){
   const gap=s.missing==null?0:t-s.missing;
   const size=clamp(prev.width,.82*u,1.75*u);
   const wrist=prev.joints[0];
   const expected=add(wrist,mul(prev.vel,gap>90?0:.52));
   const candidates=guess.map((g,j)=>{
     const dw=dist(g.joints[0],expected)/size;
     const dp=dist(g.palm,prev.palm)/size;
     const shape=Math.abs(Math.log(g.width/prev.width));
     const owner=g.label===s.owner&&g.score>.60;
     const near=gap<420&&dw<(gap>80?1.16:.83)&&dp<1.35&&shape<.92;
     const trusted=owner&&(dw<1.8||gap>180&&g.score>.84);
     return {j,ok:near||trusted,cost:.62*dw+.38*dp+.12*shape+(owner?0:.12)}
   }).filter(x=>x.ok).sort((a,b)=>a.cost-b.cost);
   if(!candidates.length||candidates[1]&&candidates[1].cost-candidates[0].cost<.22)return null;
   const {j,cost}=candidates[0];
   if(cost>1.45){
     const pos=guess[j].joints[0],candidate=s.reacquire;
     if(!candidate||dist(candidate.pos,pos)>.65*size||t-candidate.t>160){
       s.reacquire={pos,t};return null
     }
   }
   s.reacquire=null;
   return [feature(raw[j],ar,prev),null]
 }
 const ranked=guess.map((g,j)=>({j,g,d:dist(g.palm,add(prev.palm,mul(prev.vel,.55)))/u}))
  .filter(({g})=>g.label===s.owner&&g.score>.57).sort((a,b)=>a.d-b.d);
 if(!ranked.length||ranked[1]&&ranked[1].d-ranked[0].d<.55)return null;
 const {j,g,d}=ranked[0];
 if(d>2.2&&(s.missing==null||t-s.missing<170||g.score<.84||ranked.length!==1))return null;
 const A=feature(raw[j],ar,prev);

 if(raw.length===1){
   if(g.score<.76||!s.seal&&d>1.15)return null;
   return [A,null]
 }
 const other=raw[1-j];
 if(other.label===s.owner&&d>1.25)return null;
 return [A,feature(other,ar,s.track[1])]
}
function beginPass(s,A,B,center,t){
 const visible=s.contacts&&s.i===4?visiblePose(s):null;
 s.owner=s.labels?.[0]||s.approach?.[0]||A.label;
 s.i=5;s.seal=0;s.transfer=0;s.goal=0;s.crossB=B.palm;s.closest=dist(A.palm,B.palm)/s.unit;
 s.sealAt=t;s.sealMs=lerp(405,315,s.fold);
 s.fold0=s.fold;s.anchor=center;s.baseA=A.palm;s.lastPass=t;s.postRoll=0;
 s.hand=0;s.spin=0;s.bank=0;s.shrink=0;s.size=1;s.elapsed=0;s.landing=palmCenter(A,s.unit);
 s.anchorNow=center;s.soloSince=null;s.lastAngle=[A.ang,A.axial];s.angles=[0,0];
 lockPair(s,visible?[visible.A,visible.B]:[A,B],center)
}
function followPalm(s,A,B,t){
 const u=s.unit,dt=clamp(t-s.lastPass,0,76);s.lastPass=t;
 // Reacquire the supporting pose gradually after occlusion. Keep the single-hand wrist reference.
 if(s.resume){
   s.resume=false;s.rejoin=t;
   s.lastAngle=[A.ang,A.axial];
   s.spinSpeed=s.bankSpeed=0
 }
 const follow=ease((t-(s.rejoin??-1000))/210);
 const smooth=ms=>1-Math.exp(-dt/ms);
 if(s.i===5){
   let withdrawal=0;
   if(B){
     s.soloSince=null;
     const apart=dist(A.palm,B.palm)/u;
     s.closest=Math.min(apart,s.closest);
     // Withdraw B from the closest approach. Moving A alone cannot pull the piece onto B.
     const travel=dist(B.palm,s.crossB)/u;
     withdrawal=clamp((Math.min(travel,apart-s.closest+.13)-.08)/1.37);
     const extra=(angleDiff(A.axial,s.twistAtLock[0])-angleDiff(B.axial,s.twistAtLock[1]))/2;
     s.postRoll=lerp(s.postRoll,clamp(extra*.31,-.44,.44)*s.seal,smooth(90)*(1-s.hand))
   }else{
     // A short obstruction of B at the seam is not a release.
     s.soloSince??=t;
     if(t-s.soloSince>=(s.goal>.14?85:160)&&A.curl<.4)withdrawal=1
   }
   s.goal=Math.max(s.goal,Math.min(withdrawal,A.curl<.50?1:.76));
   s.transfer=Math.min(s.goal,s.transfer+dt/375);
   advanceSeal(s,t);
   s.hand=ease(s.transfer)*ease((s.seal-.24)/.67);
   s.anchorNow=mix(s.anchorNow,add(s.anchor,mul(sub(A.palm,s.baseA),.39)),.22+.78*follow);
   s.guide=s.seal<1?'Keep your hands crossed as the bases align. Open palm A and slowly withdraw B.':'Open palm A to hold the crystal. Slowly move B away.';
   if(stable('pass',s.seal===1&&s.transfer>=.98&&A.curl<.4,80,t)){
     s.i=6;s.transfer=1;s.hand=1;s.canGrab=A.curl<.32
   }
 }
 s.elapsed+=dt;
 // Keep the centre above the palm in screen space. Rotate both halves around this same pivot.

 s.size=lerp(s.size,clamp(A.width/u,.83,1.24),smooth(220)*s.hand);
 const target=palmCenter(A,s.size*u);
 target[1]-=.056*u*sin(s.elapsed*.0031)*s.hand;
 s.landing=mix(s.landing,target,smooth(lerp(155,30,follow)));
 // Unwrap angles across ±π so the solid never reverses at the wrist angle boundary.
 const angles=[A.ang,A.axial];
 // Let A settle into a supporting pose before fixing its neutral wrist orientation.
 const settle=Math.exp(-dt*(1-ease((s.transfer-.25)/.57))/125);
 const limit=lerp(dt*.0035,PI,follow*follow);
 const steps=angles.map((v,k)=>clamp(angleDiff(v,s.lastAngle[k]),-limit,limit));
 s.angles=steps.map((step,k)=>(s.angles[k]+step*(s.i===5?follow:1))*settle);
 s.lastAngle=steps.map((step,k)=>s.lastAngle[k]+step);
 const [turn,roll]=s.angles;
 turnSpring(s,'bank',-.84*Math.tanh(.73*turn),dt,21);
 turnSpring(s,'spin',2.5*Math.tanh((roll+.33*turn)/2.5),dt,17);
 if(s.i===6){
   if(stable('openPalm',A.curl<.32,90,t))s.canGrab=true;
   // Reject foreshortening when the palm faces upward. A fist needs both
   // bent joints and fingertips drawn in towards the base of the palm.
   const closed=[8,12,16,20].filter(i=>dist(A.joints[i],A.palm)<1.02*A.width).length;
   const squeeze=s.canGrab&&closed>=2?ease((A.curl-.40)/.53):0;
   s.shrink=lerp(s.shrink,squeeze,smooth(squeeze>.6?42:70));
   s.guide='Move or rotate hand A to guide the crystal. Close A into a fist to dismiss it.';
   if(stable('fist',s.canGrab&&closed>=3&&A.curl>.76,110,t)){
     s.extinction={time:performance.now(),center:A.palm,size:A.width};
     s.i=7;s.pose=null;s.guide='Crystal dismissed. Press Space to start again.';s.msg=s.guide;return update()
   }
 }
 p=4+s.fold+s.seal+s.hand;active=clamp(Math.ceil(p)-1,0,6);
 s.pose={A,B,center:s.landing};update()
}
function assign(raw,ar,t){
 const s=state,prev=s.track,guess=s.seen,cost=(v,u)=>.85*dist(v.joints[0],u.joints[0])/Math.max(.07,u.width)+dist(v.palm,add(u.palm,mul(u.vel,.55)))/Math.max(.07,u.width)+(u.label!==v.label?.95*Math.min(u.score,v.score):0);
 if(s.i>=5)return receiver(raw,guess,ar,t);
 if(guess.length!==2)return null;
 // A duplicate detection around one wrist cannot replace the far hand in a single frame.
 if(s.i>=3){
   const wrists=guess.map(g=>g.joints[0]),u=s.unit;
   const near=dist(...wrists)/u;
   if(near<.40||near<1.5&&dist(prev[0].joints[0],prev[1].joints[0])>3*u)return null;
   if(near<1.25&&guess[0].label===guess[1].label&&dist(guess[0].palm,guess[1].palm)<.85*u)return null;
 }
 if(s.i>0 && s.i<4 && !s.wide && s.labels && s.missing!=null && t-s.missing>175
  && guess[0].label!==guess[1].label && guess.every(g=>g.score>.60)){
   if(guess[0].label!==s.labels[0])raw.reverse();
   return raw.map(h=>feature(h,ar))
 }
 if(!prev.length||s.i===0&&!s.pin.some(Boolean)){
  if((guess[0].palm[0]-guess[1].palm[0])*side<0)raw.reverse()
 }else{
  let straight=cost(guess[0],prev[0])+cost(guess[1],prev[1]),rev=cost(guess[1],prev[0])+cost(guess[0],prev[1]);
  if(Math.abs(straight-rev)<.14&&dist(guess[0].palm,guess[1].palm)<1.2*s.unit)return null;
  if(rev<straight)raw.reverse()
 }
 return raw.map((g,i)=>feature(g,ar,prev[i]))
}
// The full-frame tracker owns hand identity and gesture decisions. A second,
// single-hand CPU tracker can recover a missing outer wrist without changing
// the main VIDEO model's region of interest or blocking the next capture.
let edgeTracker=null;
function stopEdgeTracker(){
 edgeTracker?.worker.terminate();
 edgeTracker=null
}
function initEdgeTracker(url,assets){
 stopEdgeTracker();
 if(typeof OffscreenCanvas==='undefined')return;
 try{
   const aux=new Worker(url);
   const tracker=edgeTracker={worker:aux,ready:false,busy:false,job:null};
   const disable=()=>{if(edgeTracker===tracker)stopEdgeTracker()};
   aux.onerror=aux.onmessageerror=disable;
   aux.onmessage=({data:d})=>{
     if(edgeTracker!==tracker)return;
     if(d.error){disable();return}
     if(d.ready){tracker.ready=true;return}
     const job=tracker.job;
     tracker.busy=false;tracker.job=null;
     if(job&&job.s===state&&job.s.missing===job.gap&&d.hands?.length===1){
       job.s.edgeResult={id:job.id,t:d.t,raw:restoreCrop(d.hands[0],job.left)}
     }
   };
   // Clone once at camera startup, before the main worker takes ownership.
   aux.postMessage({init:true,delegate:'CPU',single:true,...assets})
 }catch{stopEdgeTracker()}
}
function restoreCrop(raw,left){
 return {...raw,pts:raw.pts.map(p=>({...p,x:left+.45*p.x,z:(p.z||0)*.45}))}
}
function requestEdge(s,id,left,t){
 const e=edgeTracker;
 if(!e?.ready||e.busy)return;
 let frame;
 try{
   const h=540,w=Math.round(h*s.ar*.45);
   if(!e.canvas||e.canvas.width!==w){
     e.canvas=new OffscreenCanvas(w,h);
     e.ctx=e.canvas.getContext('2d',{alpha:false})
   }
   e.ctx.drawImage(video,video.videoWidth*left,0,video.videoWidth*.45,video.videoHeight,0,0,w,h);
   frame=e.canvas.transferToImageBitmap();
   e.job={s,id,left,gap:s.missing};e.busy=true;
   e.worker.postMessage({frame,t},[frame])
 }catch{frame?.close();stopEdgeTracker()}
}
function recoverEdge(s,id,t){
 const last=s.track[id],other=s.track[1-id],u=s.unit;
 const x=1-last.joints[0][0]/s.ar;
 const left=x<.35?0:x>.65?.55:null;
 if(left==null||Math.abs(last.palm[0]-other.palm[0])<3*u)return;
 const res=s.edgeResult;s.edgeResult=null;
 if(res&&res.id===id&&t>=res.t&&t-res.t<=80){
   const h=feature(res.raw,s.ar,last);
   const size=Math.max(u,last.width);
   // Handedness flips on a sideways palm. Validate by the wrist and
   // palm instead, and do not consume the same measurement twice.
   if(dist(h.joints[0],last.joints[0])<1.75*size&&dist(h.palm,other.palm)>2.6*u&&
      h.width>.48*size&&h.width<1.9*size){
     s.pose[id?'B':'A']=h;s.track[id]=h;s.edgeAt=t
   }
 }
 requestEdge(s,id,left,t)
}
function processHands(raw,ar,t){
 let s=state;s.ar=ar;s.seen=raw.map(h=>feature(h,ar));s.fps=s.prevT?.8*s.fps+.2*1000/Math.max(1,t-s.prevT):0;s.prevT=t;
 if(s.i===7){
   const ordered=s.seen.slice().sort((a,b)=>side*(b.palm[0]-a.palm[0]));
   const ok=ordered.map(h=>h.gap<.46);
   const together=ordered.length===2&&dist(ordered[0].grab,ordered[1].grab)<2.34*s.unit
     &&dist(ordered[0].joints[0],ordered[1].joints[0])>.42*s.unit;
   s.hands=[];s.restartPins=ok;
   s.msg=ordered.length!==2?'Bring both hands back into view and pinch again':!ok.every(Boolean)?'Pinch with '+(!ok[0]&&!ok[1]?'both hands':!ok[0]?'hand A':'hand B'):!together?'Bring the two pinches closer':'Hold both pinches to draw a thread';
   if(!stable('restart',together&&ok.every(Boolean),160,t))return update();
   // Consume the confirmed pinch once. Continue processing the same frame as a pull.
   const seen=s.seen;fresh();s=state;s.pendingPaint=true;s.seen=seen;s.ar=ar;s.prevT=t;
   s.i=1;s.track=ordered;s.pin=[true,true];s.unit=(ordered[0].width+ordered[1].width)/2;
   s.start=(ordered[1].grab[1]-ordered[0].grab[1])/s.unit;
 }
 let pair=assign(raw.slice(),ar,t);
 if(!pair){s.timer={};s.rolledAt=null;s.soloSince=null;s.missing??=t;
 if(s.i===5){
   // Never advance the actual handoff without A. The sealed object waits at its last anchor.
   advanceSeal(s,t);
   p=4+s.fold+s.seal+s.hand
 }
 // Keep a sealed object at its last anchor through a tracking dropout.
 // Only a confirmed squeeze or reset should remove a held crystal.
 if(s.i>=5)s.hide=false;
 if(s.i===6&&s.shrink>0&&t-s.missing>90){
   // An interrupted squeeze is not a completed fist.
   s.shrink*=Math.exp(-clamp(t-s.lastPass,0,60)/60);
   s.lastPass=t
 }
 if(s.pose && s.i>=1 && s.i<=4){
   const age=t-s.missing;
   // Keep following the visible side through a short partial occlusion.
   // Neither side can advance the fold on its own.
   const weaving=s.i>=3;
   const split=weaving&&dist(s.track[0].palm,s.track[1].palm)>3*s.unit;
   const hold=split&&raw.length===1?760:360;
   if((age<hold||split&&t-s.edgeAt<90) && raw.length===1 && (s.i<4||split)){
     const q=s.seen[0], ds=s.track.map(v=>dist(q.palm,v.palm)),id=ds[0]<ds[1]?0:1;
     if(ds[id]<s.unit*1.6 && ds[1-id]-ds[id]>s.unit){
       const h=feature(raw[0],ar,s.track[id]);
       s.pose[id?'B':'A']=h;s.track[id]=h;
       if(split)recoverEdge(s,1-id,t);
     }
   }
   s.hide=age>=hold&&!(split&&raw.length===1&&t-s.edgeAt<90)
 }
 if(s.i===0){s.track=[];s.pin=[false,false]}
 s.hands=[];
 // The recovered pose is display-only. The paired path below must still
 // see two independent full-frame measurements to advance the gesture.
 if((s.i===3||s.i===4)&&raw.length===1&&t-s.edgeAt<70){
   s.hands=[s.pose.A,s.pose.B];s.msg='';return update()
 }
 s.msg=s.i===4?'Fingers hidden · Stagger your hands slightly':s.i===0?'Keep both hands and wrists in view':s.i>=6?(t-s.missing<220?'Use palm A to steer':'Paused · Bring hand A back into position'):s.i===5?(s.seal<1?'Joining the cones…':'Crystal sealed · Bring open palm A into view'):s.i<=2?'Raise both hands slightly to show your wrists':'Move one hand forward to reveal your fingertips';return update()}
 // Before the first full pull, restore roles only after sustained label and wrist evidence.
 if(s.i>0&&s.i<=3&&!s.wide&&s.labels&&stable('restore',pair[0].label===s.labels[1]&&pair[1].label===s.labels[0]&&pair.every(h=>h.score>.65)&&(pair[1].palm[0]-pair[0].palm[0])*side>s.unit,130,t)){
   pair.reverse();s.contacts=null;
   if(s.i===3){s.roll.reverse();s.d0=0;s.peak=0}
   s.pin.reverse();s.touched?.reverse();delete s.timer.restore;
 }
 let [A,B]=pair;
 if(s.i>=5&&s.missing!=null&&t-s.missing>105)s.resume=true;
 s.edgeResult=null;s.edgeAt=undefined;
 s.hide=false;s.track=B?pair:[A,s.track[1]];s.hands=pair;s.missing=null;s.msg='';s.timer.visible??=t;
 if(A&&s.i<3)s.unit=s.unit?lerp(s.unit,(A.width+B.width)/2,.12):(A.width+B.width)/2;
 const u=s.unit;
 if(A&&s.i<2&&A.label!==B.label&&Math.min(A.score,B.score)>.74){
   s.votes=(s.votes||0)+(A.label==='Right'?1:-1);
   if(Math.abs(s.votes)>=2)s.labels=s.votes>0?['Right','Left']:['Left','Right'];
 }
 if(s.i>=5)return followPalm(s,A,B,t);
 pair.forEach((v,i)=>{const limit=s.i>=2?(s.pin[i]?.69:.48):(s.pin[i]?rules.release:rules.pinch);
   s.pin[i]=v.gap<limit;if(s.pin[i])s.seen[i].pin=true});
 let [a,b]=pair.map(v=>v.grab),height=(b[1]-a[1])/u,sep=dist(a,b)/u,span=(a[0]-b[0])*side/u;
 const both=s.pin.every(Boolean),center=mix(a,b,.5);
 if(s.i===0){
  s.guide='Hold both hands at chest level. Pinch each thumb and index finger together, about a palm width apart.';
  const tight=both&&pair.every(h=>h.gap<.47)&&sep<2.35&&span>-.25;
  if(stable('start',tight,100,t)){s.i=1;s.start=height;s.guide='Keep both hands pinched and lift A.'}
  else return update()
 }
 // The fingertip span responds immediately. The filtered gap rejects small tracking noise.
 // A broken tip chain must not turn one bad measurement into a new face.
 const gripSize=s.i<=2?contactSize(B,u):0;
 const validGrip=gripSize&&plausibleGripTip(B.joints,0,gripSize)&&plausibleGripTip(B.joints,1,gripSize);
 const aperture=dist(B.measured[0],B.measured[1])/Math.max(B.width,.80*u);
 if(s.i===1){
   const lifted=height>=Math.max(rules.lift,s.start+.34);
   const held=s.pin[0]&&A.gap<rules.release;
   s.guide=!held?'Keep hand A pinched.':!lifted?'Keep both hands pinched. Raise A and keep B low.':
     'Keep A pinched. Spread the thumb and index finger of B to open a triangle.';
   s.width=0;s.reach=Math.max(s.reach||0,height);
   if(lifted&&held&&validGrip&&aperture>=rules.spread&&B.gap>rules.close){
     s.i=2;s.touched=[0,0];s.face=true
   }
 }
 if(s.i===2){
  s.guide=height<.9&&sep>2?'Pull sideways or diagonally, or move just one bottom corner. Bring your hands together, pinch, then pull apart.':'The thumb and index finger of B control the bottom corners. Bring both hands together and pinch again to change grip.';
  // Hysteresis is spatial. A deliberate reopening never waits for another timer.
  const drawing=sep>rules.near||height>.45;
  // When both grips meet, overlap can inflate the apparent fingertip gap.
  // Collapse the rim only. The two-hand confirmation below still owns the handoff.
  const meeting=sep<.65&&A.gap<rules.release&&B.gap<.70&&aperture<.70;
  if(validGrip&&(aperture<=rules.close||meeting))s.face=false;
  else if(validGrip&&!s.face&&drawing&&aperture>=rules.reopen&&A.gap<.69)s.face=true;
  s.width=s.face?clamp((dist(...B.tips)/u-.35)/1.42):0;
  if(!s.face&&sep>rules.near)s.guide='Keep A pinched and spread the thumb and index finger of B to reopen the triangle. Pinch close together to change grip.';
  if(height>.45)s.reach=Math.max(s.reach,height);
  pair.forEach((v,i)=>{if(s.pin[i]&&sep<1.8)s.touched[i]=t});
  // In a close regrip one fingertip can obscure its partner. Accept it only
  // with one firm pinch, two separate wrists and sustained contact.
  const touching=sep<.40&&dist(A.joints[0],B.joints[0])>1.05*u&&
    Math.min(A.gap,B.gap)<.36&&Math.max(A.gap,B.gap)<.60;
  if(stable('touching',touching,125,t)||stable('link',sep<rules.near&&Math.min(...s.touched)>t-600&&Math.min(...s.touched)>0,85,t)){
    s.i=3;s.d0=clamp((A.tri.reduce((x,v,i)=>x+v[0]-B.tri[i][0],0))*side/(3*u),0,1.3);s.peak=s.d0;s.roll=pair.map(v=>v.ang);s.wide=false;s.width=0
  }
 }
 if(s.i===3||s.i===4){
  // The pulling axis is derived from the three control points on each hand.
  const baseX=h=>h.tri.reduce((sum,v)=>sum+v[0],0)/3;
  const pull=(baseX(A)-baseX(B))*side/u;
  s.peak=Math.max(s.peak,pull);
  if(pull>rules.wide&&A.label!==B.label&&A.score>.65&&B.score>.65)s.approach=[A.label,B.label];
  let palmSpan=(A.palm[0]-B.palm[0])*side/u;
  s.palmPeak=Math.max(s.palmPeak||0,palmSpan);
  if(stable('wide',pull>=rules.wide,100,t))s.wide=true;
  let tipReturn=clamp((s.peak-pull)/Math.max(.4,s.peak-s.d0));
  let palmReturn=clamp((s.palmPeak-palmSpan)/Math.max(.5,s.palmPeak-1.55));
  // After a very wide stretch, merely turning the palms sideways can
  // shorten the projected span. Wait for a real approach before folding.
  const size=clamp((A.width+B.width)/2,u,1.55*u);
  const approach=1-ease((palmSpan*u/size-3.4)/4.1);
  const r=Math.min(.48*tipReturn+.52*palmReturn,approach);
  s.recover=r;
  if(s.wide)senseTurn(s,pair,t,r);
  else{s.fold=0;s.rollPower=0}
  s.guide='Pull apart with palms facing the camera. Spread your thumbs, middle fingers and little fingers to form two cones.';
  // A roll can precede the actual crossing. Retain it for a short, continuous return.
  if(r<.4||!s.wide)s.rolledAt=null;
  else if(s.rollPower>.32)s.rolledAt=t;
  const turned=s.rollPower>.19||s.rolledAt!=null&&t-s.rolledAt<450;
  s.i=s.wide&&(s.i===4?r>.27&&(s.rollPower>.06||turned):r>.38&&s.rollPower>.12)?4:3;
  if(s.i===3&&s.wide){s.flips=[0,0];s.fold=0}
  s.open=clamp((pull-s.d0)/Math.max(1,rules.wide-s.d0));

  if(s.wide)s.guide=s.i===3?'Your thumb, middle finger and little finger each control an edge. Roll your wrists inward one at a time, then draw your hands toward your chest.':'Keep rolling your wrists and cross your hands at chest level. Pull apart before they overlap to undo the fold.';
  if(s.i===4){
   const crossed=palmSpan < -rules.cross&&Math.abs(a[1]-b[1])<1.65*u;
   const overlaps=[8,12,16].map(i=>(B.pts[i][0]-A.pts[i][0])*side/u);
   // With deeply crossed fingers, the thumb-index midpoints may still be slightly apart.
   const converged=palmSpan<1.65&&span<.65&&Math.abs(a[1]-b[1])<u&&r>.94&&s.rollPower>.46;
   const settled=stable('converged',converged,125,t);
   const interwoven=converged&&overlaps.filter(v=>v>.44).length>=2;
   const fingerCross=overlaps.filter(v=>v>.30).length>=2
     && Math.abs(A.grab[1]-B.grab[1])<1.32*u && palmSpan<2.12 && span<(interwoven?.55:.16) && tipReturn>.88;
   s.fingers=fingerCross;
   // A sustained approach followed by a deep, independently identified crossing can fall
   // between two slow camera samples. No amount of time near each other alone is enough.
   const deep=settled&&interwoven&&fingerCross&&A.label!==B.label&&Math.min(A.score,B.score)>.75;
   // Confirm partial interleaving even if one fingertip is hidden. Wrist identity,
   // two converging fingers and a deliberate roll are all required.
   const distinct=A.label!==B.label&&Math.min(A.score,B.score)>.77;
   const overlapsNow=[8,12,16].map(i=>(B.joints[i][0]-A.joints[i][0])*side/u);
   const reachScale=clamp((A.width+B.width)/(2*u),1,1.30);
   const aligned=distinct&&palmSpan<2.12*reachScale&&Math.abs(span)<.48&&r>.88&&s.rollPower>.42&&
     Math.abs(a[1]-b[1])<1.05*u&&overlapsNow.filter(x=>x>.10).length>=2;
   const engaged=stable('aligned',aligned,130,t);
   s.crossHint=!turned?'Roll both wrists inward':r<.78?'Bring your hands toward the center':
     aligned||fingerCross?'Hold the cross as the cones seal':Math.abs(a[1]-b[1])>u?'Level your hands':'Overlap your fingertips a little more';
   s.guide=s.crossHint;
   if(engaged||deep||stable('cross',(fingerCross||crossed&&span<.1)&&r>.78&&turned,95,t)){
    beginPass(s,A,B,center,t);
    return followPalm(s,A,B,t)
   }else if((crossed||fingerCross)&&!turned)s.guide='Keep your hands crossed and turn one wrist to finish the fold.'
  }else{delete s.timer.cross;delete s.timer.converged;delete s.timer.aligned}
 }
 let stage=s.i;
 p=stage<=2?(height<1&&stage===1?clamp(height):1+s.width):
 stage===3?3+s.open:4+s.fold;
 active=clamp(Math.ceil(p)-1,0,6);
 s.pose={A,B,a,b,center};
 update()
}
function mapped(pt){let f=Math.min(W/state.ar,H);return [W/2+(pt[0]-state.ar/2)*f,H/2+(pt[1]-.5)*f]}
function world(pt){let [x,y]=mapped(pt);return [(x-W/2)/scale,(H*.51-y)/scale,0]}
function tracked(){
 let s=state,{A,B}=visiblePose(s);
 if(s.i<=2){
   const top=world(A.pinPoint||mix(...A.tips,.5));
   const rim=B.tips.map(world),mid=B.pinPoint?world(B.pinPoint):mix(...rim,.5);
   // A pull always has exactly two visible vertices, even on an uncertain frame.

   const open=s.i===2&&s.face?1:0;
   const ends=rim.map(point=>mix(mid,point,open));
   return {fans:ends.map(q=>[top,q,mix(q,mid,1/3),mix(q,mid,2/3),mid]),handles:open?[top,...ends]:[top,mid],hold:0}
 }
 return guidedCones(s.i<=4?{...s,pose:{A,B}}:s)
}
function drawGrips(fans){
 const labels=['Thumb','Middle','Pinky'];
 const occupied=[];
 fans.forEach((fan,k)=>{
   const color=k?'#dfdaff':'#afffff';
   const row=fan.slice(1,4).map(rotate).map(project);
   const mid=mul(add(add(row[0],row[1]),row[2]),1/3);
   row.forEach(([x,y],j)=>{
     if(mode===0)glassPoint([x,y],2.05);
     else{circle(x,y,4,'#092031',true);circle(x,y,2.7,color,true)}
     if(!marks)return;
     const name=(k?'B ':'A ')+labels[j];
     const dir=Math.atan2(y-mid[1],x-mid[0]);
     let X,Y;
     for(const off of [0,.85,-.85,1.6,-1.6,2.4,-2.4,3.14]){
       X=clamp(x+cos(dir+off)*52,36,W-36);
       Y=clamp(y+sin(dir+off)*32,16,H-16);
       if(!occupied.some(([u,v])=>Math.abs(X-u)<68&&Math.abs(Y-v)<24)&&!row.some(([u,v])=>Math.abs(X-u)<30&&Math.abs(Y-v)<14))break
     }
     occupied.push([X,Y]);
     line([x,y],[X,Y],color,.9);ctx.fillStyle='#09192fed';ctx.fillRect(X-32,Y-10,64,20);textAt(name,X,Y,color,12)
   });
 });
}
function add3(a,b){return a.map((x,i)=>x+b[i])}
const links=[[0,1,2,3,4],[0,5,6,7,8],[5,9,10,11,12],[9,13,14,15,16],[13,17,18,19,20],[17,0]];
function skeleton(){
 let s=state;if(!debug&&s.i!==0)return;
 const pose=s.contacts&&s.pose&&s.i<=4?visiblePose(s):null;
 let list=s.hands.length?(pose?[pose.A,pose.B]:s.hands):s.seen;
 list.forEach((v,i)=>{
 if(!v)return;
 let pts=v.pts.map(mapped);if(s.i>=1&&s.i<=4){pts[4]=mapped(v.tips[0]);pts[8]=mapped(v.tips[1]);if(s.i>=3){pts[12]=mapped(v.tri[1]);pts[20]=mapped(v.tri[2])}}let c=s.hands.length?(i?'#bcafff':'#68efff'):'#ffffff';
 if(debug)for(let chain of links)for(let j=1;j<chain.length;j++)line(pts[chain[j-1]],pts[chain[j]],c+'94',1.6);
 if(debug)pts.forEach(([x,y],j)=>circle(x,y,(s.i===3||s.i===4?[4,12,20]:[4,8]).includes(j)?4:2,c,true));
 if(s.hands.length){let [x,y]=pts[0];circle(x,y,11,'#0d182b',true);textAt(i?'B':'A',x,y,c,13)}
 })
}
function camUI(){
 let s=state;
 const now=performance.now();
 if(s.pendingPaint&&s.uiStage===s.i&&now-s.uiTime<50)return;
 s.uiTime=now;s.uiStage=s.i;
 $('title').textContent=names[s.i];$('note').textContent=s.msg||s.guide;
 $('readout').textContent=s.i===7?'Done':s.hands.filter(Boolean).length?'Tracking':s.i>=5?'Waiting for A':'Waiting for both hands';
 $('hint').textContent=s.msg||(s.i===7?'Press Space to try again':s.i===6?'Use palm A to steer':s.i===5?(s.seal<1?'Aligning bases · Slowly withdraw B':'Sealed · Hold on palm A'):s.i===4?s.crossHint:s.i===3?'Two cones · Thumb + middle finger + pinky':s.i===1||s.i===2&&!s.face?'Pinch A · Pinch B':s.i===2?'Pinch A · Thumb + index finger of B':'A pulls · B stretches');
 $('count').textContent=s.seen.length+(s.seen.length===1?' hand':' hands');
 $('progress').textContent=(s.i+1)+' / 8';
 [...$('guide').children].forEach((node,i)=>node.className=s.i===i?'current':s.i>i?'done':'');
 const f=[s.pin.filter(Boolean).length/2,clamp((s.reach||0)/rules.lift)*.55+.45*(s.width||0),s.i===2&&s.pose?1-clamp(dist(s.pose.a,s.pose.b)/(s.unit*3)):0,s.wide?1:s.open||0,s.fold||0,s.transfer||0,1-(s.shrink||0),1][s.i];
 $('wrists').hidden=!(s.wide&&s.i<=5);
 if(!$('wrists').hidden)for(const k of [0,1]){
   const value=Math.round(100*(s.i===5?lerp(s.flips[k],1,s.seal):s.flips[k]));
   $('roll'+k).style.width=value+'%';$('val'+k).textContent=value+'%';
 }
 $('meter').firstChild.style.width=(f*100)+'%';
 $('metrics').textContent=s.i===7?'Pinch both hands at chest level to start again.':s.hands.length?s.hands.map((v,i)=>v?(i?'B':'A')+' · '+(s.i<=1?(s.pin[i]?'pinched':'open'):v.curl>.82?'fist':v.gap<.48?'pinched':'spread'):'').filter(Boolean).join(' · ')+(s.i===3&&s.wide?' · Fully extended':s.i===4?' · Fold '+Math.round(s.fold*100)+'%':s.i===5?(s.seal<1?' · Seal '+Math.round(s.seal*100):' · Transfer '+Math.round(s.hand*100))+'%':''):'Keep your fingers clearly visible against the background.';
}
$('guide').innerHTML=names.map((n,i)=>'<div><small>0'+(i+1)+'</small>'+n+'</div>').join('');
$('reset').onclick=()=>{if(live){fresh();state.msg='Bring both hands into view and pinch again.';update()}else manualReset()};
$('bones').onclick=()=>{debug=!debug;$('bones').classList.toggle('on',debug);draw()};
$('swap').onclick=()=>{side*=-1;$('livePanel').querySelector('p').textContent='Start with A on the '+(side===1?'right':'left')+' and B on the opposite side. Pinch again after swapping. A holds the finished crystal.';$('reset').click()};
function clean(){
 stopEdgeTracker();session++;clearTimeout(timeoutId);
 if(videoCallback!=null)video.cancelVideoFrameCallback?.(videoCallback);
 videoCallback=null;cancelAnimationFrame(paintId);paintId=0;
 cancelAnimationFrame(rafCam);worker?.terminate();worker=null;
 stream?.getTracks().forEach(t=>t.stop());stream=null;video.srcObject=null;urls.forEach(u=>URL.revokeObjectURL(u));urls=[];busy=false
}
let saved;
function stopCam(error=''){
 clean();live=false;document.body.classList.remove('live');$('camera').textContent='Start camera';$('hint').textContent=manualHint;
 if(saved){({p,active,twist,marks,yaw,pitch,zoom}=saved);$('labels').classList.toggle('on',marks);setMode(saved.mode)}
 $('msg').hidden=!error;$('msg').textContent=error;update()
}
function decode(id){const src=$(id).textContent.trim();if(Uint8Array.fromBase64)return Uint8Array.fromBase64(src);let b=atob(src),bytes=new Uint8Array(b.length);for(let i=0;i<b.length;i++)bytes[i]=b.charCodeAt(i);return bytes}
function asset(id,type='text/javascript'){let url=URL.createObjectURL(new Blob([decode(id)],{type}));urls.push(url);return url}
let backend;
function watchWorker(id,target,ms){
 clearTimeout(timeoutId);
 timeoutId=setTimeout(()=>{
   if(id===session&&worker===target)target.onerror({message:'Tracking timed out'})
 },ms)
}
function launchModel(id,pump,delegate){
 backend=delegate;
 busy=true;
 $('engine').textContent=delegate==='GPU'?'Loading GPU…':'GPU unavailable. Switching to CPU…';
 const workerUrl=asset('worker'),target=worker=new Worker(workerUrl);
 const current=()=>id===session&&worker===target;
 function fail(message){
   if(!current())return;
   clearTimeout(timeoutId);
   target.terminate();worker=null;
   if(delegate==='GPU'){
     clearRatesForRetry();
     try{launchModel(id,pump,'CPU')}catch(e){stopCam('Could not start CPU tracking: '+e.message)}
   }else stopCam('Local tracking failed: '+message)
 }
 function clearRatesForRetry(){
   perfCounts.detect=perfCounts.latency=perfCounts.lag=0;
   $('fps-detect').textContent='—'
 }
 target.onerror=e=>fail(e.message);
 target.onmessageerror=()=>fail('Could not read tracking results');
 target.onmessage=({data:d})=>{
   if(!current())return;
   clearTimeout(timeoutId);
   if(d.error){fail(d.error);return}
   busy=false;
   if(d.ready){
     $('engine').textContent=delegate+' · Waiting for video';
     pump();return
   }
   const elapsed=performance.now()-d.t;
   const observed=performance.now()-perfCounts.sampledAt;
   const lag=clamp(observed,0,80);
   perfCounts.returnedAt=performance.now();
   perfCounts.lag+=observed;
   state.latency=state.latency==null?lag:lerp(state.latency,lag,.3);
   tuneAnalysis(elapsed,d.hands.length);
   perfCounts.latency+=elapsed;
   perfCounts.detect++;
   pump();
   ingest(d.hands,video.videoWidth/video.videoHeight,d.t)
 };
 const assets={task:decode('task'),loader:decode('loader'),bundle:decode('bundle'),wasm:decode('wasm')};
 initEdgeTracker(workerUrl,assets);
 target.postMessage({init:true,delegate,...assets},Object.values(assets).map(v=>v.buffer));
 watchWorker(id,target,20000)
}
async function startCam(device){
 if(!live)saved={p,active,twist,marks,yaw,pitch,zoom,mode};
 clean();clearRates();let id=session;live=true;playing=false;drag=null;fresh();$('msg').hidden=true;
 document.body.classList.add('live');$('camera').textContent='Stop camera';marks=false;$('labels').classList.remove('on');yaw=pitch=0;zoom=1;mode=0;setMode(0);update();
 try{
 if(!navigator.mediaDevices?.getUserMedia)throw Error('Camera access is unavailable. Open this page in a recent browser using HTTPS or localhost.');
 let input=await openVideo(device,id);
 if(id!==session){input.getTracks().forEach(t=>t.stop());return}
 stream=input;video.srcObject=stream;let track=stream.getVideoTracks()[0];track.onended=()=>{if(id===session)stopCam('Camera disconnected. Check the connection and try again.')};
 await video.play();if(id!==session)return;
 const settings=track.getSettings?.()||{};
 const hz=settings.frameRate;
 $('format').textContent=video.videoWidth+' × '+video.videoHeight+(hz?'  ·  '+(+hz.toFixed(1))+' fps':'  ·  Auto frame rate');
 const devices=await videoInputs();if(id!==session)return;
 $('device').replaceChildren(...devices.map((v,i)=>new Option(v.label||'Camera '+(i+1),v.deviceId)));
 $('device').hidden=devices.length<2;
 $('device').value=settings.deviceId||device||devices[0]?.deviceId||'';
 state.msg='Loading the hand tracking model locally…';update();
 const pump=sampleCamera(id);
 launchModel(id,pump,'GPU');
 }catch(e){if(id===session)stopCam(({NotAllowedError:'Camera access denied. Allow access in your browser and system settings, then try again.',NotFoundError:'No camera found. Connect a camera and try again.',NotReadableError:'Camera busy or unavailable. Close other camera apps and try again.'})[e.name]||e.message)}
}
$('camera').onclick=()=>live?stopCam():startCam();$('device').onchange=e=>startCam(e.target.value);
$('msg').onclick=()=>$('msg').hidden=true;
window.addEventListener('pagehide',()=>{if(live)stopCam()});

function maskArm(){
 const s=state;
 if(!$('mask').checked||s.i<4||s.i>5||!s.pose?.B)return;
 const B=s.pose.B,w=mapped(B.pts[0]),m=mapped(B.pts[9]),v=sub(w,m),len=Math.max(1,Math.hypot(...v));
 const size=B.width*Math.min(W/s.ar,H),end=add(w,mul(v,2.65*size/len));
 ctx.save();ctx.globalCompositeOperation='destination-out';ctx.globalAlpha=ease((s.fold-.25)/.5)*(1-ease((s.transfer||0)*2.8));
 ctx.lineCap='round';line(w,end,'#000',size*.79);
 ctx.beginPath();for(let i of [0,1,5,9,13,17])ctx.lineTo(...mapped(B.pts[i]));ctx.closePath();ctx.fillStyle='#000';ctx.fill();
 ctx.restore()
}
$('mask').onchange=$('fingerMask').onchange=draw;

// Render one membrane to avoid internal seams, including when its winding reverses.
function drawMembrane(){
 const [top,thumb,index=thumb]=tracked().handles.map(project);
 const mid=mix(thumb,index,.5),span=dist(thumb,index);
 if(mode===0)glassSheet(top,thumb,index);
 else{
   ctx.save();ctx.lineCap='round';ctx.lineJoin='round';
   if(span>1&&mode!==2){
     const grad=gradient(top,mid,[[0,'#269dbb'],[.5,'#42bbdc'],[1,'#84daec']]);
     facetPath(top,thumb,index);ctx.fillStyle=grad;ctx.fill()
   }
   const all=span>1?[top,thumb,index,top]:[top,mid];
   ctx.beginPath();all.forEach(([x,y])=>ctx.lineTo(x,y));
   ctx.strokeStyle='#a9faff';ctx.lineWidth=1.5;ctx.stroke();ctx.restore()
 }
 skeleton();
 const dots=span>1?[top,thumb,index]:[top,mid];
 dots.forEach(([x,y],i)=>{
   const tint=i?'#e1cbff':'#adffff';
   if(mode===0)glassPoint([x,y],2.2);
   else{circle(x,y,3.4,'#15355a',true);circle(x,y,2.3,tint,true)}
   if(!marks)return;
   const label=i===0?'A pinch':span<=1?'B pinch':i===1?'Thumb':'Index';
   const dir=i===0?0:Math.sign(x-mid[0])||(i===1?-1:1);
   const X=clamp(x+dir*38,32,W-32),Y=clamp(y+(i===0?-26:16),12,H-12);
   line([x,y],[X,Y],tint,1);ctx.fillStyle='#0c1c32ed';ctx.fillRect(X-28,Y-11,56,22);textAt(label,X,Y,tint,12)
 })
}

// All rotations are in radians. The forearm axis is approximated by wrist → middle MCP.
// The cross-palm vector is projected off that axis to distinguish a roll from an in-plane turn.
const dot3=(v,w)=>v[0]*w[0]+v[1]*w[1]+v[2]*w[2],norm=v=>Math.hypot(...v);
function dir(v,fallback=[1,0,0]){const len=norm(v);return len>1e-7?mul(v,1/len):fallback}
function wristFrame(xyz,old){
 const forward=dir(sub(xyz[9],xyz[0])),across=sub(xyz[5],xyz[17]);
 const front=dir(cross(forward,[0,0,1])),depth=cross(forward,front);
 const raw=Math.atan2(dot3(across,depth),dot3(across,front));
 if(!old)return raw;
 const weight=clamp((Math.hypot(...forward.slice(0,2))-.13)/.46);
 return old.axial+weight*clamp(angleDiff(raw,old.axial)*.54,-.58,.58)
}
function senseTurn(s,pair,t,r){
 if(!s.neutral){
   s.neutral=pair.map(h=>[h.ang,h.axial]);s.flips=[0,0];s.torsion=[0,0];s.turns=[0,0];s.lastRoll=t
 }
 let dt=clamp(t-s.lastRoll,10,80);s.lastRoll=t;
 const filter=1-Math.exp(-dt/60);
 let reach=ease((r-.30)/.63);
 pair.forEach((h,k)=>{
   const sign=(k?-1:1)*side;
   const inPlane=angleDiff(s.neutral[k][0],h.ang)*sign;
   const around=(h.axial-s.neutral[k][1])*sign;
   const inward=clamp((inPlane-.055)/.94),outward=clamp((-inPlane-.09)/1.15);
   const axial=clamp((Math.abs(around)-.12)/1.25);
   const power=clamp(Math.hypot(inward+.67*outward,axial));
   s.turns[k]=lerp(s.turns[k],power,filter);
   s.torsion[k]=lerp(s.torsion[k],clamp(around*.55+inPlane*.36,-1.23,1.23),filter);
   // Wrist A may lead B or vice versa. Translating both hands alone cannot seal them.
   const target=reach*(.44+.56*s.turns[k]);
   s.flips[k]=lerp(s.flips[k],target,filter);
 });
 s.rollPower=(s.turns[0]+s.turns[1])/2;
 const release=ease((r-.30)/.25)*ease((s.rollPower-.09)/.19);
 s.flips=s.flips.map(f=>f*release);
 s.fold=(s.flips[0]+s.flips[1])/2;
}
// Rodrigues rotation, with the axis fixed while a pair of rims mates.
function revolve(v,axis,rad){
 const c=cos(rad);
 return add3(add3(mul(v,c),mul(cross(axis,v),sin(rad))),mul(axis,dot3(axis,v)*(1-c)))
}
const centroid=ring=>mul(add3(add3(ring[0],ring[1]),ring[2]),1/3);
const loopFace=(tip,rim)=>[tip,...rim,rim[0]];
function rotateY(v,a){return revolve(v,[0,1,0],-a)}
function dockFrame(fan,k){
 const rim=fan.slice(1,4),center=centroid(rim),local=rim.map(v=>sub(v,center));
 const tip=sub(fan[0],center),pole=[0,k?-1:1,0];
 let normal=dir(cross(local[0],local[1]),dir(tip,pole));
 if(dot3(normal,tip)<0)normal=mul(normal,-1);
 const axis=dir(cross(normal,pole)),angle=Math.acos(clamp(dot3(normal,pole),-1,1));
 const flat=local.map(v=>revolve(v,axis,angle));
 const order=cross(flat[0],flat[1])[1]>0?-1:1;
 // Fit all three radial directions together. No per-frame sorting of corresponding corners.
 const phaseVec=flat.reduce((acc,v,i)=>add3(acc,rotateY(v,-order*i*2*PI/3)),[0,0,0]);
 return {center,tip,pole,local,axis,angle,order,phase:Math.atan2(phaseVec[2],phaseVec[0])}
}
function closestTurn(d){return Math.atan2(sin(3*d),cos(3*d))/3}
function prepareDock(fans){
 const frames=fans.map(dockFrame);
 const phase=frames[0].phase+closestTurn(frames[1].phase-frames[0].phase)*.5;
 for(const f of frames)f.offset=closestTurn(phase-f.phase);
 return frames
}
function closeRims(frames,t,h,spin=0){
 const swing=ease(t/.79),orient=ease((t-.05)/.86),slide=ease((t-.14)/.86),shape=ease(t/.92);
 return frames.map((f,k)=>{
   const c=mul(f.center,1-slide);
   const rot=v=>rotateY(revolve(v,f.axis,f.angle*swing),f.offset*orient);
   const tip=add3(c,mix(rot(f.tip),mul(f.pole,h),shape));
   const rim=f.local.map((v,j)=>{
     const a=f.phase+f.offset+f.order*j*2*PI/3;
     return add3(c,mix(rot(v),[.96*h*cos(a),0,.96*h*sin(a)],shape))
   });
   return loopFace(rotateY(tip,spin),rim.map(v=>rotateY(v,spin)))
 })
}
// Calibration, pose and grip points remain in image-height units until projection.
function freeCones(s,hands){
 const u=s.unit;
 const rims=hands.map(h=>h.tri.map(([x,y])=>[x,-y,0]));
 const centres=rims.map(centroid),hub=mix(...centres,.5);
 return rims.map((rim,k)=>{
   const h=hands[k],sign=k?-1:1,flip=s.flips?.[k]||0,tw=s.torsion?.[k]||0;
   const depth=h.triDepth,avg=depth.reduce((a,b)=>a+b,0)/3;
   const base=rim.map(([x,y],j)=>{
      let z=u*((j===1?.36:-.18)+.44*(depth[j]-avg)+sin(tw)*(j-1)*.37);
      return [x,y,z]
   });
   // One 3D vertex until a deliberate return and roll, independent of rim depth and tilt.
   if(s.i===3||!flip)return loopFace(hub,base);
   const c=centres[k],a=flip*PI*.5;
   const radial=mul(sub(hub,c),cos(a));
   const tip=add3(c,radial);
   const rise=sin(a)*lerp(clamp(dist(c,hub)*.76,u*.9,u*1.7),u*.99,flip);
   tip[1]+=sign*rise*cos(tw*.31);
   tip[2]=u*(sign*.64*sin(2*a)+.53*sin(tw)*sin(a));
   return loopFace(tip,base)
 })
}
function gripWorld(s,fan){
 return fan.map(([x,y,z])=>{
   const P=world([x,-y]),Z=z*Math.min(W/s.ar,H)/scale;
   return [P[0]*(1-Z/12),P[1]*(1-Z/12),Z]
 })
}
function lockPair(s,hands,center){
 const pivot=[center[0],-center[1],0];
 // Start closure from the displayed angles and fingertips together.
 const source=s.lockFrame?{...s,...s.lockFrame}:s;
 const local=freeCones(source,hands).map(fan=>fan.map(v=>mul(sub(v,pivot),1/s.unit)));
 s.dock=prepareDock(local);
 s.pivot=pivot;s.twistAtLock=hands.map(h=>h.axial);s.postRoll=0
}
function guidedCones(s){
 if(s.tween)s={...s,...presentMotion(s)};
 const {A,B}=s.pose;
 if(s.i<=4)return {fans:freeCones(s,[A,B]).map(fan=>gripWorld(s,fan)),handles:[],hold:0};
 const u=s.unit,hand=s.hand;
 const pivot=mix(mix(s.anchorNow,s.landing,hand),A.palm,s.shrink);
 const origin=[pivot[0],-pivot[1],0];
 const spin=s.postRoll+(s.spin+.19*s.elapsed*.001)*hand;
 const size=lerp(.92,1.06*s.size,hand)*(1-.90*s.shrink);
 const transform=v=>{
   const pitched=revolve(v,[1,0,0],.20*hand);
   return add3(origin,mul(revolve(pitched,[0,0,1],s.bank*hand),u))
 };
 const fans=closeRims(s.dock,s.seal,size,spin).map(fan=>gripWorld(s,fan.map(transform)));
 return {fans,handles:B?[world(A.palm),world(B.grab)]:[world(A.palm)],hold:hand}
}
// Manual study: swing each half along an arc before mating its rim to the other half.
function preview(t,wrists){
 const {fans,handles,hold}=studyCones(t,wrists);
 const mirror=([x,y,z])=>[-x,y,z];
 return {fans:fans.map(f=>f.map(mirror)),handles:handles.map(mirror),hold}
}
function studyCones(t,wrists){
 if(t<=4)return geometry(t,wrists);
 let origin=geometry(4,wrists),r=clamp(t-4),dock=clamp(t-5),pass=ease(t-6);
 const pair=origin.fans.map((fan,k)=>{
   let c=centroid(fan.slice(1,4)),sgn=k?-1:1;
   const turn=ease(clamp(r+sin(PI*r)*(wrists[k]/330+sgn*.075)));
   const mid=mix(c,[-sgn*.86,sgn*.24,sgn*.21],turn);
   mid[1]+=sgn*.44*sin(PI*turn);mid[2]+=sgn*.54*sin(PI*turn);
   const axis=dir([.14*sgn,-.24,1]);
   return fan.map((v,j)=>{
     let off=revolve(sub(v,c),axis,turn*PI/2);
     if(!j)off=mul(off,lerp(1,.48,turn));
     return add3(mid,off)
   })
 });
 const offset=[-.76*pass,.14*pass+.13*sin(PI*pass),0];
 const carried=v=>add3(offset,revolve(revolve(v,[1,0,0],pass*.2),[0,0,1],pass*.22));
 const fans=dock?closeRims(prepareDock(pair),dock,1.48,pass*.84).map(f=>f.map(carried)):pair;
 const handles=pair.map((fan,k)=>mix(fan[1],k?[3.55,1.28,-.45]:add3(offset,[0,-1.97,.08]),ease((t-5)/(k?1.92:1.04))));
 return {fans,handles,hold:pass}
}
// Interpolate measured rotations and post-release travel independently of gesture decisions.

function motionSample(s){
 return {i:s.i,flips:s.flips?.slice(),torsion:s.torsion?.slice(),seal:s.seal,transfer:s.transfer,postRoll:s.postRoll,
   anchorNow:s.anchorNow,landing:s.landing,hand:s.hand,spin:s.spin,bank:s.bank,size:s.size,shrink:s.shrink}
}
function presentMotion(s){
 const raw=motionSample(s),v=s.tween;
 if(!v||v.from.i!==s.i)return raw;
 const t=clamp((performance.now()-v.time)/v.ms);
 if(t===1){s.tween=null;return raw}
 if(s.i>=5){
   for(const name of ['seal','transfer','postRoll','hand','spin','bank','size','shrink'])raw[name]=lerp(v.from[name],raw[name],t);
   for(const name of ['anchorNow','landing'])raw[name]=mix(v.from[name],raw[name],t)
 }else{
   raw.flips=mix(v.from.flips,raw.flips,t);raw.torsion=mix(v.from.torsion,raw.torsion,t)
 }
 return raw
}
function ingest(hands,aspect,time){
 const s=state,oldT=s.prevT;
 const prev=s.wide&&s.i<=6&&s.pose?presentMotion(s):null;
 s.lockFrame=s.i===4?prev:null;
 s.tween=null;
 s.pendingPaint=true;
 try{processHands(hands,aspect,time)}finally{s.pendingPaint=false;state.pendingPaint=false;s.lockFrame=null}
 if(prev&&(s.hands.length||s.i===5&&prev.seal<1)&&(prev.i===s.i||prev.i<=4&&s.i<=4||prev.i===5&&s.i===6)&&s.i<=6){
   prev.i=s.i;s.tween={from:prev,time:performance.now(),ms:s.i<=4?clamp((time-oldT)*.45,7,16):clamp((time-oldT)*.88,12,68)}
 }
 sampleContacts(state,time,performance.now());
 state.dirty=true;requestPaint()
}
