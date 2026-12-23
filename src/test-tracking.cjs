// Run with node src/test-tracking.cjs. No browser, camera, recording or network required.
const fs = require('node:fs');
const vm = require('node:vm');
const assert = require('node:assert/strict');
const read = file => fs.readFileSync(__dirname + '/' + file,'utf8');
const template = read('template.html'), camera = read('camera.js');
const slice = (src,a,b) => src.slice(src.indexOf(a),src.indexOf(b,src.indexOf(a)));
const logic = [
  slice(template,'const clamp=','const pathIcon'),
  slice(template,'const sub=','function rotate('),
  slice(camera,'const dist=','let live='),
  slice(camera,'const names=','function mapped('),
  slice(camera,'const dot3=','function senseTurn'),
  read('contacts.js')
].join('\n');
const api = vm.runInNewContext(logic + `
 let state,side=1,p,twist,active,ignition;
 function update(){}
 fresh();
 ({fresh,threadAnchor,restoreCrop,recoverEdge,contactHand,sampleContacts,shownContacts,visiblePose,feature,assign,processHands,s:()=>state})`, {Math});
const u=.14;
function hand(x,label='Right'){
 const pts=Array.from({length:21},(_,i)=>({x:1-x,y:.59-i%4*.02,z:0}));
 Object.assign(pts[0],{y:.7});
 pts[5].x-=.07;pts[17].x+=.07;
 for(const i of [4,8,12,20]){
   const dx=i===20?.065:i===12?0:-.06;
   pts[i].x+=dx;pts[i].y=.48;
   pts[i-1].x+=dx;pts[i-1].y=.51;
 }
 return {label,score:.99,pts}
}
const sample=(raw,old,t)=>api.contactHand(api.feature(raw,1),old,u,t,true,false,25);
const start=sample(hand(.4),null,0);
const glitch=hand(.4);
glitch.pts[12].x-=.48;
glitch.pts[20].x-=.02;
const protectedHand=sample(glitch,start,25);
assert(protectedHand.uncertain[2]);
assert(Math.abs(protectedHand.xy[2][0]-.4)<.01,'A spike must not drag the middle finger away');
assert(protectedHand.xy[3][0]>start.xy[3][0]+.01,'A valid little finger must stay responsive');
assert(!sample(hand(.4),protectedHand,50).uncertain.length);
const moving=sample(hand(.44),sample(hand(.42),start,25),50);
assert(moving.lead[0]>0 && moving.lead[0]<=.106*u);
assert(!sample(hand(.44),moving,75).lead,'No extrapolation after a stop');
assert(!sample(hand(.42),moving,75).lead,'No extrapolation after a reversal');
const pair=[hand(.61),hand(.39,'Left')];
Object.assign(api.s(),{i:3,unit:u,wide:true,track:pair.map(h=>api.feature(h,1))});
const duplicate=[hand(.61),hand(.60,'Left')];
api.s().seen=duplicate.map(h=>api.feature(h,1));
assert.equal(api.assign(duplicate,1,0),null,'Duplicate wrist must not trigger crossing');
api.s().i=7;
for(let t=0;t<=200;t+=25)api.processHands(pair,1,t);
assert.equal(api.s().i,1,'One sustained pinch should start a new pull');
console.log('PASS: contact isolation, recovery, prediction, stop, reversal, duplicate wrist, restart');

// With an upside-down palm, handedness is unreliable. A close wrist must
// keep the object even if the classifier confidently changes its answer.
const held=api.s();
Object.assign(held,{i:6,unit:u,owner:'Right',track:[api.feature(hand(.62),1),null],
 pose:{A:api.feature(hand(.62),1),B:null},seal:1,hand:1,shrink:0});
function match(list,t){
 held.seen=list.map(h=>api.feature(h,1));
 return api.assign(list,1,t)
}
for(let t=0;t<1200;t+=20){
 const x=.62+.08*Math.sin(t/300);
 const owner=hand(x,'Left');
 const pair=match([hand(.17,'Right'),owner],t);
 assert(pair && Math.abs(pair[0].joints[0][0]-x)<1e-6,'A nearby wrist takes priority over a distant label');
 held.track=pair;
}
assert.equal(match([hand(.05,'Left')],1220),null,'A distant unrelated hand must not inherit the crystal');
for(const t of [1250,1650,2750]){
 api.processHands([],1,t);
 assert(!held.hide&&held.i===6&&held.pose,'A real dropout must keep the held object');
}
assert(match([hand(.56)],2770),'Reacquire the original hand after an interruption');
console.log('PASS: held-palm continuity, label reversal, unrelated hand, dropout and reacquisition');

// A straight index over two projected palm widths away is a valid contact.
function grip(x=.68,y=.44){
 const j=Array.from({length:21},()=>[.5,.55]);
 Object.assign(j,{0:[.5,.6],1:[.52,.58],2:[.55,.57],3:[.58,.55],4:[.61,.54],
   5:[.55,.53],6:[.607,.48],7:[.65,.46],8:[x,y],9:[.5,.51],17:[.45,.53]});
 return {joints:j,width:.1,measured:[j[4],j[8],j[12],j[20]],triDepth:[0,0,0]}
}
let trackedGrip=null,clock=0;
function pull(h){
 trackedGrip=api.contactHand(h,trackedGrip,.1,clock+=17,false,false);
 return trackedGrip
}
for(let i=0;i<90;i++){
 const c=pull(grip());
 assert(!c.uncertain[1]&&Math.abs(c.xy[1][0]-.68)<1e-6,'Extended index stays on the tip');
}
for(let i=0;i<20;i++){
 const x=i%2?.68:.665;
 const c=pull(grip(x));
 assert(Math.abs(c.xy[0][0]-.61)<1e-6&&!c.lead,'Moving just the index must not drag the thumb');
 assert(Math.abs(c.xy[1][0]-x)<.001,'Follow index motion within one sample');
 for(let axis=0;axis<2;axis++)assert(Math.abs(c.xy[4][axis]-(c.xy[0][axis]+c.xy[1][axis])/2)<1e-9);
}
for(let i=0;i<12;i++){
 const c=pull(grip(.93));
 assert(c.uncertain[1]&&Math.abs(c.xy[1][0]-.68)<.001,'Repeated spikes must not shorten the finger');
}
assert(!pull(grip()).uncertain[1],'Recover on the first valid frame');
const prep={i:0,hands:[grip(),grip()],unit:.1};
api.sampleContacts(prep,0,10);
const mid=api.shownContacts(prep.contacts,10)[1].xy[4];
prep.i=1;prep.pose={A:grip(),B:grip()};
api.sampleContacts(prep,17,27);
assert.deepEqual(api.visiblePose(prep,27).B.pinPoint,mid,'No jump from the pinch indicator to the line');
prep.i=2;prep.face=true;prep.pose.B=grip(.66);
api.sampleContacts(prep,34,44);
assert(Math.abs(api.visiblePose(prep,44).B.tips[1][0]-.66)<1e-6,'Show corners on the first open frame');
console.log('PASS: extended grip, isolated finger, sustained spikes, pinch continuity, immediate opening');

api.fresh();
function raisedHands(offset){
 const a=hand(.58),b=hand(.42,'Left');
 for(const pt of a.pts)pt.y-=.3;
 b.pts[8].x+=offset;
 if(offset<.2){
   b.pts[7].x+=offset;
   b.pts[6].x+=offset*.75;
 }
 return [a,b]
}
const lift=raisedHands(0);
Object.assign(api.s(),{i:1,unit:u,start:.1,pin:[true,true],track:lift.map(h=>api.feature(h,1))});
api.processHands(raisedHands(.33),1,20);
assert.equal(api.s().i,1,'An isolated outlier cannot open the membrane');
api.processHands(raisedHands(.12),1,40);
assert.equal(api.s().i,2,'A valid spread while lifting opens the membrane');
assert(api.s().face);
api.processHands(raisedHands(0),1,60);
assert(!api.s().face&&api.s().i===2,'Pinching back closes the face without a handoff');
console.log('PASS: reject false spread, lift, open and close');

// Thread midpoint noise, smooth translation and a release into the sheet.
let thread,prior,amplitude=0;
function advanceThread(t,x,noise=0){
 const raw=hand(x);
 raw.pts[4].x+=noise;raw.pts[8].x+=noise;
 const h=api.feature(raw,1);
 prior=api.contactHand(h,prior,u,t,false,false);
 thread=api.threadAnchor(h,prior,thread,u,t);
 return thread.xy[0]
}
const fixed=advanceThread(0,.5);
for(let i=1;i<=30;i++){
 amplitude=Math.max(amplitude,Math.abs(advanceThread(i*17,.5,i%2?.003:-.003)-fixed));
}
assert(amplitude<.0015,'Stationary pinch noise should be attenuated');
for(let i=1;i<=12;i++)advanceThread((30+i)*17,.5+i*.01);
assert(Math.abs(thread.xy[0]-fixed-.12)<.006,'Do not trail a moving hand by a full frame');
assert(Math.abs(advanceThread(43*17,.62)-fixed-.12)<.006,'No excursion when the hand stops');

// A side view makes the middle finger look longer than two palm widths.
const tilted=grip();
tilted.joints[9]=[.54,.52];tilted.joints[10]=[.60,.47];
tilted.joints[11]=[.65,.45];tilted.joints[12]=[.68,.43];
tilted.measured[2]=tilted.joints[12];
let last;
for(let t=0;t<=1200;t+=20)last=api.contactHand(tilted,last,.1,t,true,false);
assert(!last.uncertain[2]&&Math.abs(last.xy[2][0]-.68)<1e-6,'Do not retract a straight middle finger');
const spike=structuredClone(tilted);
spike.joints[11][0]-=.09;spike.measured[2][0]-=.09;
const rejected=api.contactHand(spike,last,.1,1220,true,false);
assert(rejected.uncertain[2]&&Math.abs(rejected.xy[2][0]-.68)<1e-6,'Reject a one-frame joint and tip switch');
assert(!api.contactHand(tilted,rejected,.1,1240,true,false).uncertain[2]);

// Auxiliary crop coordinates are unmirrored camera coordinates, including z.
for(const left of [0,.55]){
 const restored=api.restoreCrop({pts:[{x:.5,y:.25,z:-.1}]},left);
 assert(Math.abs(restored.pts[0].x-(left+.225))<1e-9);
 assert(Math.abs(restored.pts[0].z+.045)<1e-9);
 assert.equal(restored.pts[0].y,.25)
}
api.fresh();
const edge=api.s(),outer=[hand(.84),hand(.16,'Left')].map(r=>api.feature(r,1));
Object.assign(edge,{i:4,wide:true,ar:1,unit:u,track:outer,pose:{A:outer[0],B:outer[1]},seal:0});
api.processHands([hand(.17,'Left')],1,100);
edge.edgeResult={id:0,t:100,raw:hand(.81,'Left')};
api.processHands([hand(.18,'Left')],1,120);
assert.equal(edge.edgeAt,120);
assert.equal(edge.i,4,'A crop may restore a contact but cannot trigger handoff');
assert(Math.abs(edge.pose.A.joints[0][0]-.81)<1e-6);
const good=edge.pose.A;
edge.edgeResult={id:0,t:120,raw:hand(.75)};
api.processHands([hand(.18,'Left')],1,240);
assert.equal(edge.pose.A,good,'Ignore a late auxiliary frame');
api.processHands([hand(.19,'Left')],1,600);
assert(!edge.hide&&edge.pose.B.joints[0][0]>.18,'Continue the visible side during a brief loss');
api.processHands([],1,950);
assert(edge.hide,'Do not leave the last unsealed pose frozen indefinitely');
console.log('PASS: thread stability and latency, sideways weave, joint switch, crop recovery and timeout');
