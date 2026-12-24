// Webcam Snowflake, build 27 (originally 0.5.21). Coordinates use a mirrored
// 720-unit-high image. Keep gesture decisions independent of display refresh.
const Snow = (() => {
  const clip = x => Math.max(0, Math.min(1, x));
  const smooth = x => { x = clip(x); return x*x*(3-2*x) };
  const dist = (a,b) => Math.hypot(a[0]-b[0], a[1]-b[1]);
  const mid = (a,b) => [(a[0]+b[0])/2,(a[1]+b[1])/2];
  const mix = (a,b,t) => a + (b-a)*t;
  const {cos,sin,PI} = Math;
  const opening = fraction => clip((4*fraction-.65)/3.35);
  const sprite = (x,y,r,angle,growth=1,opacity=1,tilt=1,kind=0) =>
    ({x,y,r,angle,growth,opacity,tilt,kind});
  function draw(a,b,unit) {
    const r=dist(a,b)*.5, [x,y]=mid(a,b), angle=Math.atan2(a[1]-b[1],a[0]-b[0]);
    const growth=opening(r/(2*unit)), fade=smooth(growth/.20);
    const row=[];
    if(fade<1) row.push(sprite(x,y,r,angle,1,1-fade*fade,1,3));
    if(growth>0) row.push(sprite(x,y,r,angle,growth,fade));
    return row;
  }

  // Solve a fixed perspective strip at pickup. A revealed distance is
  // independent of the route the hand took to get there.
  class Trail {
    constructor(seed,dx,dy,width,bodyX=width/2) {
      this.seed=seed;
      this.sign=dx<0?-1:1;
      const room=this.sign>0?width-seed.x:seed.x;
      this.span=Math.min(1+16*.61,Math.max(1.85,room/seed.r-.32));
      this.length=Math.min(17,1+2*Math.max(1,Math.round((this.span-1)/1.22)));
      const wrap=smooth((this.length-1)/4.6);
      const center=(bodyX-seed.x)*this.sign/(this.span*seed.r);
      this.pivot=.5+wrap*Math.max(-.16,Math.min(.16,center-.5));
      this.slope=wrap*Math.max(-.09,Math.min(.09,dy/Math.max(1,Math.abs(dx))));
      this.depth=Math.min(this.span*.165*wrap,
        Math.max(0,(720-seed.y)/seed.r-.68-this.span*Math.max(0,this.slope)));
      this.curve=.405*smooth((this.length-.92)/2.8);
      this.turnEnd=Math.min(2.25,this.span-.16);
      this.locked=false;
      this.row=[];
      for(let i=0;i<this.length;i+=2) {
        const [x,y]=this.screen(i), tilt=this.column(i)[2];
        this.row.push({...sprite(x,y,seed.r,i?Math.atan2(0,this.sign):seed.angle,1,1,tilt,i?-1:0),
          column:i,arc:this});
      }
      const [x,y]=this.column(1);
      this.angle=Math.atan2(y,x+this.row[0].tilt);
      const diff=this.sign*seed.angle-this.angle;
      this.turn=diff-Math.round(diff/(PI/3))*(PI/3);
    }
    column(s) {
      const u=s/this.length-this.pivot, side=u<0?this.pivot:1-this.pivot;
      const t=Math.abs(u)/side,v=Math.min(1,t),k=this.curve;
      const f=(1+k)/(1+k*v*v),extra=(t-v)/(1+k);
      const x=this.span*(this.pivot+(u<0?-side:side)*(v*f+extra*(1-k)));
      return [x,x*this.slope+this.depth*(1-v*v*f-2*extra),this.span/this.length*f*(1+.18*k*v*v)];
    }
    screen(s) {
      const [x,y]=this.column(s),o=this.seed;
      return [o.x+this.sign*o.r*x,o.y+o.r*y];
    }
    reveal(x) {
      if(x<=0)return 0;
      if(x>=this.span)return this.length;
      let lo=0,hi=this.length;
      for(let i=0;i<21;i++) {
        const m=(lo+hi)*.5;
        if(this.column(m)[0]<x)lo=m;else hi=m;
      }
      return (lo+hi)*.5;
    }
    pull(dx) {
      const first={...this.row[0]},row=[first],span=this.sign*dx/first.r;
      if(span>=this.turnEnd)this.locked=true;
      const u=this.locked?1:clip((span-.90)/(this.turnEnd-.90));
      let sx=0,sy=0;
      if(u<1) {
        const turn=smooth(u),lead=.44*turn*(1-turn),bend=turn-lead;
        const size=mix(1,first.tilt,turn+lead),phi=this.turn*(1-turn);
        const bx=cos(this.angle+phi)*size,by=sin(this.angle+phi)*size;
        first.hand=[bx,by,1-bend,phi];
        // Apply the same rotation as the vertex shader to the shared tip.
        const [x,y]=this.column(1),k=size/first.tilt;
        sx=this.sign*first.r*(mix(bx,(x*cos(phi)-y*sin(phi))*k,bend)-x);
        sy=first.r*(mix(by,(x*sin(phi)+y*cos(phi))*k,bend)-y);
        first.tilt=size;
      }
      if(!u)return row;
      const pull=this.sign*(dx-sx)/first.r, reveal=this.reveal(pull);
      for(let i=1;i<this.row.length;i++) {
        const f=this.row[i],travel=(reveal-f.column+1)*.5;
        if(travel<=.00001)break;
        const growth=travel>.99999?1:travel,axis=opening(growth);
        // From 82% of this axis through the end of the following one.
        const next=Math.max(0,i===this.row.length-1?(pull-this.span)/.24:travel-1);
        const branch=clip((growth+next-.82)/1.18);
        const sides=next>.99999?1:branch*(.72+.28*branch);
        row.push({...f,x:f.x+sx,y:f.y+sy,opacity:smooth(u/.4),growth,
          hand:[smooth(axis/.2),axis,0,sides]});
      }
      return row;
    }
  }

  function shatter(row,t) {
    if(t<0||t>=1.55||!row.length)return [];
    let seed=98765;
    const random=()=>((seed=(Math.imul(seed,1664525)+1013904223)>>>0)>>>8)/16777216;
    const out=[],head=row.at(-1);
    row.forEach((f,i)=>{
      const r=Math.max(1,f.r*f.tilt*f.growth);
      const [x,y]=f.growth<1?f.arc.screen(f.column-1+f.growth):[f.x,f.y];
      const age=t-(row.length-1-i)*.018, intact=1-smooth(age/.075);
      if(intact)out.push({...f,opacity:f.opacity*intact});
      const count=Math.floor((12+Math.floor(102/row.length))*f.growth);
      for(let j=0;j<count;j++) {
        const a=random()*2*PI,start=r*(.12+random()*.76),speed=.85+random()*4.15;
        const size=.073+.212*random()*random(),spin=random()*8-4,depth=random()*1.1-.48;
        const life=.7+random()*.67,phase=random()*6.28;
        if(age<0||age>=life)continue;
        const travel=(1-Math.exp(-5.8*age))*.68+age*.32,scale=r/Math.max(.48,1-depth*travel);
        const d=start+speed*travel*scale;
        out.push(sprite(x+d*cos(a)+scale*sin(phase+age*4)*age*.23,y+d*sin(a)+scale*age*age*1.45,
          size*scale,a+age*spin,1,smooth(age/.05)*smooth((life-age)/.43),
          .42+.58*Math.abs(cos(phase+age*spin)),j%8===0?2:0));
      }
    });
    if(t<.42) {
      const [x,y]=head.growth<1?head.arc.screen(head.column-1+2*head.growth):[head.x,head.y];
      out.push(sprite(x,y,Math.max(10,head.r*head.tilt)*(1.6+2.5*t),0,1,Math.exp(-6*t)*smooth((.42-t)/.14),1,1));
    }
    return out;
  }

  function preview(t) {
    const r=148,seed=sprite(1090,276,r,-PI/2);
    if(t<1.7) {
      const span=.64*smooth(t/.72)-.16*smooth((t-.83)/.24)+.52*smooth((t-1.07)/.48);
      return draw([seed.x,seed.y-r*span],[seed.x,seed.y+r*span],r/2);
    }
    const reach=1.3*smooth((t-1.7)/.52)+2.82*smooth((t-2.48)/.63)
      -3.89*smooth((t-3.19)/.97)+6.83*smooth((t-4.24)/1.06);
    if(t<2.48&&reach<=.9)return [seed];
    const trail=new Trail(seed,-r,0,1280);
    trail.locked=t>=3.19;
    const row=trail.pull(-(reach+.24*smooth((t-5.3)/.20))*r);
    return t<5.55?row:shatter(row,t-5.55);
  }

  const fingers=[8,12,16,20];
  function measure(p) {
    const wrist=p[0], width=Math.max(8,dist(p[5],p[17]),.77*dist(wrist,p[9]));
    const palm=[0,1].map(k=>[0,5,9,13,17].reduce((s,i)=>s+p[i][k],0)/5);
    return {p,wrist,width,palm,pinch:mid(p[4],p[8]),gap:dist(p[4],p[8])/width,
      closed:fingers.filter(i=>dist(p[i],wrist)<1.08*dist(p[i-2],wrist)).length};
  }

  // Filter only rendered positions, with independent speed estimates per axis.
  class Axis {
    track(x,t,unit) {
      const dt=t-this.t,delta=x-this.prev;
      this.t=t;this.prev=x;
      if(!(dt>0&&dt<.1)){this.speed=0;return this.value=x}
      const v=delta/(unit*Math.max(.008,dt));
      this.speed=mix(this.speed,Math.max(-5,Math.min(5,v)),1-Math.exp(-24*dt));
      const off=Math.abs(x-this.value)/unit;
      const moving=this.speed*delta>0?smooth((Math.abs(this.speed)-.55)/2.3):0;
      const follow=Math.max(smooth((off-.022)/.075),moving*smooth((off-.016)/.032));
      return this.value=off<.001||follow>=1?x:mix(this.value,x,1-(1-follow)*Math.exp(-13.5*dt));
    }
  }
  class Grip {
    interrupt(){this.start=null;this.samples=0}
    closed(h,t) {
      const {p,wrist,width:w,palm}=h;
      if(h.closed===0&&h.gap>.90) {
        if(!this.ref||w>=this.ref.width*.8||t-this.time>.25){this.ref=h;this.time=t}
        return false;
      }
      const recent=t-this.time<.65;
      const scale=recent?Math.max(w,Math.min(1.65*w,this.ref.width)):w;
      const tucked=h.gap<.85&&dist(p[4],palm)<.78*w;
      const across=dist(p[4],p[5])<.62*scale&&dist(p[4],p[8])<.80*scale;
      const curled=i=>dist(p[i],palm)<.82*scale&&dist(p[i],wrist)+.085*w<dist(p[i-2],wrist);
      if(!(tucked||across)||![12,16,20].every(curled))return false;
      if(curled(8))return fingers.reduce((s,i)=>s+dist(p[i],palm),0)<4*.58*scale;
      return recent&&w<.86*this.ref.width&&across&&dist(p[8],p[4])<.36*scale&&
        dist(p[8],p[5])<.65*scale&&dist(p[8],wrist)<.66*dist(this.ref.p[8],this.ref.wrist);
    }
    confirmed(ok,t){
      if(!ok){this.interrupt();return false}
      if(this.start==null){this.start=t;this.samples=0}
      return ++this.samples>=3&&t-this.start>=.05;
    }
  }

  class Sequence {
    constructor(){
      this.i=0;this.row=[];this.axes=Array.from({length:5},()=>new Axis());
      this.grip=new Grip();this.velocity=[0,0];
    }
    held(ok,t,duration){
      if(!ok){this.since=null;return false}
      this.since??=t;return t-this.since>=duration;
    }
    follow(hands,dt) {
      const u=this.unit,old=this.hand;
      const predicted=old.palm.map((x,i)=>x+this.velocity[i]*Math.min(dt,.06));
      const score=h=>dist(h.palm,predicted)+.23*dist(h.wrist,old.wrist)+.25*Math.abs(h.width-u);
      const h=hands.filter(h=>!this.other||dt>=.5||dist(h.wrist,this.other)>.85*u||
        dist(h.palm,predicted)<.8*u).sort((a,b)=>score(a)-score(b))[0];
      if(!h||!(dist(h.palm,predicted)<u*Math.min(3.5,1.6+12*dt)||dist(h.palm,old.palm)<1.35*u||
        (dt>.055&&this.pending&&dist(h.palm,this.pending)<1.55*u&&h.closed<=2))) {
        this.pending=h?.palm;return;
      }
      this.pending=null;this.other=hands.find(v=>dist(v.wrist,h.wrist)>u)?.wrist;
      const scale=Math.max(.012,dt,dist(h.palm,old.palm)/(38*u));
      this.velocity=h.palm.map((x,i)=>dt>.12?0:mix(this.velocity[i],(x-old.palm[i])/scale,.64));
      return this.hand=h;
    }
    drawPair(pair,t) {
      const points=pair.map((h,i)=>h.pinch.map((x,j)=>this.axes[2*i+j].track(x,t,this.unit)));
      this.row=draw(...points,this.unit);
    }
    // Hold the missing contact briefly. An incomplete pair cannot confirm Bloom.
    bridge(hands,t) {
      if(!this.pair||t-this.pairTime>.08)return;
      const pair=this.pair.slice();
      for(const h of hands)if(h.gap<=.76){
        const d=pair.map(v=>dist(v.wrist,h.wrist)),i=d[0]<d[1]?0:1;
        if(d[i]<1.35*this.unit)pair[i]=h;
      }
      this.drawPair(pair,t);
    }
    step(hands,t,width) {
      if(this.i===5)return t-this.born>=1.55?new Sequence():this;
      const dt=t-(this.last??t);
      if(dt>.14)this.since=null;
      // A second detection of one hand cannot count as two pinches.
      if(hands.length===2){
        const [a,b]=hands,w=Math.min(a.width,b.width);
        if(dist(a.wrist,b.wrist)<.42*w&&dist(a.palm,b.palm)<.38*w)hands=[a];
      }
      const pair=hands.length===2;
      if(this.i<3&&(!hands.length||this.i<2&&!pair)){
        this.since=null;
        if(this.i===1)this.bridge(hands,t);
        return dt>(this.i<2?.4:2.4)?new Sequence():this;
      }
      if(this.i<3) {
        this.last=t;
        const gap=Math.max(...hands.map(h=>h.gap));
        if(this.i===0){
          if(!this.held(gap<.56,t,.075))return this;
          this.unit=(hands[0].width+hands[1].width)/2;
          this.i=1;this.since=null;
        }
        if(this.i===1){
          if(this.held(gap>1,t,.25))return new Sequence();
          if(gap>.76){if(gap<=1)this.bridge(hands,t);return this}
        }
        if(pair&&gap<=.76) {
          const cost=([a,b])=>dist(a.wrist,this.pair[0].wrist)+dist(b.wrist,this.pair[1].wrist);
          const reversed=[hands[1],hands[0]];
          this.pair=this.pair&&cost(reversed)<cost(hands)?reversed:hands;
          this.pairTime=t;this.drawPair(this.pair,t);this.since=null;
          const f=this.row.at(-1);
          if(f.kind!==0||f.growth<1){this.i=1;return this}
          this.i=2;this.origin=[f.x,f.y];this.r=f.r;
        }
        const distance=h=>dist(h.palm,this.origin);
        const h=hands.filter(h=>h.closed<=1&&h.gap>(pair?.68:.50)&&distance(h)<.72*this.r)
          .sort((a,b)=>distance(a)-distance(b))[0];
        if(this.held(!!h,t,.085)){
          this.i=3;this.since=null;this.hand=h;this.unit=h.width;
        }
        return this;
      }
      const h=this.follow(hands,dt);
      if(!h){
        this.since=null;this.grip.interrupt();
        return dt>2.4?new Sequence():this;
      }
      this.last=t;
      const dx=h.palm[0]-this.origin[0],dy=h.palm[1]-this.origin[1];
      if(this.i===3) {
        const aim=Math.abs(dx)>.9*this.r&&h.closed<=1&&Math.abs(dy)<Math.abs(dx);
        if(!this.held(aim,t,.045)&&!(aim&&Math.abs(dx)>1.12*this.r))return this;
        this.trail=new Trail(this.row[0],dx,dy,width);
        this.i=4;this.since=null;
      }
      const ready=this.trail.locked&&this.row[1]?.growth>=.5&&Math.abs(this.velocity[0])<=4*this.unit;
      if(dt>.075)this.grip.interrupt();
      const fist=this.grip.closed(h,t);
      if(this.grip.confirmed(ready&&fist,t)){this.i=5;this.born=t}
      else if(!fist)this.row=this.trail.pull(this.axes[4].track(dx,t,this.unit));
      return this;
    }
    art(t){return this.i===5?shatter(this.row,t-this.born):this.row}
  }
  return {preview,draw,Trail,Sequence,measure,shatter};
})();
if(typeof module!=='undefined'&&module.exports)module.exports=Snow;
