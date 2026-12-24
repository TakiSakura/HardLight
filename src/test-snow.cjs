// Deterministic 21-point tracks, in mirrored 1280 x 720 coordinates.
const assert=require('node:assert/strict');
const Snow=require('./snow.js');
function hand(x,y,pose='open'){
  const p=Array.from({length:21},()=>[x,y]);
  p[0]=[x,y+80];
  for(const i of [5,9,13,17]){
    const u=x+((i-5)/4-1.5)*100/3;
    p[i]=[u,y-20];p[i+1]=[u,y-55];p[i+2]=[u,y-80];
    p[i+3]=pose==='fist'?[x+(u-x)*.6,y+20]:[u,y-105];
  }
  p[4]=pose==='fist'?[x-20,y]:[x+76,y+20];
  if(pose==='pinch'){p[4]=[x+4,y];p[8]=[x-4,y]}
  return Snow.measure(p);
}
function replay(hz,dir){
  let s=new Snow.Sequence(),frame=0;
  const root=dir>0?190:1090;
  function input(...hands){
    if(frame%2)hands.reverse();
    s=s.step(hands,frame++/hz,1280);
  }
  function hold(sec,...hands){for(let i=0;i<Math.ceil(sec*hz);i++)input(...hands)}
  const pinch=dy=>hand(root,300+dy,'pinch');
  hold(.16,pinch(-70),pinch(-71));assert.equal(s.i,0);
  input(pinch(-70),pinch(70));assert.equal(s.i,0);
  hold(.16,pinch(-70),pinch(70));assert.equal(s.i,1);
  const angle=s.row.at(-1).angle;
  hold(.14,pinch(-70),pinch(70));assert.equal(s.row.at(-1).angle,angle);
  input(pinch(-210));assert.equal(s.i,1);
  input(pinch(-204),pinch(204));assert.equal(s.i,2);
  input(pinch(-124),pinch(124));assert.equal(s.i,1);
  input(pinch(-201),pinch(201));assert.equal(s.i,2);
  const palm=(dx,pose)=>hand(root+dx*dir,300,pose);
  hold(.18,palm(0));assert.equal(s.i,3);
  hold(.16,palm(130));assert.equal(s.i,3);
  for(let i=14;i<=90;i++)input(palm(10*i));
  assert.equal(s.i,4);assert(s.trail.locked);
  const row=s.row.map(f=>[f.x,f.y]);
  hold(.15,palm(900,'pinch'));assert.equal(s.i,4);
  hold(.12);assert.equal(s.i,4);
  for(let i=90;i>2;i--)input(palm(10*i));
  assert.equal(s.row.length,1);assert.equal(s.row[0].hand,undefined);
  for(let i=2;i<=90;i++)input(palm(10*i));
  hold(.20,palm(900));assert.deepEqual(s.row.map(f=>[f.x,f.y]),row);
  input(palm(900,'fist'));input(palm(900,'fist'));input();
  assert.equal(s.i,4);
  hold(.16,palm(900,'fist'));assert.equal(s.i,5);
  assert(s.art(s.born+.21).length>100);
  hold(1.6);assert.equal(s.i,0);assert.equal(s.row.length,0);
}
for(const hz of [24,30,60,120])for(const sign of [-1,1])replay(hz,sign);
const seed=Snow.draw([155,132],[155,428],74)[0];
const trail=new Snow.Trail(seed,145,0,1280);
const pull=s=>trail.pull(trail.column(s)[0]*seed.r);
trail.pull(3*seed.r); // Complete the rotation before testing the arc inverse.
assert.equal(pull(2.6)[1].hand[3],0);
assert(pull(2.8)[1].hand[3]>0);
assert(pull(4.9)[1].hand[3]<1);
assert.equal(pull(5)[1].hand[3],1);
assert.equal(trail.pull((trail.span+.24)*seed.r).at(-1).hand[3],1);
for(let i=0;i<=432;i++){
  const row=Snow.preview(i/60);
  assert(row.length<=256);
  for(const f of row)assert([f.x,f.y,f.r,f.angle,f.tilt,f.opacity,f.growth,...(f.hand||[])].every(Number.isFinite));
}
assert.deepEqual(Snow.preview(7.2),[]);
console.log('PASS: both sweep directions at 24/30/60/120 fps, reversible growth, arc lock, missing hands, fist, reset and 432 preview frames');
