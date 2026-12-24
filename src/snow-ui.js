const snowStages=[
  ['Pinch','Bring both hands close together. Pinch thumb and index finger on each hand.',0,.18,'M3 22 11 14 3 6M29 22 21 14 29 6M11 14H21'],
  ['Draw','Keep pinching and pull apart until the snowflake opens fully. Move back to shrink it.',.24,1.28,'M16 3V29M10 9 16 3 22 9M10 23 16 29 22 23'],
  ['Bloom','Release the pinches. Hold one open palm over the center of the snowflake.',1.55,1.64,'M16 2V30M4 9 28 23M4 23 28 9M12 5 16 9 20 5M12 27 16 23 20 27'],
  ['Sweep','Sweep that open hand sideways past the outer tips. Keep going to lock the arc.',1.7,1.99,'M4 10Q12 23 28 17M23 12 28 17 24 23'],
  ['Chain','Move out to grow the chain. Pull back to retract it along the same arc.',2.06,5.54,'M2 10Q16 26 30 10M6 8V20M2 14H10M16 12V24M11 18H21M26 8V20M22 14H30'],
  ['Shatter','Pause with the chain extended, then close your hand into a tight fist.',5.55,5.75,'M5 5 12 8 10 13ZM22 2 18 12 25 8ZM6 23 13 20 11 28ZM20 18 28 22 22 27Z']
];
let snowMode=false;
const crystalHelp=$('livePanel').querySelector('p').textContent;
const snowBoxes=snowStages.map(([name,note,start,stop,icon],i)=>{
  const box=document.createElement('div'),end=snowStages[i+1]?.[2]??7.2;
  box.className='stage';
  box.innerHTML=pathIcon(icon)+'<div class="control"><div class="row"><button><small>0'+(i+1)+'</small>'+name+'</button><output></output></div><input type="range" min="0" max="1000" aria-label="'+name+'"></div>';
  box.querySelector('input').oninput=e=>seek(lerp(start,end,e.target.value/1000));
  box.onclick=e=>{if(e.target.tagName!=='INPUT')seek(stop)};
  $('snowSteps').append(box);
  return box;
});
function snowSkip(delta){seek(snowStages[clamp(active+delta,0,5)][3])}
function snowScrub(e){
  const bounds=canvas.getBoundingClientRect();
  seek(7.2*(e.clientX-bounds.left)/bounds.width);
}
function snowUpdate(){
  active=snowStages.findLastIndex(stage=>p>=stage[2]);
  snowBoxes.forEach((b,i)=>{
    const start=snowStages[i][2],end=snowStages[i+1]?.[2]??7.2;
    const f=clamp((p-start)/(end-start));
    b.classList.toggle('sel',i===active);
    range(b.querySelector('input'),Math.round(f*1000));
    b.querySelector('output').textContent=Math.round(f*100)+'%';
  });
  $('title').textContent='0'+(active+1)+'  /  '+snowStages[active][0];
  $('note').textContent=snowStages[active][1];
  $('readout').textContent='Snowflake · Preview';
  $('hint').textContent='Drag to scrub · Space to play or pause';
  range($('track'),Math.round(p*1000));$('pct').textContent=Math.round(p*100/7.2)+'%';
  $('play').textContent=playing?'Ⅱ':'▶';
  draw();
}
function snowInput(hands,aspect,time){
  const s=state;
  s.ar=aspect;s.seen=s.hands=hands.map(h=>feature(h,aspect));
  const points=s.hands.map(h=>Snow.measure(h.pts.map(v=>mul(v,720))));
  s.snow=(s.snow??new Snow.Sequence()).step(points,time/1000,aspect*720);
  s.i=s.snow.i;s.msg='';s.dirty=true;
  snowLiveUI();requestPaint();
}
function snowLiveUI(){
  const {i,seen,msg,snow}=state;
  const now=performance.now();
  if(state.uiStage===i&&now-state.uiTime<50)return;
  state.uiTime=now;state.uiStage=i;
  const guide=snowStages[i][1],missing=seen.length<(i<2?2:1);
  $('title').textContent=snowStages[i][0];
  $('note').textContent=msg||guide;
  $('readout').textContent=i===5?'Shattering':missing?'Waiting':'Tracking';
  $('hint').textContent=msg||(missing&&i<5?(i<2?'Show both hands':'Bring your palm back'):guide);
  $('count').textContent=seen.length+(seen.length===1?' hand':' hands');
  $('progress').textContent=(i+1)+' / 6';
  [...$('guide').children].forEach((node,j)=>node.className=i===j?'current':i>j?'done':'');
  $('wrists').hidden=true;
  const f=snow?.row.at(-1);
  const growth=i===1?(f?.kind===0?f.growth:0):i===4?(snow.row.length-1+f.growth)/snow.trail.row.length:i===0?seen.filter(h=>h.gap<.56).length/2:1;
  $('meter').firstChild.style.width=100*growth+'%';
  $('metrics').textContent=i===4?(snow.trail.locked?'Arc locked · Pause and make a fist to shatter.':'Keep sweeping to lock the arc.'):guide;
}
function chooseEffect(snow){
  if(snow===snowMode)return;
  snowMode=snow;playing=false;drag=null;ignition=-1;cancelAnimationFrame(raf);
  document.body.classList.toggle('snow',snow);
  $('chooseCrystal').setAttribute('aria-pressed',String(!snow));
  $('chooseSnow').setAttribute('aria-pressed',String(snow));
  $('snowPanel').hidden=!snow;
  $('stageCount').textContent=snow?'06 STAGES':'07 STAGES';
  $('track').max=snow?7200:7000;
  $('hint').textContent=manualHint;
  canvas.setAttribute('aria-label',snow?'Snowflake preview. Drag to scrub.':'Interactive 3D crystal. Drag to rotate.');
  $('guide').innerHTML=(snow?snowStages.map(a=>a[0]):names).map((n,i)=>'<div><small>0'+(i+1)+'</small>'+n+'</div>').join('');
  $('livePanel').querySelector('p').textContent=snow?'Leave room to sweep across the frame. Either hand can catch the snowflake. Press Space to restart.':crystalHelp;
  side=1;
  const initial={p:snow?snowStages[4][3]:4,active:snow?4:3,twist:[0,0],mode:0,yaw:0,pitch:0,zoom:1};
  if(live){
    saved=initial;fresh();state.msg='';
    if(snow)stopEdgeTracker();
    else if(worker)initEdgeTracker(asset('worker'),visionAssets());
  }
  else{p=initial.p;active=initial.active;twist=initial.twist;yaw=pitch=0;zoom=1}
  setMode(0);update();
}
function switchEffect(snow){
  chooseEffect(snow);
  const url=new URL(location.href);
  if(snow)url.searchParams.set('mode','snowflake');else url.searchParams.delete('mode');
  if(location.protocol!=='file:')history.replaceState(null,'',url);
}
$('chooseSnow').onclick=()=>switchEffect(true);
$('chooseCrystal').onclick=()=>switchEffect(false);
chooseEffect(new URLSearchParams(location.search).get('mode')==='snowflake');
