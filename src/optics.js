// Estimate front-facing fingers from relative landmark depth, not a screen-space
// hand rectangle. Only remove the overlay where the finger actually passes.
function fingerLight(){
 const s=state;
 if(!s.pose||s.hide||s.i<3||s.i>6||!s.hands.length)return;
 const pose=s.i<=4?visiblePose(s):s.pose,unit=Math.min(W/s.ar,H);
 ctx.save();
 for(const [k,h] of [pose.A,pose.B].entries()){
   if(!h)continue;
   const r=clamp(h.width*unit,22,180);
   const opacity=s.i===6?1-s.shrink:1;
   if(s.i>=3&&s.i<=5&&$('fingerMask').checked){
     ctx.globalCompositeOperation='destination-out';ctx.lineCap='round';ctx.lineJoin='round';
     for(const end of [4,8,12,16,20]){
       const front=ease((h.front[end]-.025)/.34);
       if(front<.05)continue;
       ctx.globalAlpha=.85*front*(s.i===5?1-s.hand:1);
       ctx.beginPath();
       for(let i=end-2;i<=end;i++){
         const j=[4,12,20].indexOf(i);
         const pt=s.i<=4&&j>=0?h.tri[j]:h.joints[i];
         ctx.lineTo(...mapped(pt))
       }
       ctx.lineWidth=r*(end===4?.19:end===20?.115:.145);ctx.stroke()
     }
   }
   ctx.globalCompositeOperation='source-over';
   if(s.i>=5&&!k){
     const contact=mapped(mix(h.palm,h.pts[9],.42));
     const across=sub(h.pts[5],h.pts[17]);
     ctx.save();ctx.translate(...contact);
     ctx.rotate(Math.atan2(across[1],across[0]));ctx.scale(1,.48);
     aura([0,0],r*.81,['#e5f2ff64','#a1ceff2a','#c7ebff00'],.56*opacity*s.hand);
     ctx.restore()
   }
 }
 ctx.restore()
}
// Closing a fist leaves just a short, contracting reflection.
function afterglow(){
 const fx=state.extinction;
 if(!fx||mode!==0)return;
 const q=clamp((performance.now()-fx.time)/310);
 if(q>=1){state.extinction=null;return}
 const pos=mapped(fx.center),r=fx.size*Math.min(W/state.ar,H);
 ctx.save();
 aura(pos,r*(.41-.33*ease(q)),['#edf6ffc9','#acd4ff50','#cbe8fc00'],1-ease(q));
 ctx.restore()
}
function pinchIndicators(){
 const s=state;
 if(![0,7].includes(s.i))return;
 const hands=s.i===7?s.seen.slice().sort((a,b)=>side*(b.palm[0]-a.palm[0])):s.hands;
 if(hands.length!==2)return;
 const contacts=s.i===0&&s.contacts?shownContacts(s.contacts,performance.now()):null;
 ctx.save();
 hands.forEach((h,k)=>{
   const ok=s.i===7?s.restartPins?.[k]:s.pin[k];
   const [x,y]=mapped(contacts?contacts[k].xy[4]:h.grab);
   circle(x,y,ok?6:9,ok?'#f4fcffcf':'#efffff99');
   if(ok)glassPoint([x,y]);
   textAt(k?'B':'A',x,y-20,ok?'#ffffff':'#d8e8f0')
 });
 ctx.restore()
}
