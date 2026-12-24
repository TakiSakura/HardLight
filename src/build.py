from pathlib import Path
import base64, os
os.chdir(Path(__file__).resolve().parent)
def read(f):return Path(f).read_text(encoding='utf-8')
def data(f):return base64.b64encode(Path(f).read_bytes()).decode()
s=read('template.html')
s=s.replace('</style>',read('camera.css')+'</style>').replace('<nav>','<nav><button id="camera">Start camera</button>').replace('<canvas aria-label','<video muted playsinline autoplay></video><canvas aria-label')
s=s.replace('<aside>','<aside>'+read('panel')).replace('<script>', '<div id="msg" role="status" hidden></div><script>')
s=s.replace('function seek(x,i){','function seek(x,i){if(live)return;').replace('function play(){','function play(){if(live)return;').replace('canvas.onpointerdown=e=>{','canvas.onpointerdown=e=>{if(live)return;').replace('canvas.onwheel=e=>{','canvas.onwheel=e=>{if(live)return;').replace("window.onkeydown=e=>{","window.onkeydown=e=>{if(live)return;")
s=s.replace("if(live)return;if(['INPUT'", "if(live){if(e.code==='Space'&&!['SELECT','INPUT'].includes(e.target.tagName)){e.preventDefault();if(!e.repeat)$('reset').click()}return}if(['INPUT'")
# Apply the three-point design to the manual preview as well as the camera render.
s=s.replace("M2 7L15 16 2 24ZM30 8L17 16 30 26ZM2 19L15 16M30 20L17 16","M2 6L16 16 2 26 7 16ZM7 16H25M30 6L16 16 30 26 25 16Z")
s=s.replace("tip=[s*(.055+.055*open)*(1-turn),-s*(h*turn+.035*(1-turn)),0]", "tip=[0,-s*h*turn,0]")
s=s.replace("lerp(.032,.16+.54*bloom,open)", "lerp(.032,.14+.93*bloom,open)")
s=s.replace("const angles=[.18,1.96,3.04,4.57];","const angles=[-PI/6,PI/2,7*PI/6,11*PI/6];").replace("-.36+j*PI*.5,turn","-.36+j*PI*2/3,turn")
s=s.replace("s*[.03,.28,-.26,-.42][j]*open*(1-turn)", "s*(.18-.84*sin(angle))*open*(1-turn)")
s=s.replace("if(t>=6&&j===3)end=rim[0].slice();","if(t>=2.7&&j===3)end=mix(end,rim[0],ease((t-2.7)/.3));")
s=s.replace("function draw(){", "function coneStage(){return live?state.i===3||state.i===4:p>=3&&p<=5}\nfunction draw(){")
s=s.replace("inside?color+'ac':'#9dfaffdf'", "inside&&!coneStage()?color+'ac':'#9dfaffdf'").replace("inside?1:1.5","inside&&!coneStage()?1:1.65")

s=s.replace('<div id="meter">','<section id="wrists" hidden><div> A wrist <b><i id="roll0"></i></b><small id="val0"></small></div><div> B wrist <b><i id="roll1"></i></b><small id="val1"></small></div></section><div id="meter">')
s=s.replace('</style>','''#wrists>div{display:flex;align-items:center;gap:10px;font:12px system-ui;margin:7px 0;color:#acbfd7}#wrists b{height:4px;flex:1;overflow:hidden;border-radius:4px;background:#263448}#wrists i{display:block;height:100%;background:#6ee4ff}#wrists #roll1{background:#beacff}#wrists small{text-align:right;width:38px}#wrists:not([hidden])+#meter{display:none}</style>''')
s=s.replace('<button id="camera">','<button id="study">Slow fold</button><button id="camera">')
s=s.replace('</style>', '.live #study{display:none}#study{color:#b4f4ff}@media(max-width:585px){header .brand{font-size:0;gap:0}header .brand svg{width:22px}nav button{font-size:11px;padding:7px 5px}}@media(max-width:370px){header .brand{display:none}}</style>')
s=s.replace("let last=0,raf;", "let last=0,raf;$('study').onclick=()=>{seek(4);$('speed').value='0.5×';play()};")
s=s.replace('<button id="study">','<button id="prism">Preview</button><button id="study">')
snow_render=read('snow-render.js').replace('/*VERTEX*/',read('snow.vert')).replace('/*FRAGMENT*/',read('snow.frag'))
s=s.replace('</style>',read('snow.css')+'</style>')
modules=['camera.js','contacts.js','capture.js','prism.js','optics.js','snow.js']
s=s.replace('/* WEB_MODULES */','\n'.join([*map(read,modules),snow_render,read('snow-ui.js')]))
assets={'wasm':'package/wasm/vision_wasm_internal.wasm','loader':'package/wasm/vision_wasm_internal.js','bundle':'package/vision_bundle.cjs','task':'hand.task','worker':'worker.js'}
s=s.replace('</html>', ''.join('<script type="text/plain" id="'+k+'">'+data(v)+'</script>' for k,v in assets.items())+'<!-- MediaPipe Tasks Vision, Google. Apache License 2.0\n'+read('LICENSE')+'--></html>')
Path('../HardLight.html').write_bytes(s.encode('utf-8'))
