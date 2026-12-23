// Only sealing animates the light. Facet tones depend on geometry alone.
let ignition=-1;
$('prism').onclick=()=>{
 if(live)return;
 ignition=-1;marks=false;$('labels').classList.remove('on');setMode(0);seek(7)
};
function aura([x,y],r,stops,alpha){
 if(r<.1||alpha<=0)return;
 const g=ctx.createRadialGradient(x,y,0,x,y,r);
 stops.forEach((c,j)=>g.addColorStop(j/(stops.length-1),c));
 ctx.fillStyle=g;ctx.globalAlpha=clamp(alpha);
 ctx.fillRect(x-r,y-r,2*r,2*r)
}
function gradient(a,b,stops){
 const g=ctx.createLinearGradient(a[0],a[1],b[0],b[1]);
 for(const [t,c] of stops)g.addColorStop(t,c);
 return g
}
function facetPath(a,b,c){
 ctx.beginPath();ctx.moveTo(a[0],a[1]);ctx.lineTo(b[0],b[1]);ctx.lineTo(c[0],c[1]);ctx.closePath()
}
function glassPoint(pos,r=2){
 ctx.save();
 aura(pos,r*4.3,['#e2fdff88','#79eaff26','#9bedff00'],.66);
 ctx.globalAlpha=1;
 circle(pos[0],pos[1],r+.7,'#0c243966',true);
 circle(pos[0],pos[1],r,'#f7ffff',true);
 ctx.restore()
}
// A narrow cross-edge gradient gives a soft falloff without a screen-sized
// blur pass. Keep its radius in CSS pixels across display pixel ratios.
function edgeLight(a,b,len,weight){
 const radius=clamp(len*.068,5.5,14);
 const x=-(b[1]-a[1])*radius/len,y=(b[0]-a[0])*radius/len;
 const halo=gradient([a[0]-x,a[1]-y],[a[0]+x,a[1]+y],[
   [0,'#17beff00'],[.24,'#2dcfff0c'],[.4,'#50dfff29'],
   [.5,'#8defff5c'],[.6,'#50dfff29'],[.76,'#2dcfff0c'],[1,'#17beff00']
 ]);
 ctx.globalAlpha=weight*weight*ease(len/24);
 ctx.lineCap='butt';line(a,b,halo,radius*2);ctx.lineCap='round'
}
function cornerLight(point,radius,weight){
 aura(point,radius,['#b9faff78','#6be7ff36','#40d1ff10','#26baff00'],weight)
}
// One continuous line, with a narrow dark shoulder on bright camera footage.
function cutEdge(a,b,weight=1){
 const len=dist(a,b);
 if(len<.4)return;
 edgeLight(a,b,len,weight);
 const w=clamp(len/220,.82,1.1);
 ctx.globalAlpha=clamp(weight);
 if(live)line(a,b,'#0a20495a',w*2.75);
 line(a,b,'#a5f4fff2',w*1.52)
}
// Diffuse transmission across a face. Measure the tint perpendicular to the
// base so it stays attached to the material even when a hand turns edge-on.
function glassFacet(a,b,c,n,depth,sheet=false){
 const dx=c[0]-b[0],dy=c[1]-b[1],len2=dx*dx+dy*dy;
 const area=dx*(b[1]-a[1])-dy*(b[0]-a[0]);
 if(Math.abs(area)<.5||len2<.01)return;
 const foot=[a[0]-dy*area/len2,a[1]+dx*area/len2];
 // Two-sided response avoids a brightness jump if the winding reverses.
 const facing=clamp(.42+n[2]*(1.02*n[1]-1.12*n[0]));
 const tone=sheet ? .59 : clamp(.9*facing+.1*depth);
 const tint=(lo,hi)=>'rgb('+lo.map((v,i)=>Math.round(lerp(v,hi[i],tone))).join(',')+')';
 const body=gradient(a,foot,[
   [0,tint([19,117,164],[121,241,255])],
   [.38,tint([5,51,81],[22,166,205])],
   [.76,tint([4,41,68],[16,144,184])],
   [1,tint([6,65,97],[53,201,229])]
 ]);
 facetPath(a,b,c);
 ctx.globalAlpha=sheet ? .48 : .31+.26*depth+.14*tone;
 ctx.fillStyle=body;ctx.fill()
}
function glassSheet(a,b,c){
 ctx.save();ctx.lineJoin='round';ctx.lineCap='round';
 if(dist(b,c)>1){
   glassFacet(a,b,c,[0,0,1],1,true);
   cutEdge(a,b);cutEdge(b,c,.88);cutEdge(c,a);
   for(const v of [a,b,c])cornerLight(v,13,.54)
 }else{
   const end=mix(b,c,.5);
   cutEdge(a,end)
 }
 ctx.restore()
}
function glassSolid(fans,faces,edges){
 const closure=live?(state.i>=5?state.seal:0):clamp(p-5);
 const now=performance.now()*.001;
 if(closure<.985)ignition=-1;
 else if(ignition<0)ignition=now;
 const age=ignition<0?1:now-ignition;
 const settle=age<.78?sin(PI*age/.78)**2:0;
 const tips=fans.map(f=>project(rotate(f[0]))),center=mix(...tips,.5);
 const radius=Math.max(dist(center,tips[0]),dist(center,project(rotate(fans[0][1]))));
 ctx.save();ctx.lineJoin='round';ctx.lineCap='round';
 if(closure>.3){
   const fade=ease((closure-.3)/.7);
   aura(center,1.19*radius,['#86e8ff4a','#38cff519','#21bfee00'],fade*(.6+.2*settle))
 }
 // Depth-order all six physical faces before drawing a single copy of each edge.
 for(const face of faces.sort((a,b)=>a.z-b.z)){
   const {v:[a,b,c],n}=face;
   const near=clamp(.5+(b[2]+c[2]-2*a[2])*.36);
   glassFacet(a,b,c,n,near)
 }
 for(const [a,b] of edges.values()){
   const near=clamp(.65+.28*(a[2]+b[2]));
   cutEdge(a,b,.24+.76*near)
 }
 // Each fan repeats its first rim vertex. Split the contribution between
 // matching vertices as they meet to keep the join from flaring up.
 const cornerSize=clamp(radius*.145,6.5,20),fade=ease(radius/32);
 const joinedTips=1-ease(dist(...tips)/cornerSize);
 for(const tip of tips)cornerLight(tip,cornerSize,fade*(.78-.45*joinedTips));
 for(const fan of fans){
   for(let i=1;i<=3;i++){
     const v=project(rotate(fan[i]));
     cornerLight(v,cornerSize,fade*(.68-.32*ease(closure)) * clamp(.76+.26*v[2],.32,1))
   }
 }
 if(closure>.7){
   // Only the join brightens briefly when the crystal closes.
   const waist=project(rotate(centroid(fans[0].slice(1,4))));
   aura(waist,radius*.56,['#d2fcff80','#76e8ff23','#5adfff00'],settle*.54)
 }
 ctx.restore()
}
