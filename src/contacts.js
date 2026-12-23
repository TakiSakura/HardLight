// Filter only the points used for drawing. Pinch, spread and crossing decisions
// always see the current measurement. Slots stay bound to A/B, never detector order.
function contactSize(h,u){
 const j=h.joints;
 return clamp(Math.max(h.width,.78*dist(j[0],j[9]),dist(j[5],j[17])),.85*u,1.8*u)
}
function plausibleGripTip(joint,i,size){
 // A foreshortened palm can put a straight fingertip well beyond two
 // palm widths. Check the chain from the finger base to the tip.
 const j=i===0?3:7;
 const length=dist(joint[j],joint[j+1]);
 const chain=dist(joint[j-2],joint[j-1])+dist(joint[j-1],joint[j])+length;
 return length<=(i===0?.66:.55)*size&&chain<=1.95*size
}
// A drawn thread has one anchor per pinch. Filter the midpoint in its own
// history, so changing the thread response cannot change either corner of the sheet.
function threadAnchor(h,contact,prev,u,t){
 const point=contact.raw[4],size=contactSize(h,u);
 const joints=mix(h.joints[3],h.joints[7],.5);
 const dt=prev?t-prev.t:Infinity;
 if(!prev||dt<=0||dt>100)return {point,joints,t,xy:point,velocity:[0,0]};
 if(contact.at!==t)return {...prev,t,velocity:[0,0]};
 const diff=sub(point,prev.point),jointShift=sub(joints,prev.joints);
 const error=dist(diff,jointShift)/size;
 // The two knuckles give a quieter estimate of translation when the tips
 // occlude one another. Do not extrapolate a single noisy measurement.
 const velocity=mix(prev.velocity,mul(mix(diff,jointShift,.32),1/dt),1-Math.exp(-dt/30));
 const speed=norm(velocity)*16.67/size;
 const moving=ease((speed-.009)/.065);
 const aligned=velocity[0]*diff[0]+velocity[1]*diff[1]>0;
 const support=1-ease((error-.035)/.20);
 const step=aligned?mul(velocity,Math.min(dt,23)*moving*support):[0,0];
 const from=add(prev.xy,step);
 const residual=dist(point,from)/size;
 const catchup=ease((residual-.05)/.16);
 const tau=lerp(42,7,Math.max(moving*.87,catchup))*lerp(1.65,1,support);
 const filtered=residual<.006?from:mix(from,point,1-Math.exp(-dt/tau));
 const xy=add(filtered,mul(step,.22));
 return {point,joints,t,xy,velocity}
}
function contactHand(h,old,u,t,weave,reopen,latency=22){
 // Track each fingertip relative to its own distal joint. A rotating hand can
 // reverse its projected winding in one frame without any bad landmarks.
 const joint=h.joints,base=[3,7,11,19].map(i=>joint[i]);
 const palm=mul(add(add(joint[5],joint[17]),joint[0]),1/3);
 const size=contactSize(h,u);
 const dt=old?t-old.at:Infinity;
 const reset=!old||dt>150||dt<=0;
 const shift=reset?[0,0]:sub(palm,old.palm);
 const uncertain=[],depth=h.triDepth.slice();
 const raw=h.measured.map((point,i)=>{
   const root=base[i],bone=sub(point,root);
   const pulling=!weave&&i<2;
   const limit=(i===0?.56:.48)*size;
   const length=norm(bone);
   if(reset){
     if(pulling&&plausibleGripTip(joint,i,size))return point;
     return add(root,mul(bone,Math.min(1,limit/Math.max(1e-7,length))))
   }
   const prior=sub(old.raw[i],old.base[i]);
   const jointMove=sub(root,old.base[i]);
   const residual=norm(sub(bone,prior))/size;
   const jump=norm(sub(sub(point,old.raw[i]),shift))/size;
   const isolated=jump>clamp(.34*dt/25,.30,.68)&&residual>.21;
   if(pulling){
     const invalid=!plausibleGripTip(joint,i,size)||dist(joint[i===0?1:5],palm)>1.45*size;
     const spike=isolated&&norm(sub(jointMove,shift))<.16*size;
     if(!invalid&&(!spike||old.uncertain[i]&&dist(old.uncertain[i],bone)<.15*size))return point;
     uncertain[i]=bone;
     // Preserve the last reliable bone across a burst of rejected samples.
     // Never shorten it recursively or move the other finger.
     const anchor=norm(sub(jointMove,shift))>.60*size?add(old.base[i],shift):root;
     base[i]=anchor;
     return add(anchor,prior)
   }
   // When the palm turns edge-on a straight middle finger can exceed
   // two projected palm widths. Validate its own three segments instead.
   const j=[3,7,11,19][i];
   const chain=dist(joint[j-2],joint[j-1])+dist(joint[j-1],root)+length;
   const invalid=length>limit*1.14||chain>2.12*size;
   const candidate=old.uncertain[i];
   const jumpLimit=clamp(.26*dt/18,.23,.57);
   const spike=jump>jumpLimit&&(residual>.10||jump>.39);
   const confirmed=candidate&&dist(candidate,sub(point,palm))<.32*size;
   if(invalid||spike&&!confirmed){
     // Reject an entire misplaced fingertip, including a misidentified
     // distal joint. Preserve the last accepted offset without shrinking it.
     uncertain[i]=sub(point,palm);
     const jointOK=norm(sub(jointMove,shift))<.16*size;
     base[i]=jointOK?root:add(old.base[i],shift);
     return add(base[i],prior)
   }
   return point
 });
 raw.push(mix(raw[0],raw[1],.5));
 if(reset)return {xy:raw,raw,base,palm,at:t,depth,uncertain};
 // Estimate the shared motion independently from the finger shape. A small
 // change in a fingertip must not switch the entire hand's prediction on/off.
 const anchors=weave?[0,2,3]:[0,1];
 const shifts=anchors.map(i=>sub(raw[i],old.raw[i]));
 const center=shifts.reduce((a,v)=>add(a,mul(v,1/shifts.length)),[0,0]);
 // Independent motion of the thumb or index is not a palm translation.
 const disagreementTips=weave?Math.max(...shifts.map(v=>dist(v,center))):dist(...shifts);
 const agreement=1-ease((disagreementTips/size-(weave?.025:.012))/(weave?.095:.053));
 const common=mul(mix(shift,center,.46),agreement);
 const disagreement=dist(shift,center)/size;
 const coherent=1-ease((disagreement-.004)/.039);
 const travel=norm(common)/size;
 const speed=travel*16.67/dt;
 const moving=Math.max(coherent*ease((speed-.004)/.018),ease((speed-.012)/.052));
 const follow=mul(common,moving);
 const xy=raw.map((v,i)=>{
   const before=add(old.xy[i],follow);
   if(reopen&&i<2)return v;
   const d=dist(before,v)/size;
   if(d<.006)return before;
   const fast=ease((d-.012)/(weave?.115:.047));
   const gain=1-Math.exp(-dt/lerp(weave?44:42,5,fast));
   if(weave){
     const limit=old.uncertain[i]?.64:.88;
     return mix(before,v,Math.min(limit,gain,.23*dt/(16.67*d)))
   }
   return mix(before,v,old.uncertain[i]?Math.min(.78,gain):gain)
 });
 if(!weave)xy[4]=mix(xy[0],xy[1],.5);
 for(let i=0;i<3;i++){
   depth[i]=uncertain[[0,2,3][i]]?old.depth[i]:lerp(old.depth[i],depth[i],1-Math.exp(-dt/85))
 }
 // Filter the velocity, never extrapolate a reversal or a stopped palm.
 let step=null,lead=null;
 if(dt<=60&&travel<.72&&speed>.009&&!anchors.some(i=>uncertain[i])){
   const current=mul(common,1/dt);
   const forward=old.step&&old.step[0]*current[0]+old.step[1]*current[1]>0;
   step=forward?mix(old.step,current,1-Math.exp(-dt/21)):current;
   if(forward){
     const spread=norm(sub(shift,center))/size;
     const trust=1-ease((spread-.035-.36*travel)/.16);
     const horizon=clamp(latency+Math.min(dt*.3,7),7,weave?13:33);
     const amount=trust*ease((speed-.009)/.021);
     lead=mul(step,amount*Math.min(horizon,.102*size/Math.max(norm(step),1e-7)))
   }
 }
 return {xy,depth,palm,base,at:t,raw,uncertain,step,lead}
}
function shownContacts(c,now){
 if(!c.from)return c.hands;
 const progress=clamp((now-c.begin)/c.ms);
 if(progress>=1&&!c.predict)return c.hands;
 return c.hands.map((h,k)=>{
   const last=c.from[k];
   const initial=c.reopen&&k===1?1:c.weave&&!c.recovering?.47:0;
   const f=initial+(1-initial)*progress;
   const xy=h.xy.map((v,i)=>mix(last.xy[i],v,f));
   if(c.predict&&h.lead){
     // Fade out if a new frame fails to arrive. This is never fed back into tracking.
     const amount=(.89*f+.11*clamp((now-c.begin)/20))*(1-ease((now-c.begin-38)/35));
     for(const point of xy){point[0]+=amount*h.lead[0];point[1]+=amount*h.lead[1]}
   }
   return {xy,depth:mix(last.depth,h.depth,f)}
 })
}
function sampleContacts(s,t,now){
 const pair=s.i===0?s.hands:s.pose&&[s.pose.A,s.pose.B];
 if(!pair||pair.length!==2||s.i>4||s.hide){s.contacts=null;return}
 const weave=s.i>=3,face=s.i===2&&s.face;
 const prev=s.contacts?.weave===weave?s.contacts:null;
 const reopen=!!(face&&prev&&!prev.face);
 const hands=pair.map((h,k)=>{
   const old=prev?.hands[k];
   if(old&&h===prev.source[k])return old;
   return contactHand(h,old,s.unit,t,weave,k===1&&reopen,s.latency)
 });
 const thread=s.i===1?hands.map((h,k)=>threadAnchor(pair[k],h,prev?.thread?.[k],s.unit,t)):null;
 const dt=prev?clamp(t-prev.t,12,90):0;
 const cadence=prev?.cadence?lerp(prev.cadence,dt,.25):dt;
 const ms=thread?clamp(cadence*.52,6,14):weave?clamp(cadence*.45,6,12):clamp(cadence*.28,4,9);
 const from=prev?shownContacts(prev,now):null;
 const recovering=prev&&s.hands.length&&prev.lost;
 const predict=s.i<=3&&s.hands.length===2&&!recovering&&hands.some(h=>h.lead);
 s.contacts={hands,thread,previousThread:prev?.thread,source:pair,from,predict,begin:now,ms:recovering?(weave?30:32):ms,
   face,reopen,t,weave,recovering,cadence,lost:!s.hands.length}
}
function visiblePose(s,now=performance.now()){
 if(!s.pose||!s.contacts||s.i>4)return s.pose;
 const views=shownContacts(s.contacts,now);
 const apply=(h,k)=>{
   const {xy,depth}=views[k];
   const c=s.contacts;
   let pinPoint=xy[4];
   if(s.i===1&&c.thread){
     const anchor=c.thread[k].xy;
     const before=c.previousThread?.[k].xy;
     pinPoint=before?mix(before,anchor,clamp((now-c.begin)/c.ms)):anchor
   }
   return {...h,tips:xy.slice(0,2),pinPoint,opening:s.contacts.reopen&&k===1,tri:[xy[0],xy[2],xy[3]],triDepth:depth}
 };
 return {...s.pose,A:apply(s.pose.A,0),B:apply(s.pose.B,1)}
}
