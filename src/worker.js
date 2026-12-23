self.exports={};
let model;
onmessage=async({data:d})=>{
 try{
 if(d.init){
  for(let key of ['bundle','wasm','loader'])d[key]=URL.createObjectURL(new Blob([d[key]],{type:key==='wasm'?'application/wasm':'text/javascript'}));importScripts(d.bundle);
  model=await self.exports.HandLandmarker.createFromOptions({wasmLoaderPath:d.loader,wasmBinaryPath:d.wasm},{baseOptions:{modelAssetBuffer:d.task,delegate:d.delegate},runningMode:"VIDEO",numHands:d.single?1:2,minHandDetectionConfidence:.48,minHandPresenceConfidence:.45,minTrackingConfidence:.5});
  postMessage({ready:true})
 }else{
  const r=model.detectForVideo(d.frame,d.t);
  postMessage({hands:r.landmarks.map((pts,i)=>({pts,label:r.handedness[i][0].categoryName,score:r.handedness[i][0].score})),t:d.t})
 }
 }catch(e){postMessage({error:String(e)})}finally{d.frame?.close()}
}
