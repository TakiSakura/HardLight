#version 300 es
precision highp float;
uniform vec4 size;
struct Ice {vec4 pose, style, surface, orbit, handoff;};
in vec2 uv;
flat in vec4 vPose, vStyle, vSurface, vHand;
out vec4 color;
float saturate(float x){return clamp(x,0.,1.);}
float segment(vec2 p,vec2 a,vec2 b) {
    vec2 d=b-a;
    return length(p-a-d*saturate(dot(p-a,d)/max(.0001,dot(d,d))));
}
// Shared filament for a flat draw and the start of a curved link.
vec4 filament(float r,float body,float weight) {
    float core=1.0-smoothstep(.35,1.32,r);
    float glow=exp(-.24*r);
    vec3 tint=mix(vec3(.14,.37,.92),vec3(.20,.70,1.0),saturate(body+glow*.42));
    tint=mix(tint,vec3(.62,.93,1.0),core*.87);
    return vec4(tint,saturate((core*.78+glow*.26+body)*weight));
}
// Use the unfolded local quadrant so each branch keeps its own rhythm
// when the pinches rotate. Opposite arms lead in pairs. This warp is
// monotone and reaches exactly one on all four arms at full extension.
float sideGrowth(float progress,vec2 local) {
    bool first=local.x>0.0;
    bool leading=first!=(local.y>0.0);
    float delay=leading ? (first?0.f:.032):(first?.063:.096);
    float pace=leading ? (first?.32:.16):(first?.01:-.14);
    float u=saturate((progress-delay)/(1.f-delay));
    return u+pace*u*(1.f-u);
}
vec4 shade(Ice f,vec2 coord){
    if(f.style.w==3.)return filament(segment(abs(coord),vec2(0),vec2(1,0))*f.pose.z,0.,f.style.y);
    vec2 p=abs(coord);
    float r=length(p);
    float opacity=f.style.y;
    if(f.style.w==1.0) {
        float haze=exp(-4.4*r*r)*.78+exp(-36.0*r*r)*.74;
        float beam=exp(-75.0*p.y-2.0*p.x);
        return vec4(mix(vec3(.01,.71,1.0),vec3(.82,1.0,1.0),saturate(haze-.57+beam)),
                      saturate(haze+beam)*(1.0-smoothstep(.76,1.1,r))*opacity);
    }
    bool link=f.style.w<0.0;
    float viewScale=f.surface.w>0.0?f.style.z:1.f;
    float localRadius=f.pose.z*(link?f.style.x:1.f);
    float radius=localRadius*viewScale;
    float unit=1.0/max(1.f,radius*min(size.x/size.z,size.y/size.w));
    if(f.style.w>1.0) {
        float s=1.0-p.x-3.6*p.y;
        return vec4(mix(vec3(.09,.71,1.0),vec3(.8,1.0,1.0),saturate(1.0-abs(s)*2.0)),
                      smoothstep(-unit,unit,s)*opacity);
    }
    if(r>1.115)discard;
    // Chain links use independent axis and side progress. Draw keeps
    // the same progress for all six sectors.
    float axial=smoothstep(0.f,.09*r+.0001,.5*p.x-.8660254*p.y);
    float progress=link?mix(f.handoff.w,f.handoff.y,axial):f.style.x;
    bool vertical=p.y<=p.x*.57735027;
    if(!vertical && progress<1.f) {
        // Blend only the outer haze near the sector boundaries. Adjacent
        // branches should share a continuous glow even at different lengths.
        float seam=min(p.x,.8660254*p.y-.5*p.x);
        float weight=smoothstep(0.f,.14*r+.0001,seam);
        progress=mix(progress,sideGrowth(progress,coord),weight);
    }
    vec2 q=vertical?p:vec2(.5*p.x+.8660254*p.y,abs(.8660254*p.x-.5*p.y));
    // Both pinches stay on the main filament. The diagonal tips start
    // near the seed, then ease into the final radius with zero relative speed.
    float reach=vertical?1.f:progress*(2.f-progress);
    // Each diagonal retains a bare lead before its leaves unfold.
    float budStart=mix(.40,.055,axial),bladeStart=mix(.51,.145,axial);
    float width=smoothstep(bladeStart,mix(1.f,.90,axial),progress);
    // Unfold the entire facet instead of cutting through a fixed outline.
    // Keep distance computations in sprite space for consistent rim widths.
    float stretch=max(.001,reach);
    float x=q.x/stretch,y=q.y;
    vec2 c=q;
    vec2 a=vec2(.44,0.0),b=vec2(.535,.17*width),d=vec2(.692,.226*width);
    vec2 e=vec2(.78,.078*width),h=vec2(1.0,0.0);
    // Let the inner diamonds open a little before the outer blades.
    // Both meet at a fixed joint on the spine, including during retraction.
    float bud=min(stretch,smoothstep(budStart,mix(.84,.63,axial),progress));
    vec2 j=vec2(.19,0.0),k=vec2(.23,.10*bud),l=vec2(.302,.13*bud);
    a.x*=stretch;b.x*=stretch;d.x*=stretch;e.x*=stretch;h.x*=stretch;
    j.x*=stretch;k.x*=stretch;l.x*=stretch;
    float outer=min(min(segment(c,a,b),segment(c,b,d)),min(segment(c,d,e),segment(c,e,h)));
    float inner=min(segment(c,j,k),min(segment(c,k,l),segment(c,l,a)));
    float contour=min(outer,inner);
    float w=x<.19?0.0:x<.23?(x-.19)*2.5:x<.302?.10+(x-.23)*.416667:
            x<.44?(.44-x)*.942029:x<.535?(x-.44)*1.78947:x<.692?.17+(x-.535)*.356688:
            x<.78?.226-(x-.692)*1.681818:(1.0-x)*.354545;
    float boundary=mix(.00065,.0014,smoothstep(50.f,250.f,localRadius))+.56*unit;
    float inside=smoothstep(-unit*.75,unit*.75,w*(x<.44?bud:width)-y)*step(.19,x)*step(x,1.f);
    vec2 seed=vec2(.088,.035)*stretch;
    float central=min(segment(c,vec2(0.0),seed),segment(c,seed,j));
    float spokes=segment(c,vec2(0.0),vec2(reach,0.0));
    // Soften the three continuous axes independently of the faceted rim.
    // Cap the effect on the tiny flakes in the shatter pass.
    float large=1.0-smoothstep(.008,.038,unit);
    float softness=mix(.81*unit,.0039+.83*unit,large);
    float falloff=spokes/softness;
    float line=exp2(-falloff*falloff);
    float halo=large*exp2(-.105*falloff*falloff);
    float rim=1.0-smoothstep(boundary,boundary+unit,contour);
    // A broad, distance-driven front carries the rim and fill outwards.
    // It reaches the last tip before Bloom, without a hard reveal edge.
    // Keep the rim, glow and corner highlights on the same delayed
    // schedule as the opening faces, with a soft joint between them.
    float onset=mix(budStart,bladeStart,smoothstep(.30,.54,x))
               +.055*smoothstep(.54,1.f,x);
    float branch=smoothstep(onset,onset+.36,progress)*smoothstep(-.015,.025,1.105-x);
    float star=(1.0-smoothstep(boundary*.48,boundary+unit,central))*smoothstep(0.f,.32,progress);
    float gradient=exp(-contour*24.0);
    float lens=inside*(.42+.52*gradient);
    float tips=min(distance(c,d),distance(c,h));
    float point=1.0-smoothstep(.008,.012+unit,tips);
    float glow=exp(-spokes*54.0)*.26+halo*.17+exp(-r*8.0)*.42+branch*(.39*gradient+.17*exp(-contour*9.0));
    float core=max(line,max(star,point*branch));
    float alpha=saturate(core+glow+branch*(lens+.53*rim));
    vec3 body=mix(vec3(.035,.485,.98),vec3(.04,.86,1.0),saturate(.84*gradient+rim*.5+.12*y));
    vec3 col=mix(body,vec3(.54,.96,1.0),rim*.65*branch);
    col=mix(col,vec3(.23,.86,1.0),halo*.43);
    col=mix(col,vec3(.8,1.0,1.0),max(star,point*branch)*.94);
    col=mix(col,vec3(.62,.95,1.0),line*.91);
    if(f.surface.w>0.0) {
        // A subtle change in transmission describes depth without a specular flash.
        float nearSide=smoothstep(.4,1.1,viewScale);
        col=mix(col,col*vec3(.86+.21*nearSide,.89+.17*nearSide,1.0),1.f-f.handoff.z);
    }
    float fine=smoothstep(.017,.095,unit);
    col=mix(col,vec3(.06,.74,1.0),fine*.68);
    if(link && f.handoff.x<1.f) {
        // Match the seed's two-pass crossfade in a single curved draw.
        float fade=f.handoff.x;
        float edge=segment(p,vec2(0.0),vec2(1.0,0.0))*radius/(size.w/720.f);
        vec4 beam=filament(edge,0.0,1.0-fade*fade);
        float top=alpha*fade,under=beam.a*(1.0-top);
        alpha=top+under;
        col=(col*top+beam.rgb*under)/max(alpha,.00001);
        opacity*=smoothstep(0.f,.04,f.style.x);
    }
    alpha*=1.0-smoothstep(1.02,1.115,r);
    return vec4(col,alpha*opacity);
}
void main(){
    color=shade(Ice(vPose,vStyle,vSurface,vec4(0),vHand),uv);
}
