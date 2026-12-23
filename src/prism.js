// Only sealing animates the light. Facet tones depend on geometry alone.
let ignition=-1;
$('prism').onclick=()=>{
 if(live)return;
 ignition=-1;setMode(0);seek(7)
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
// A narrow cross-edge gradient gives a soft falloff without a screen-sized
// blur pass. Keep its radius in CSS pixels across display pixel ratios.
function edgeLight(a,b,len,weight){
 const radius=Math.min(len*.3,clamp(len*.068,5.5,14));
 const x=-(b[1]-a[1])*radius/len,y=(b[0]-a[0])*radius/len;
 const halo=gradient([a[0]-x,a[1]-y],[a[0]+x,a[1]+y],[
   [0,'#17beff00'],[.24,'#2dcfff0c'],[.4,'#50dfff29'],
   [.5,'#8defff5c'],[.6,'#50dfff29'],[.76,'#2dcfff0c'],[1,'#17beff00']
 ]);
 ctx.globalAlpha=weight*weight*ease(len/24);
 // Taper the halo at both ends without putting a round cap on the tip.
 const dx=y*1.5,dy=-x*1.5;
 ctx.beginPath();
 ctx.moveTo(a[0],a[1]);
 ctx.lineTo(a[0]+dx+x,a[1]+dy+y);
 ctx.lineTo(b[0]-dx+x,b[1]-dy+y);
 ctx.lineTo(b[0],b[1]);
 ctx.lineTo(b[0]-dx-x,b[1]-dy-y);
 ctx.lineTo(a[0]+dx-x,a[1]+dy-y);
 ctx.closePath();ctx.fillStyle=halo;ctx.fill()
}
// One continuous line, with a narrow dark shoulder on bright camera footage.
function cutEdge(a,b,weight=1){
 const len=dist(a,b);
 if(len<.4)return;
 edgeLight(a,b,len,weight);
 const w=clamp(len/220,.82,1.1);
 ctx.globalAlpha=clamp(weight);
 if(live)line(a,b,'#153a7840',w*2.4);
 line(a,b,'#92e3ffcb',w*1.25)
}
// Each edge casts a band inward along its normal. The inradius keeps the
// center clear even when the face is foreshortened. Two bands meet at a
// corner, so the extra saturation there needs no separate point light.
const edgeTint=[
 [0,'#60ceffcf'],[.09,'#3baaffac'],[.24,'#328dff78'],
 [.45,'#316deb43'],[.68,'#356be318'],[.86,'#376ae206'],[1,'#376ae200']
];
function glassFacet(a,b,c,n,depth,sheet=false){
 const area=(b[0]-a[0])*(c[1]-a[1])-(b[1]-a[1])*(c[0]-a[0]);
 if(Math.abs(area)<.5)return;
 const ab=dist(a,b),bc=dist(b,c),ca=dist(c,a);
 const radius=Math.abs(area)/(ab+bc+ca);
 const width=Math.sign(area)*radius;
 // Fade edge-on faces before their three bands collapse into one line.
 const facing=clamp(.5+.5*n[2]*(n[1]-n[0]));
 const opacity=(sheet ? .82:.39+.19*depth+.12*facing)*ease(radius/4);
 facetPath(a,b,c);
 ctx.globalAlpha=opacity*.055;
 ctx.fillStyle='#387ce1';ctx.fill();
 ctx.globalAlpha=opacity;
 function band(u,v,len){
   const k=width/len;
   const end=[u[0]-(v[1]-u[1])*k,u[1]+(v[0]-u[0])*k];
   ctx.fillStyle=gradient(u,end,edgeTint);
   ctx.fill()
 }
 band(a,b,ab);band(b,c,bc);band(c,a,ca)
}
function glassSheet(a,b,c){
 ctx.save();ctx.lineJoin='round';ctx.lineCap='round';
 if(dist(b,c)>1){
   glassFacet(a,b,c,[0,0,1],1,true);
   cutEdge(a,b);cutEdge(b,c,.88);cutEdge(c,a);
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
   aura(center,1.19*radius,['#578fff12','#38aaff09','#21bfee00'],fade*(.45+.2*settle))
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
 if(closure>.7){
   // Only the join brightens briefly when the crystal closes.
   const waist=project(rotate(centroid(fans[0].slice(1,4))));
   aura(waist,radius*.56,['#d2fcff80','#76e8ff23','#5adfff00'],settle*.54)
 }
 ctx.restore()
}
