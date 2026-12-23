#include <metal_stdlib>
using namespace metal;
struct Face { float4 ab,info; };
struct Raster { float4 position [[position]]; float2 xy; uint id [[flat]]; };
vertex Raster project(uint i [[vertex_id]], uint id [[instance_id]],
                      constant float4 &size [[buffer(0)]],constant Face *faces [[buffer(1)]]) {
    float2 unit=float2(i&1,i>>1);
    float2 screen=size.xy,source=size.zw;
    float scale=min(screen.x/source.x,screen.y/source.y);
    float2 xy=(unit-.5)*screen/scale+source*.5;
    if(id>0) {
        Face f=faces[id-1];
        float2 a=f.ab.xy,b=f.ab.zw,c=f.info.xy;
        float pad=source.y*.033;
        xy=mix(min(min(a,b),c)-pad,max(max(a,b),c)+pad,unit);
        unit=(xy-source*.5)*scale/screen+.5;
    }
    return {float4(unit*float2(2,-2)+float2(-1,1),0,1),xy,id};
}
float det2(float2 a,float2 b){return a.x*b.y-a.y*b.x;}
float segment(float2 p,float2 a,float2 b) {
    float2 d=b-a;
    return length(p-a-d*saturate(dot(p-a,d)/max(.0001f,dot(d,d))));
}
// Shared filament for a flat draw and the start of a curved link.
float4 filament(float r,float body,float weight) {
    float core=1-smoothstep(.35f,1.32f,r);
    float glow=exp(-.24*r);
    float3 tint=mix(float3(.14,.37,.92),float3(.20,.70,1),saturate(body+glow*.42));
    tint=mix(tint,float3(.62,.93,1),core*.87);
    return float4(tint,saturate((core*.78+glow*.26+body)*weight));
}
fragment float4 illuminate(Raster in [[stage_in]], texture2d<float> frame [[texture(0)]],
                          constant float4 &size [[buffer(0)]],constant Face *faces [[buffer(1)]],
                          constant uint &live [[buffer(2)]]) {
    constexpr sampler samp(filter::linear,address::clamp_to_edge);
    float2 p=in.xy,uv=p/size.zw;
    if(!in.id) {
        if(live) {
            if(any(uv<0)||any(uv>1))return float4(.014,.022,.035,1);
            return float4(frame.sample(samp,float2(1-uv.x,uv.y)).rgb,1);
        }
        float k=exp(-4*dot(uv-.5,uv-.5));
        return float4(mix(float3(.018,.031,.057),float3(.052,.109,.19),k),1);
    }
    Face f=faces[in.id-1];
    float2 a=f.ab.xy,b=f.ab.zw,c=f.info.xy;
    float edge=segment(p,a,b),body=0;
    float unit=size.w/720.0;
    if(f.info.z>.5) {
        edge=min(edge,min(segment(p,b,c),segment(p,c,a)));
        float area=det2(b-a,c-a);
        float3 lens=max(float3(.001),float3(length(b-a),length(c-b),length(a-c)));
        float radius=abs(area)/(lens.x+lens.y+lens.z);
        float3 d=sign(area)*float3(det2(b-a,p-a),det2(c-b,p-b),det2(a-c,p-c))/lens;
        if(min(d.x,min(d.y,d.z))>=0) {
            float3 q=saturate(1-d/max(.01f,radius));
            body=(.045+.61*min(1.36f,dot(q,q)))*smoothstep(0.f,3*unit,radius);
        }
    }
    return filament(edge/unit,body,f.info.w);
}

// Restore the camera only where a forward finger crosses the light.
// A tapered segment limits the search. Compare the source pixel to local
// colors on both sides of the contour rather than assuming a skin tone.
struct Finger { float4 endpoints, profile; };
vertex Raster fingerQuad(uint i [[vertex_id]],uint id [[instance_id]],
                         constant float4 &size [[buffer(0)]],constant Finger *parts [[buffer(1)]]) {
    Finger f=parts[id];
    float2 a=f.endpoints.xy,b=f.endpoints.zw;
    float pad=1.68*max(f.profile.x,f.profile.y)+2;
    float2 p=mix(min(a,b)-pad,max(a,b)+pad,float2(i&1,i>>1));
    float scale=min(size.x/size.z,size.y/size.w);
    float2 ndc=(p-size.zw*.5)*scale/size.xy*float2(2,-2);
    return {float4(ndc,0,1),p,id};
}
float3 sourceRGB(texture2d<float> cam,float2 p,float2 dims) {
    constexpr sampler s(filter::linear,address::clamp_to_edge);
    return cam.sample(s,float2(1-p.x/dims.x,p.y/dims.y)).rgb;
}
float difference(float3 a,float3 b) {
    float3 diff=a-b;
    float luma=dot(diff,float3(.24,.63,.13));
    return length(diff-luma)+abs(luma)*.72;
}
fragment float4 compositeFinger(Raster in [[stage_in]],texture2d<float> camera [[texture(0)]],
                                constant float4 &size [[buffer(0)]],constant Finger *parts [[buffer(1)]]) {
    Finger f=parts[in.id];
    float2 a=f.endpoints.xy,ab=f.endpoints.zw-a,p=in.xy;
    float t=saturate(dot(p-a,ab)/max(.001f,dot(ab,ab)));
    float2 center=a+t*ab;
    float radius=mix(f.profile.x,f.profile.y,t);
    float z=mix(f.profile.z,f.profile.w,t);
    float r=length(p-center)/max(radius,1.f);
    if(r>1.65 || z<-.15 || any(p<0) || any(p>=size.zw))discard_fragment();
    float2 ray=(p-center)/max(r,.001f);
    float3 rgb=sourceRGB(camera,p,size.zw);
    float3 seed=sourceRGB(camera,center+.23*ray,size.zw);
    float3 outside=sourceRGB(camera,center+1.86*ray,size.zw);
    float contrast=difference(seed,outside);
    float fg=difference(rgb,seed),bg=difference(rgb,outside);
    float edge=smoothstep(-.35f,.35f,(bg-fg)/max(.045f,contrast));
    float prior=1-smoothstep(.77f,1.12f,r);
    float matte=mix(prior,edge,smoothstep(.045f,.18f,contrast));
    // Reject background leakage on the far side of narrow fingers.
    matte*=1-smoothstep(1.26f,1.64f,r);
    matte=max(matte,1-smoothstep(.18f,.48f,r));
    float front=smoothstep(-.135f,.015f,z);
    return float4(rgb,matte*front);
}

// One instance per flake. Fold the local coordinates into a 30 degree
// wedge to draw the six identical, double-faceted branches without a texture.
struct Ice {float4 pose,style,surface,orbit,handoff;};

// Matched by SnowSurface.column. Evaluate the same orbit on both sides
// of a joint, including the two outside arms of the original flake.
float3 orbitColumn(float s,Ice f) {
    float4 arc=f.orbit;
    float u=s/f.surface.w-arc.x,side=u<0?arc.x:1-arc.x;
    float t=abs(u)/side,v=min(1.f,t),k=arc.y;
    float factor=(1+k)/(1+k*v*v),extra=(t-v)/(1+k);
    float x=v*factor+extra*(1-k),depth=v*v*factor+2*extra;
    float dx=arc.z*(arc.x+(u<0?-side:side)*x);
    return float3(dx,dx*f.surface.y+arc.w*(1-depth),arc.z/f.surface.w*factor*(1+.18f*k*v*v));
}
vertex Raster snowQuad(uint i [[vertex_id]],uint id [[instance_id]],
                       constant float4 &size [[buffer(0)]],constant Ice *flakes [[buffer(1)]]) {
    Ice f=flakes[id];
    float2 xy,d;
    if(f.surface.w>0) {
        // A strip of 54 sections follows the cylinder. The +/-1 tips land on
        // actual vertices of the mesh, shared in world space with their peers.
        float2 axis=float2(f.surface.x,0);
        float2 down=float2(-axis.y,axis.x)*sign(axis.x);
        float2 local=float2(float(i>>1)/24.f-1.125f,(i&1)?1.125f:-1.125f);
        float3 base=orbitColumn(f.surface.z,f);
        // Stretch the whole growing flake from its fixed incoming tip.
        // Project after scaling so both tips stay on the same curved strip.
        float2 offset=local;
        if(f.style.w<0 && f.style.x<1.f) {
            offset=float2((local.x+1.f)*f.style.x-1.f,local.y*f.style.x);
        }
        float3 column=orbitColumn(f.surface.z+offset.x,f);
        float2 projected=column.xy-base.xy+float2(0,offset.y*column.z);
        // Rotate both bases into the same frame before bending the seed.
        // SnowTrail.frame uses this transform at the shared tip as well.
        if(f.handoff.z>0) {
            float2 spoke=f.handoff.xy;
            float2 flat=local.x*spoke+local.y*float2(-spoke.y,spoke.x);
            float2 rot=float2(cos(f.handoff.w),sin(f.handoff.w));
            float2 turned=projected.x*rot+projected.y*float2(-rot.y,rot.x);
            projected=mix(turned*(f.style.z/base.z),flat,f.handoff.z);
        }
        xy=f.pose.xy+f.pose.z*(axis*projected.x+down*projected.y);
        d=local;
    } else {
        d=(float2(i&1,i>>1)*2-1)*1.12;
        float2 sc=float2(cos(f.pose.w),sin(f.pose.w));
        xy=f.pose.xy+f.pose.z*(d.x*sc+d.y*f.style.z*float2(-sc.y,sc.x));
    }
    float scale=min(size.x/size.z,size.y/size.w);
    float2 ndc=(xy-size.zw*.5)*scale/size.xy*float2(2,-2);
    return {float4(ndc,0,1),d,id};
}
// Use the unfolded local quadrant so each branch keeps its own rhythm
// when the pinches rotate. Opposite arms lead in pairs. This warp is
// monotone and reaches exactly one on all four arms at full extension.
float sideGrowth(float progress,float2 local) {
    bool first=local.x>0;
    bool leading=first!=(local.y>0);
    float delay=leading ? (first?0.f:.032f):(first?.063f:.096f);
    float pace=leading ? (first?.32f:.16f):(first?.01f:-.14f);
    float u=saturate((progress-delay)/(1.f-delay));
    return u+pace*u*(1.f-u);
}

fragment float4 snowLight(Raster in [[stage_in]],constant float4 &size [[buffer(0)]],
                           constant Ice *flakes [[buffer(1)]]) {
    Ice f=flakes[in.id];
    float2 p=abs(in.xy);
    float r=length(p);
    float opacity=f.style.y;
    if(f.style.w==1) {
        float haze=exp(-4.4*r*r)*.78+exp(-36*r*r)*.74;
        float beam=exp(-75*p.y-2*p.x);
        return float4(mix(float3(.01,.71,1),float3(.82,1,1),saturate(haze-.57+beam)),
                      saturate(haze+beam)*(1-smoothstep(.76f,1.1f,r))*opacity);
    }
    bool link=f.style.w<0;
    float viewScale=f.surface.w>0?f.style.z:1.f;
    float localRadius=f.pose.z*(link?f.style.x:1.f);
    float radius=localRadius*viewScale;
    float unit=1/max(1.f,radius*min(size.x/size.z,size.y/size.w));
    if(f.style.w>1) {
        float s=1-p.x-3.6*p.y;
        return float4(mix(float3(.09,.71,1),float3(.8,1,1),saturate(1-abs(s)*2)),
                      smoothstep(-unit,unit,s)*opacity);
    }
    if(r>1.115)discard_fragment();
    // Chain links use independent axis and side progress. Draw keeps
    // the same progress for all six sectors.
    float axial=smoothstep(0.f,.09f*r+.0001f,.5f*p.x-.8660254f*p.y);
    float progress=link?mix(f.handoff.w,f.handoff.y,axial):f.style.x;
    bool vertical=p.y<=p.x*.57735027;
    if(!vertical && progress<1.f) {
        // Blend only the outer haze near the sector boundaries. Adjacent
        // branches should share a continuous glow even at different lengths.
        float seam=min(p.x,.8660254f*p.y-.5f*p.x);
        float weight=smoothstep(0.f,.14f*r+.0001f,seam);
        progress=mix(progress,sideGrowth(progress,in.xy),weight);
    }
    float2 q=vertical?p:float2(.5*p.x+.8660254*p.y,abs(.8660254*p.x-.5*p.y));
    // Both pinches stay on the main filament. The diagonal tips start
    // near the seed, then ease into the final radius with zero relative speed.
    float reach=vertical?1.f:progress*(2.f-progress);
    // Each diagonal retains a bare lead before its leaves unfold.
    float budStart=mix(.40f,.055f,axial),bladeStart=mix(.51f,.145f,axial);
    float width=smoothstep(bladeStart,mix(1.f,.90f,axial),progress);
    // Unfold the entire facet instead of cutting through a fixed outline.
    // Keep distance computations in sprite space for consistent rim widths.
    float stretch=max(.001f,reach);
    float x=q.x/stretch,y=q.y;
    float2 c=q;
    float2 a=float2(.44,0),b=float2(.535,.17*width),d=float2(.692,.226*width);
    float2 e=float2(.78,.078*width),h=float2(1,0);
    // Let the inner diamonds open a little before the outer blades.
    // Both meet at a fixed joint on the spine, including during retraction.
    float bud=min(stretch,smoothstep(budStart,mix(.84f,.63f,axial),progress));
    float2 j=float2(.19,0),k=float2(.23,.10*bud),l=float2(.302,.13*bud);
    a.x*=stretch;b.x*=stretch;d.x*=stretch;e.x*=stretch;h.x*=stretch;
    j.x*=stretch;k.x*=stretch;l.x*=stretch;
    float outer=min(min(segment(c,a,b),segment(c,b,d)),min(segment(c,d,e),segment(c,e,h)));
    float inner=min(segment(c,j,k),min(segment(c,k,l),segment(c,l,a)));
    float contour=min(outer,inner);
    float w=x<.19?0:x<.23?(x-.19)*2.5:x<.302?.10+(x-.23)*.416667:
            x<.44?(.44-x)*.942029:x<.535?(x-.44)*1.78947:x<.692?.17+(x-.535)*.356688:
            x<.78?.226-(x-.692)*1.681818:(1-x)*.354545;
    float boundary=mix(.00065f,.0014f,smoothstep(50.f,250.f,localRadius))+.56*unit;
    float inside=smoothstep(-unit*.75,unit*.75,w*(x<.44f?bud:width)-y)*step(.19f,x)*step(x,1.f);
    float2 seed=float2(.088,.035)*stretch;
    float central=min(segment(c,float2(0),seed),segment(c,seed,j));
    float spokes=segment(c,float2(0),float2(reach,0));
    // Soften the three continuous axes independently of the faceted rim.
    // Cap the effect on the tiny flakes in the shatter pass.
    float large=1-smoothstep(.008f,.038f,unit);
    float softness=mix(.81f*unit,.0039f+.83f*unit,large);
    float falloff=spokes/softness;
    float line=exp2(-falloff*falloff);
    float halo=large*exp2(-.105f*falloff*falloff);
    float rim=1-smoothstep(boundary,boundary+unit,contour);
    // A broad, distance-driven front carries the rim and fill outwards.
    // It reaches the last tip before Bloom, without a hard reveal edge.
    // Keep the rim, glow and corner highlights on the same delayed
    // schedule as the opening faces, with a soft joint between them.
    float onset=mix(budStart,bladeStart,smoothstep(.30f,.54f,x))
               +.055f*smoothstep(.54f,1.f,x);
    float branch=smoothstep(onset,onset+.36f,progress)*smoothstep(-.015f,.025f,1.105f-x);
    float star=(1-smoothstep(boundary*.48,boundary+unit,central))*smoothstep(0.f,.32f,progress);
    float gradient=exp(-contour*24);
    float lens=inside*(.42+.52*gradient);
    float tips=min(distance(c,d),distance(c,h));
    float point=1-smoothstep(.008f,.012f+unit,tips);
    float glow=exp(-spokes*54)*.26+halo*.17+exp(-r*8)*.42+branch*(.39*gradient+.17*exp(-contour*9));
    float core=max(line,max(star,point*branch));
    float alpha=saturate(core+glow+branch*(lens+.53*rim));
    float3 body=mix(float3(.035,.485,.98),float3(.04,.86,1),saturate(.84*gradient+rim*.5+.12*y));
    float3 col=mix(body,float3(.54,.96,1),rim*.65*branch);
    col=mix(col,float3(.23,.86,1),halo*.43);
    col=mix(col,float3(.8,1,1),max(star,point*branch)*.94);
    col=mix(col,float3(.62,.95,1),line*.91);
    if(f.surface.w>0) {
        // A subtle change in transmission describes depth without a specular flash.
        float nearSide=smoothstep(.4f,1.1f,viewScale);
        col=mix(col,col*float3(.86f+.21f*nearSide,.89f+.17f*nearSide,1),1.f-f.handoff.z);
    }
    float fine=smoothstep(.017f,.095f,unit);
    col=mix(col,float3(.06,.74,1),fine*.68);
    if(link && f.handoff.x<1.f) {
        // Match the seed's two-pass crossfade in a single curved draw.
        float fade=f.handoff.x;
        float edge=segment(p,float2(0),float2(1,0))*radius/(size.w/720.f);
        float4 beam=filament(edge,0,1-fade*fade);
        float top=alpha*fade,under=beam.a*(1-top);
        alpha=top+under;
        col=(col*top+beam.rgb*under)/max(alpha,.00001f);
        opacity*=smoothstep(0.f,.04f,f.style.x);
    }
    alpha*=1-smoothstep(1.02f,1.115f,r);
    return float4(col,alpha*opacity);
}
