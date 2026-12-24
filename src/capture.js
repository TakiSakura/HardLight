// Let the browser negotiate a supported format. Only explicit camera
// selection is mandatory, so a 30 fps webcam can open on the first call.
async function openVideo(device,id){
 const selection=device?{deviceId:{exact:device}}:{facingMode:{ideal:'user'}};
 const request=video=>navigator.mediaDevices.getUserMedia({audio:false,video});
 try{
   return await request({...selection,width:{ideal:1920},height:{ideal:1080},frameRate:{ideal:60}})
 }catch(error){
   if(id!==session||!['OverconstrainedError','ConstraintNotSatisfiedError'].includes(error.name))throw error;
   return request(device?selection:true)
 }
}
async function videoInputs(){
 try{
   const devices=await navigator.mediaDevices.enumerateDevices();
   return devices.filter(d=>d.kind==='videoinput'&&d.deviceId)
 }catch{return []}
}
let videoCallback=null,perfCounts,paintId=0;
// Use a short window to shed load and a much longer one to restore detail.
// This affects the inference copy only. Never queue another frame behind the current one.
const widths=[768,960,1280];
let level,slow,fast;
function tuneAnalysis(ms,count){
 if(backend!=='GPU')return;
 const weaving=!state.snow&&(state.i===3||state.i===4);
 if(weaving&&level>1)level=1;
 slow=ms>16.5&&count===2?slow+1:Math.max(0,slow-1);
 fast=ms<12&&count===2?fast+1:0;
 if(slow>=6||fast>=90){
   level=clamp(level+(slow>=6?-1:1),0,weaving?1:2);
   slow=fast=0
 }
}
function clearRates(){
 level=1;slow=fast=0;
 perfCounts={t:performance.now(),input:0,detect:0,draw:0,latency:0,width:0,lag:0,paint:0,painted:0};
 for(const key of ['input','detect','draw'])$('fps-'+key).textContent='—';
 $('format').textContent='Requesting 1080p · 60 fps';
 $('timings').textContent='';$('engine').textContent='Waiting for camera…'
}
function reportRates(now){
 const c=perfCounts,dt=now-c.t;
 if(dt<1000)return;
 if(c.detect){
   const ms=c.latency/c.detect;
   $('engine').textContent=backend+' · Input width '+c.width+' px · '+ms.toFixed(1)+' ms/frame';
   $('timings').textContent='Video to detection '+(c.lag/c.detect).toFixed(1)+' ms'+
     (c.painted?' · Render wait '+(c.paint/c.painted).toFixed(1)+' ms':'');
   c.latency=c.lag=c.paint=c.painted=0
 }
 for(const k of ['input','detect','draw']){
   $('fps-'+k).textContent=String(Math.round(1000*c[k]/dt));c[k]=0
 }
 c.t=now
}
// This clock only paints. Tracking stays on the worker and never blocks the next camera callback.
function paintLoop(now){
 paintId=0;
 if(!live&&(playing||mode!==0||p<5.5))return;
 // Follow display vsync. When there is no motion, repaint only on new results.
 const c=live&&state.contacts,v=live&&state.tween;
 // Always draw the final point of a transition, even if a display tick was skipped.
 const end=Math.max(c?c.begin+(c.predict?73:c.ms):0,v?v.time+v.ms:0);
 const animate=!live||state.dirty||state.snow?.i===5||state.extinction&&mode===0||state.pose&&!state.hide&&(
   (state.renderedAt||0)<end||mode===0&&state.i>=5);
 // Never defer a new measurement. When inference is behind, skip only
 // intermediate light-effect frames to leave GPU time for hand tracking.
 const defer=live&&!state.dirty&&state.latency>32&&now-state.renderedAt<11;
 if(animate&&!defer){
   if(live){
     state.renderedAt=performance.now();
     if(perfCounts.returnedAt!=null){
       perfCounts.paint+=state.renderedAt-perfCounts.returnedAt;
       perfCounts.painted++;perfCounts.returnedAt=null
     }
   }
   draw();
   if(live){state.dirty=false;perfCounts.draw++}
 }
 if(live)reportRates(now);
 // The static preview has no animated reflection. Stop after drawing
 // the last frame of the seal, and resume on the next interaction.
 else if(ignition<0||now*.001-ignition>=.78)return;
 paintId=requestAnimationFrame(paintLoop)
}
function requestPaint(){
 if(live&&!perfCounts)clearRates();
 if(!paintId&&(live||!playing&&mode===0&&p>=5.5))paintId=requestAnimationFrame(paintLoop)
}
function sampleCamera(id){
 let latest=0,seen=-1,ready=false,serial=0,sent=0,previousCount=null;
 const small=typeof OffscreenCanvas==='function'?new OffscreenCanvas(1,1):null;
 const cx=small?.getContext('2d',{alpha:false,desynchronized:true});
 async function dispatch(){
   if(!ready||busy||sent===serial||id!==session||video.readyState<2)return;
   busy=true;sent=serial;
   const t=performance.now();
   perfCounts.sampledAt=latest;
   let frame;
   try{
     // Only the analysis copy is resized. The mirrored camera preview stays at native resolution.
     const w=video.videoWidth,h=video.videoHeight;
     const ratio=Math.min(1,(backend==='GPU'?widths[level]:768)/Math.max(w,h));
     const width=Math.round(w*ratio),height=Math.round(h*ratio);
     if(cx&&small.transferToImageBitmap){
       if(small.width!==width||small.height!==height){small.width=width;small.height=height}
       cx.drawImage(video,0,0,small.width,small.height);
       frame=small.transferToImageBitmap()
     }else frame=await createImageBitmap(video);
     if(id!==session){frame.close();return}
     perfCounts.width=frame.width;
     worker.postMessage({frame,t},[frame]);
     watchWorker(id,worker,5000)
   }catch(e){frame?.close();if(id===session)stopCam('Could not read video frame: '+e.message)}
 }
 function tick(now,meta){
   if(id!==session)return;
   if(video.requestVideoFrameCallback)videoCallback=video.requestVideoFrameCallback(tick);
   else rafCam=requestAnimationFrame(tick);
   if(video.readyState<2)return;
   const count=meta?.presentedFrames??video.getVideoPlaybackQuality?.().totalVideoFrames;
   if(count!=null&&(count>0||previousCount!=null)){
     if(count===previousCount)return;
     perfCounts.input+=previousCount===null?1:Math.max(1,count-previousCount);
     previousCount=count
   }else{
     if(seen===video.currentTime)return;
     seen=video.currentTime;perfCounts.input++
   }
   latest=performance.now();serial++;dispatch()
 }
 if(video.requestVideoFrameCallback)videoCallback=video.requestVideoFrameCallback(tick);
 else rafCam=requestAnimationFrame(tick);
 return ()=>{
   ready=true;
   // At most one inference in flight. Read the newest video frame instead of queuing stale bitmaps.
   dispatch()
 }
}
