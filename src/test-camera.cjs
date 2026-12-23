const assert = require('node:assert/strict');
const vm = require('node:vm');
const fs = require('node:fs');
const calls = [];
let failure;
const mediaDevices = {
 async getUserMedia(options) {
   calls.push(options);
   if(failure){const name=failure;failure=null;throw Object.assign(new Error(name),{name})}
   return 'stream'
 },
 async enumerateDevices(){
   return [{kind:'audioinput',deviceId:'mic'},{kind:'videoinput',deviceId:'usb'},{kind:'videoinput',deviceId:'phone'}]
 }
};
const context={navigator:{mediaDevices},session:1};
const camera=vm.runInNewContext(fs.readFileSync(__dirname+'/capture.js','utf8')+'\n;({openVideo,videoInputs})',context);
(async()=>{
 assert.equal(await camera.openVideo(null,1),'stream');
 assert.equal(calls[0].audio,false);
 assert.equal(calls[0].video.deviceId,undefined);
 assert.equal(calls[0].video.frameRate.min,undefined);
 assert.equal((await camera.videoInputs()).length,2);
 failure='OverconstrainedError';
 await camera.openVideo('usb',1);
 assert.equal(calls[2].video.deviceId.exact,'usb');
 assert.equal(calls[2].video.frameRate,undefined);
 failure='NotAllowedError';
 await assert.rejects(camera.openVideo('phone',1),{name:'NotAllowedError'});
 assert.equal(calls.length,4);
 delete mediaDevices.enumerateDevices;
 assert.equal((await camera.videoInputs()).length,0);
 console.log('PASS: default camera, device selection, format fallback, permission denial, missing enumeration')
})().catch(e=>{console.error(e);process.exitCode=1});
