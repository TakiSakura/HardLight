// Render into a transparent layer so both effects share the mirrored camera,
// landmark overlay and finger mask. Compile lazily on first Snowflake use.
function snowRenderer(){
  const layer=document.createElement('canvas');
  const gl=layer.getContext('webgl2',{antialias:false,alpha:true,depth:false});
  if(!gl)throw Error('WebGL 2 unavailable');
  const program=gl.createProgram();
  function attach(type,source){
    const shader=gl.createShader(type);
    gl.shaderSource(shader,source);
    gl.compileShader(shader);
    if(!gl.getShaderParameter(shader,gl.COMPILE_STATUS))throw Error(gl.getShaderInfoLog(shader));
    gl.attachShader(program,shader);
    gl.deleteShader(shader);
  }
  attach(gl.VERTEX_SHADER,`/*VERTEX*/`);
  attach(gl.FRAGMENT_SHADER,`/*FRAGMENT*/`);
  gl.linkProgram(program);
  if(!gl.getProgramParameter(program,gl.LINK_STATUS))throw Error(gl.getProgramInfoLog(program));
  gl.useProgram(program);
  const size=gl.getUniformLocation(program,'size');
  gl.enable(gl.BLEND);
  gl.blendFuncSeparate(gl.SRC_ALPHA,gl.ONE_MINUS_SRC_ALPHA,gl.ONE,gl.ONE_MINUS_SRC_ALPHA);
  gl.bindBuffer(gl.ARRAY_BUFFER,gl.createBuffer());
  const stride=20,data=new Float32Array(stride*256);
  gl.bufferData(gl.ARRAY_BUFFER,data.byteLength,gl.DYNAMIC_DRAW);
  for(let k=0;k<5;k++){
    gl.enableVertexAttribArray(k);
    gl.vertexAttribDivisor(k,1);
  }
  layer.onwebglcontextlost=e=>{e.preventDefault();paintSnow=null;draw()};
  return (row,width)=>{
    if(layer.width!==canvas.width||layer.height!==canvas.height){
      layer.width=canvas.width;layer.height=canvas.height;
      gl.viewport(0,0,layer.width,layer.height);
    }
    gl.clear(gl.COLOR_BUFFER_BIT);
    gl.uniform4f(size,layer.width,layer.height,width,720);
    row.forEach((f,i)=>{
      const a=f.arc,j=i*stride;
      data.set([f.x,f.y,f.r,f.angle,f.growth,f.opacity,f.tilt,f.kind],j);
      if(a)data.set([a.sign,a.slope,f.column,a.length,a.pivot,a.curve,a.span,a.depth],j+8);
      else data.fill(0,j+8,j+16);
      if(f.hand)data.set(f.hand,j+16);
      else data.fill(0,j+16,j+20);
    });
    gl.bufferSubData(gl.ARRAY_BUFFER,0,data,0,row.length*stride);
    // Coalesce adjacent strips or quads without changing alpha order.
    for(let i=0,j;i<row.length;i=j){
      const curved=!!row[i].arc;
      for(j=i+1;j<row.length&&!!row[j].arc===curved;j++){}
      for(let k=0;k<5;k++)gl.vertexAttribPointer(k,4,gl.FLOAT,false,stride*4,i*stride*4+k*16);
      gl.drawArraysInstanced(gl.TRIANGLE_STRIP,0,curved?110:4,j-i);
    }
    ctx.drawImage(layer,0,0,W,H);
  };
}

// Low-power / disabled WebGL fallback. Sample the same world-space orbit at
// every tip so adjacent branches still meet, including during the handoff.
function snowVector(row,width){
  const scale=Math.min(W/width,H/720);
  ctx.save();ctx.translate((W-width*scale)/2,(H-720*scale)/2);ctx.scale(scale,scale);
  ctx.strokeStyle='#87f5ff';ctx.fillStyle='#0a9cff75';ctx.lineJoin='round';
  ctx.shadowColor='#008fff';ctx.shadowBlur=7;
  for(const f of row){
    const a=f.arc,h=f.hand,g=f.growth,c=Math.cos(f.angle),s=Math.sin(f.angle);
    function project(x,y){
      if(!a)return [f.x+f.r*(x*c-y*s*f.tilt),f.y+f.r*(x*s+y*c*f.tilt)];
      const [ox,oy,k]=a.column(f.column),[u,v,w]=a.column(f.column-1+(x+1)*g);
      let dx=u-ox,dy=v-oy+y*g*w;
      if(h?.[2]){
        const cs=Math.cos(h[3])*f.tilt/k,sn=Math.sin(h[3])*f.tilt/k;
        [dx,dy]=[lerp(dx*cs-dy*sn,x*h[0]-y*h[1],h[2]),lerp(dx*sn+dy*cs,x*h[1]+y*h[0],h[2])];
      }
      return [f.x+f.r*a.sign*dx,f.y+f.r*dy];
    }
    ctx.globalAlpha=f.opacity;ctx.lineWidth=clamp(f.r*.013,1,2.4);
    if(f.kind===1){aura([f.x,f.y],f.r,['#efffff','#12afff00'],f.opacity);continue}
    for(let i=0;i<6;i++){
      const axis=i%3===0;
      if(!axis&&f.kind>0)continue;
      const p=f.kind===-1?h[axis?1:3]:g,reach=axis?1:p*(2-p);
      const w=f.kind===3?0:ease((p-(axis?.14:.51))/(axis?.76:.49));
      const angle=i*Math.PI/3,ca=Math.cos(angle),sa=Math.sin(angle);
      const point=(x,y)=>project(x*reach*ca-y*w*sa,x*reach*sa+y*w*ca);
      ctx.beginPath();ctx.moveTo(...point(0,0));ctx.lineTo(...point(1,0));ctx.stroke();
      if(!w)continue;
      ctx.beginPath();
      for(const [x,y] of [[.19,0],[.30,.13],[.44,0],[.69,.226],[.78,.078],[1,0],[.78,-.078],[.69,-.226],[.44,0],[.30,-.13]])ctx.lineTo(...point(x,y));
      ctx.closePath();ctx.fill();ctx.stroke();
    }
  }
  ctx.restore();
}
let paintSnow;
function drawSnow(){
  background();grid.style.opacity='0';
  const row=live?state.snow?.art(performance.now()/1000):Snow.preview(p);
  if(row?.length){
    if(!paintSnow){
      try{paintSnow=snowRenderer()}
      catch(error){console.warn('Snowflake using Canvas 2D',error);paintSnow=snowVector}
    }
    paintSnow(row,live?state.ar*720:1280);
    if(live&&state.i<5&&$('fingerMask').checked){
      ctx.save();
      for(const h of state.hands)maskFingers(h,clamp(h.width*Math.min(W/state.ar,H),22,180));
      ctx.restore();
    }
  }
  if(live)skeleton();
}
