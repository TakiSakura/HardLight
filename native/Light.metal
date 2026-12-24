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
    if(f.info.w<0.f) {
        float scale=size.w/720.f;
        float line=1.f-smoothstep(0.65f,1.7f,segment(p,a,b)/scale);
        float node=1.f-smoothstep(2.15f,3.3f,min(length(p-a),length(p-b))/scale);
        return float4(mix(float3(.30,.65,.73),float3(.62,1,.92),node),max(line*.7f,node));
    }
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
    float4 light=filament(edge/unit,body,f.info.w);
    if(f.info.z<0)light.rgb=mix(float3(.74,.39,.99),float3(1,.88,.99),smoothstep(.24f,.96f,light.a));
    return light;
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
    bool prism=f.surface.w==0 && f.orbit.w==1;
    bool rose=f.surface.w==0 && f.orbit.w==2;
    // A narrow metric strip carries the exposed Snowflake track.
    // Only its inner section fades as the rotating spoke aligns.
    if(f.style.w==-2.f) {
        float cap=max(0.f,p.x-1.f)*f.pose.z;
        float edge=length(float2(cap,p.y*f.handoff.z));
        float weight=in.xy.x<f.handoff.x ? f.handoff.y:1.f;
        return filament(edge/(size.w/720.f),0,weight*opacity);
    }
    if(f.style.w==1) {
        float haze=exp(-4.4*r*r)*.78+exp(-36*r*r)*.74;
        float beam=exp(-75*p.y-2*p.x);
        float3 base=rose?float3(1,.29,.61):prism?float3(.96,.34,.94):float3(.01,.71,1);
        return float4(mix(base,rose?float3(1,.94,.98):prism?float3(1,.92,1):float3(.82,1,1),saturate(haze-.57+beam)),
                      saturate(haze+beam)*(1-smoothstep(.76f,1.1f,r))*opacity);
    }
    bool link=f.style.w<0;
    float viewScale=f.surface.w>0?f.style.z:1.f;
    float localRadius=f.pose.z*((link && f.surface.w>0)?f.style.x:1.f);
    float radius=localRadius*viewScale;
    float unit=1/max(1.f,radius*min(size.x/size.z,size.y/size.w));
    if(f.style.w>1) {
        float s=1-p.x-3.6*p.y;
        float3 base=rose?float3(.96,.24,.53):prism?float3(.68,.36,.98):float3(.09,.71,1);
        return float4(mix(base,rose?float3(1,.94,.98):prism?float3(1,.87,.99):float3(.8,1,1),saturate(1-abs(s)*2)),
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
    if(prism)col=mix(float3(.73,.43,.99),float3(1,.86,1),saturate(.63*rim+.27*gradient+.38*line));
    return float4(col,alpha*opacity);
}

// Each branch is a strip of nine cells. Its cross section runs from
// the rear edge over the front ridge, down the wall and around the back.
// Camera-facing normals are retained by the depth pass even at steep angles.
struct PrismVarying {
    float4 position [[position]];
    float3 model;
    float3 edge; // transverse position, distance along branch, light at the growth front
    float2 material; // transparency, apparent depth
    uint side [[flat]];
    uint motif [[flat]];
    uint pink [[flat]];
};

constant float2 profile[10]={
    float2(0,.009),float2(.088,.038),float2(.19,.009),float2(.23,.100),
    float2(.302,.13),float2(.44,.012),float2(.535,.17),float2(.692,.226),
    float2(.78,.078),float2(1,0)
};
constant uint cornerOrder[6]={0,1,2,2,1,3};
vertex PrismVarying stackVertex(uint i [[vertex_id]],uint id [[instance_id]],
                  constant float4 &size [[buffer(0)]],constant Ice *plates [[buffer(1)]]) {
    Ice f=plates[id];
    uint quad=i/6,arm=quad/54,band=quad%6;
    uint corner=cornerOrder[i%6],section=(quad/6)%9+(corner&1),rib=(band+(corner>>1))%6;
    bool wall=(band==0 || band==3);
    float a=float(arm)*1.047197551f;
    float2 spoke=float2(cos(a),sin(a));
    bool primary=arm%3==0;
    float t=primary?f.style.x:sideGrowth(f.style.x,spoke);
    // For the seed only, the two opposing tips stay on the real pinches.
    float extension=(primary && f.surface.z==0)?1.f:t*(2.f-t);
    float2 shape=profile[section];
    float blade=section>=6?smoothstep(primary?.145f:.51f,primary?.90f:1.f,t):
                            smoothstep(primary?.055f:.40f,primary?.63f:.84f,t);
    if(section<3)blade=smoothstep(0.f,.34f,t);
    float width=mix(.008f,shape.y,blade)*extension;
    float transverse=rib==5?0.f:clamp(float(rib)-2.f,-1.f,1.f);
    float x=shape.x*extension,y=width*transverse;
    float thickness=(.012f+.029f*blade)*extension*(section==9?.12f:1.f);
    float z=(rib==0 || rib>=4)?thickness:-thickness;
    if(rib==5)z+=width*.36f;
    if(rib==2)z-=width*.36f;
    float phi=a+f.pose.w;
    float2 uv=float2(x*cos(phi)-y*sin(phi),x*sin(phi)+y*cos(phi));
    float2 axis=f.surface.xy,perp=float2(-axis.y,axis.x);
    float c=cos(f.style.z),s=sin(f.style.z);
    float3 model=float3(axis*(uv.x*c+z*s)+perp*uv.y,z*c-uv.x*s);
    // Off-axis pinhole projection. Both front ridges and the back of
    // each wall share the same camera, with true perspective division.
    float dz=model.z*f.surface.z;
    float w=1.f+dz;
    float2 plane=(f.pose.xy-.5f*size.zw)*w+model.xy*f.pose.z-f.orbit.xy*dz;
    // Spin uses a symmetric projection about the palm's vertical axis.
    // Retain optical depth in clip W for the same per-facet LiDAR test.
    if(f.orbit.w<0.f)plane=(f.pose.xy-.5f*size.zw+model.xy*f.pose.z)*w;
    float2 clip=plane*min(size.x/size.z,size.y/size.w)/size.xy*float2(2,-2);
    float viewDepth=(1.f+f.orbit.z)*w;
    float4 position=float4(clip,.37f*viewDepth*w,w);
    return {position,model,float3(transverse,shape.x,blade),
            float2(f.style.y,f.orbit.z),uint(wall),0u,0u};
}
// A solid, double-sided card. Five samples per corner give a rounded
// perimeter, with an actual edge between the two printed faces.
float2 cardCorner(uint index) {
    uint j=index%20u, quadrant=j/5u;
    float phi=(float(quadrant)+float(j%5u)*.25f)*1.570796327f;
    float2 sign2=float2((quadrant==0u || quadrant==3u)?1.f:-1.f,quadrant<2u?1.f:-1.f);
    return sign2*float2(.566f,.956f)+.044f*float2(cos(phi),sin(phi));
}

// Keep overlapping cards in deal order, with depth variation inside
// each layer for the face and edge. Clip W and optical Z stay physical
// for perspective and real-world occlusion, even at crossed wrists.
float cardLayer(float index,float viewDepth) {
    return .18f+.028f*index+.008f*clamp(viewDepth,.02f,3.f);
}

// The palmar normal points toward the lens at tilt pi. Assign the
// reverse to the physical -Z face so the depth pass decides visibility.
constant uint cardBackSide=6u;
vertex PrismVarying cardVertex(uint i [[vertex_id]],uint id [[instance_id]],
                       constant float4 &size [[buffer(0)]],constant Ice *plates [[buffer(1)]]) {
    Ice f=plates[id];
    uint segmentID=i/12u,tri=(i%12u)/3u,j=i%3u;
    float2 local;
    float thickness=.014f;
    float z;
    if(tri<2u) {
        local=j==0u ? float2(0):cardCorner(segmentID+j-1u);
        z=tri==0u ? -thickness:thickness;
    } else {
        uint corner=cornerOrder[i%6u];
        local=cardCorner(segmentID+(corner&1u));
        z=(corner>>1u)==0u ? -thickness:thickness;
    }
    // The contact's first basis vector points from wrist to fingertips.
    float2 up=float2(cos(f.pose.w),sin(f.pose.w));
    float2 uv=-local.y*up+local.x*float2(-up.y,up.x);
    float2 axis=f.surface.xy,perp=float2(-axis.y,axis.x);
    float c=cos(f.style.z),s=sin(f.style.z);
    float3 model=float3(axis*(uv.x*c+z*s)+perp*uv.y,z*c-uv.x*s);
    float dz=model.z*f.surface.z,w=1.f+dz;
    float2 plane=(f.pose.xy-.5f*size.zw)*w+model.xy*f.pose.z-f.orbit.xy*dz;
    float2 clip=plane*min(size.x/size.z,size.y/size.w)/size.xy*float2(2,-2);
    float viewDepth=(1.f+f.orbit.z)*w;
    return {float4(clip,cardLayer(f.handoff.y,viewDepth)*w,w),model,float3(local,f.orbit.w),
            float2(f.style.y,f.orbit.z),tri==0u ? cardBackSide:(tri==1u ? 2u:3u),uint(f.handoff.y)%3u,uint(f.handoff.w)};
}


// Four edge glints and six floating sparks per card. These go through
// the card and real-scene depth tests before contributing to the bloom.
vertex PrismVarying cardGlintVertex(uint i [[vertex_id]],uint id [[instance_id]],
                  constant float4 &size [[buffer(0)]],constant Ice *plates [[buffer(1)]]) {
    Ice f=plates[id];
    uint j=i/6u,k=cornerOrder[i%6u];
    float2 quad=float2(float(k&1u),float(k>>1u))*2.f-1.f;
    bool corner=j<4u;
    float seed=f.handoff.y*2.39996f+float(j)*1.5707963f;
    float time=f.orbit.w,beat=2.f*time+seed;
    float pulse=powr(.5f+.5f*cos(beat),8.f);
    float2 anchor;
    float radius;
    float intensity;
    // Two extra strips for rose light, projected in the card's own
    // plane. They foreshorten with the face and pass the same depth test.
    bool wisp=j>=10u;
    if(wisp) {
        anchor=float2((j==10u?1.f:-1.f)*(.61f+.27f*(1.f+quad.x)),1.34f*quad.y);
        radius=0.f;
        intensity=.84f;
    } else if(corner) {
        anchor=cardCorner(j*5u+2u);
        radius=.27f+.20f*pulse;
        if(f.handoff.w==1.f)radius*=1.42f;
        intensity=.06f+.94f*pulse;
    } else {
        float a=seed*1.39f+time;
        anchor=float2(cos(a),sin(a))*float2(.79f,1.24f)*(1.08f+.19f*cos(beat));
        radius=.052f+.052f*pulse;
        intensity=.12f+.84f*powr(.5f+.5f*cos(3.f*time+seed*3.7f),2.f);
    }
    float2 up=float2(cos(f.pose.w),sin(f.pose.w));
    float2 uv=-anchor.y*up+anchor.x*float2(-up.y,up.x);
    float2 axis=f.surface.xy,perp=float2(-axis.y,axis.x);
    float c=cos(f.style.z),s=sin(f.style.z);
    float3 model=float3(axis*(uv.x*c)+perp*uv.y,-uv.x*s-.021f);
    float dz=model.z*f.surface.z,w=1.f+dz;
    float angle=-.37f+.28f*sin(seed+time);
    float2 dir=float2(cos(angle),sin(angle));
    float2 offset=(dir*quad.x+float2(-dir.y,dir.x)*quad.y)*radius;
    float2 plane=(f.pose.xy-.5f*size.zw)*w+(model.xy+offset)*f.pose.z-f.orbit.xy*dz;
    float2 clip=plane*min(size.x/size.z,size.y/size.w)*float2(2,-2)/size.xy;
    float viewDepth=(1.f+f.orbit.z)*w;
    return {float4(clip,cardLayer(f.handoff.y,viewDepth)*w,w),model,float3(quad,wisp ? time+seed:radius),
            float2(f.style.y*intensity,f.orbit.z),wisp ? 7u:(corner ? 4u:5u),0u,uint(f.handoff.w)};
}
float4 cardSpark(PrismVarying v) {
    if(v.side==7u) {
        float x=.5f+.5f*v.edge.x,y=v.edge.y,t=v.edge.z;
        float wave=sin(3.7f*y+1.7f*t);
        float d=x-(.23f+.143f*wave+.25f*y*y);
        float fade=(1.f-smoothstep(.45f,1.f,abs(y)))*(1.f-smoothstep(.55f,1.f,x));
        float mist=.17f*exp2(-14.f*d*d);
        float strand=.22f*exp2(-48.f*abs(d))*(.5f+.5f*cos(5.f*y-2.f*t));
        return float4(float3(1,.37,.66)+float3(0,.28,.21)*wave*wave,(mist+strand)*fade*v.material.x);
    }
    float2 q=abs(v.edge.xy);
    float px=clamp(.52f*fwidth(v.edge.x),.002f,.18f);
    float r=length(q);
    float core=(v.side==4u?.028f:.085f)+px;
    float star=exp2(-1.15f*r*r/(core*core));
    float thin=.006f+.68f*px;
    float major=exp(-q.y/thin-3.6f*q.x);
    float minor=exp(-q.x/(thin*1.4f)-8.f*q.y);
    float strength=star*1.8f+major+minor+.28f*exp(-9.f*r);
    float3 tint=mix(float3(.31,.56,1),float3(.98,1,1),saturate(strength));
    if(v.pink!=0u) {
        strength+=.55f*exp(-q.y/thin-1.7f*q.x)+.2f*exp(-6.f*r);
        tint=mix(float3(1,.29,.62),float3(1,.99,1),saturate(strength));
    }
    return float4(tint,saturate(strength)*(1.f-smoothstep(.72f,1.f,r))*v.material.x);
}

// Distances are in half-card heights. Contours stay attached to the
// printed surface on either face, including in a steep perspective view.
float cardStar(float2 p,float2 extent,float pinch) {
    float2 d=abs(p)/extent;
    return (d.x+d.y+pinch*d.x*d.y-1.f)*min(extent.x,extent.y);
}
float cardStroke(float d,float width,float aa) {
    return 1.f-smoothstep(width-aa,width+aa,abs(d));
}
float cardBox(float2 p,float2 b,float r) {
    float2 d=abs(p)-b+r;
    return length(max(d,0.f))+min(max(d.x,d.y),0.f)-r;
}
// Tapered quadratic in local print coordinates. Two projections refine
// the chord estimate even on the tightly curved corner flourishes.
float cardRibbon(float2 p,float2 a,float2 b,float2 c,float2 widths) {
    float2 chord=c-a,curve=a-2.f*b+c;
    float t=saturate(dot(p-a,chord)/dot(chord,chord));
    for(int i=0;i<2;i++) {
        float2 e=(a-p)+t*(2.f*(b-a)+t*curve);
        float2 d=2.f*((b-a)+t*curve);
        t=saturate(t-dot(e,d)/max(.01f,dot(d,d)+2.f*dot(e,curve)));
    }
    return length((a-p)+t*(2.f*(b-a)+t*curve))-mix(widths.x,widths.y,t);
}

float3 cardReverse(float2 p,float aa,float cold,float shine) {
    float2 q=abs(p);
    float frame=-cardBox(q,float2(.61f,1.f),.044f);
    float3 blue=float3(.18f,.40f,1.f);
    float3 base=mix(float3(.009f,.027f,.069f),float3(.028f,.092f,.17f),.18f+.62f*cold);
    base+=float3(.016f,.026f,.047f)*shine;
    float3 metal=mix(float3(.18f,.29f,.52f),float3(.42f,.58f,.94f),.13f+.79f*cold);
    metal+=float3(.17f,.19f,.24f)*shine;

    // The four symmetrically folded quarters make the design reversible.
    // An oval links the two hollow lozenges. The outer arcs pass under
    // the long pointed bands that sweep up into the corners.
    float loop=cardRibbon(q,float2(.321f,0),float2(.321f,.235f),float2(.058f,.409f),float2(.010f,.019f));
    float arch=cardRibbon(q,float2(-.082f,.876f),float2(.398f,.846f),float2(.532f,.326f),float2(.022f,.002f));
    float wing=cardRibbon(q,float2(.09f,.460f),float2(.453f,.555f),float2(.554f,.901f),float2(.038f,.001f));
    float tip=cardRibbon(q,float2(.079f,.916f),float2(.327f,.816f),float2(.389f,.612f),float2(.002f,.015f));
    float spine=cardRibbon(q,float2(.533f,.380f),float2(.562f,.78f),float2(.360f,.911f),float2(.002f,.014f));
    float rim=cardBox(p,float2(.547f,.918f),.121f);
    float trim=min(abs(rim)-.009f,min(spine,tip));
    float under=min(loop,arch);
    float2 jewel=float2(q.x,q.y-.445f);
    float diamond=max(cardStar(jewel,float2(.135f,.182f),.42f),
                      -cardStar(jewel,float2(.060f,.087f),.24f));
    float band=min(wing,diamond);
    float3 ink=base+blue*(.48f*exp(-frame*21.f)+.09f*exp(-58.f*abs(rim)));
    ink=mix(ink,metal*.74f,1.f-smoothstep(-aa,aa,trim));
    ink=mix(ink,metal*.87f,1.f-smoothstep(-aa,aa,under));
    ink*=1.f-.64f*(1.f-smoothstep(.001f,.018f,band));
    float facet=.87f+.17f*step(0.f,p.x*p.y)*saturate(1.f-5.f*q.x);
    ink=mix(ink,metal*facet,1.f-smoothstep(-aa,aa,band));
    ink+=float3(.14f,.18f,.26f)*cardStroke(band+.004f,.003f,aa);
    ink+=blue*(.055f*exp(-48.f*abs(min(under,band))));
    ink=mix(ink,float3(.05f,.105f,.235f),cardStroke(frame-.046f,.010f,aa));
    return mix(ink,mix(float3(.33f,.54f,1.f),float3(.80f,.92f,1.f),.66f*cold+.32f*shine),
               cardStroke(frame-.010f,.007f,aa));
}

// Rose enamel. The print masks are shared with blue, including the
// three foil centres. Keep the hot specular line separate from the dye.
float3 roseFace(float2 p,float trim,float stamp,float frame,float phase,float light,float shine,float aa) {
    float pool=exp2(-3.2f*dot(p,p));
    float ripple=sin(7.f*p.x+3.f*p.y+phase)+.34f*sin(14.f*p.y-2.f*phase);
    float veil=.5f+.5f*cos(27.f*p.x+6.f*p.y+2.5f*ripple-1.8f*phase);
    float caustic=exp2(-24.f*powr(abs(p.y-.77f+.12f*ripple),2.f));
    float3 ink=mix(float3(.17,.055,.14),float3(.57,.21,.34),.74f*pool+.19f*light+.07f*shine);
    ink+=float3(.16,.115,.13)*veil*veil*caustic;
    ink+=float3(.047,.022,.034)*shine;
    ink+=float3(.30,.077,.16)*exp(-24.f*max(frame,0.f));
    float3 foil=mix(float3(.56,.22,.36),float3(1,.57,.86),
                    saturate(.48f-.48f*p.y+.23f*light+.17f*shine));
    ink=mix(ink,foil,saturate(1.23f*trim));
    ink+=float3(.33,.37,.29)*saturate((trim-.77f)*4.6f);
    float3 gem=mix(float3(.61,.23,.42),float3(1,.54,.84),
                   1.f-smoothstep(-.35f,.54f,p.y));
    gem+=float3(.11,.065,.07)*(shine+.55f*light);
    ink=mix(ink,gem,saturate(1.36f*stamp));
    float bevel=saturate((stamp-.74f)*3.9f+.52f*fwidth(stamp));
    ink=mix(ink,float3(1,.94,.99),bevel);
    float rim=cardStroke(frame-.011f,.009f,aa);
    return mix(ink,mix(float3(1,.59,.8),float3(1,.98,1),.39f+.43f*light+.18f*shine),rim);
}

float4 cardPaint(PrismVarying v,texture2d_array<float> prints) {
    float2 p=v.edge.xy,q=abs(p);
    float phase=v.edge.z;
    float3 n=cross(dfdx(v.model),dfdy(v.model));
    n*=rsqrt(max(dot(n,n),1.e-15f));
    if(n.z>0.f)n=-n;
    float aa=clamp(.52f*max(length(dfdx(p)),length(dfdy(p))),.001f,.035f);
    float3 pearl=float3(.90f,1.f,1.f);

    float3 blue=float3(.19f,.44f,1.f);

    float sheen=p.x+.44f*p.y+.85f*n.x-.42f*n.y-1.64f*sin(phase);
    float shine=exp2(-45.f*sheen*sheen);
    float cold=.5f+.5f*cos(5.f*p.x-3.f*p.y+phase+2.f*n.x);
    if(v.side==cardBackSide) {
        float3 back=saturate(cardReverse(p,aa,cold,shine));
        if(v.pink!=0u)back=saturate(float3(1.24f*back.b,.75f*back.g+.16f*back.r,.76f*back.b+.24f*back.r));
        return float4(back,v.material.x);
    }
    if(v.side==3u) {
        float t=.16f+.4f*cold+.3f*shine+.22f*abs(n.y);
        if(v.pink!=0u)return float4(mix(float3(.71,.12,.34),float3(1,.94,.98),t),v.material.x);
        return float4(mix(blue,pearl,t),v.material.x);
    }

    // All three faces share the same enamel, foil, edges and lighting.
    // The persistent deal layer selects only the centre, even on a rejoin.
    constexpr sampler printSampler(coord::normalized,address::clamp_to_edge,filter::linear,mip_filter::linear,max_anisotropy(4));
    float2 st=p*float2(1.f/1.22f,-.5f)+.5f;
    float trim=prints.sample(printSampler,st,0u).r;
    float stamp=prints.sample(printSampler,st,1u+v.motif).r;
    float frame=-cardBox(q,float2(.61f,1.f),.044f);
    if(v.pink!=0u)return float4(saturate(roseFace(p,trim,stamp,frame,phase,cold,shine,aa)),v.material.x);
    float3 ink=mix(float3(.038,.092,.205),float3(.115,.232,.412),
                   .17f+.28f*cold+.36f*saturate(length(p)));
    ink+=float3(.018,.032,.062)*shine+blue*.27f*exp(-24.f*frame);
    float3 trimColor=mix(float3(.22,.37,.60),float3(.64,.82,.98),saturate(.33f-.18f*p.y+.29f*cold+.19f*shine));
    ink=mix(ink,trimColor,saturate(trim*1.22f));
    ink+=float3(.23,.25,.23)*saturate((trim-.78f)*4.5f);
    float3 metal=mix(float3(.14,.29,.57),float3(.61,.92,1),1.f-smoothstep(-.21f,.49f,p.y));
    metal+=float3(.19,.09,.06)*smoothstep(.1f,.55f,-p.y)+float3(.056,.06,.07)*shine;
    float facet=saturate(.5f+1.8f*q.x+.23f*cos(15.f*q.x+5.f*p.y)-.6f*p.y);
    metal*=.82f+.18f*facet;
    float bevel=saturate((stamp-.73f)*3.8f);
    ink=mix(ink,metal,saturate(1.34f*stamp));
    ink+=float3(.22,.20,.14)*bevel;
    float outer=cardStroke(frame-.011f,.0065f,aa);
    ink=mix(ink,mix(float3(.24,.46,.90),pearl,.16f+.36f*cold+.24f*shine),outer);
    ink*=1.f-.070f*saturate(v.material.y);
    return float4(.94f*saturate(ink),v.material.x);
}

float4 prismPaint(PrismVarying v) {
    float3 n=cross(dfdx(v.model),dfdy(v.model));
    n*=rsqrt(max(dot(n,n),1.e-18f));
    if(n.z>0)n=-n;
    float key=saturate(dot(n,float3(-.49,-.67,-.56)));
    float fill=saturate(dot(n,float3(.74,.18,-.65)));
    float u=abs(v.edge.x);
    float px=max(fwidth(v.edge.x),.0001f);
    float rim=1-smoothstep(.10f*px,1.10f*px,1-u);
    float ridge=1-smoothstep(0.f,.78f*px,u);
    float bloom=4*v.edge.z*(1-v.edge.z);
    // Interior ridges split each leaf into triangular cuts. Their light
    // varies with the face normal, remaining fixed in crystal coordinates.
    float x=v.edge.y;
    float split=x<.19f?.088f:(x<.44f?.302f:.692f);
    float facet=smoothstep(-.012f,.012f,x-split+.13f*(1-u));
    float3 frost=float3(1,.935,1);
    float3 amethyst=float3(.32,.205,.88),rose=float3(1,.43,.84);
    float light=saturate(.06f+.77f*key+.20f*fill+.13f*facet);
    float3 body=mix(amethyst,rose,light);
    body=mix(body,frost,.07f+.29f*key*key+.21f*u*u);
    float a=.40f+.14f*key+.21f*u+.08f*facet;
    if(v.side) {
        body=mix(float3(.37,.20,.84),float3(1,.74,.99),.08f+.69f*key+.14f*fill);
        a=.90f;
    } else {
        float shine=saturate(.99f*rim+.86f*ridge+.13f*bloom);
        body=mix(body,frost,shine);
        a=mix(a,1.f,shine);
    }
    float transmission=saturate(v.material.y*1.7f);
    body=mix(body,body*float3(.78,.84,1),transmission);
    a*=v.material.x*(1-.22f*transmission);
    return float4(body,a);
}

fragment float4 stackFacet(PrismVarying v [[stage_in]], texture2d_array<float> prints [[texture(3)]]) {
    float4 paint=(v.side==4u || v.side==5u || v.side==7u) ? cardSpark(v):v.side>=2u ? cardPaint(v,prints):prismPaint(v);
    float3 body=paint.rgb;
    float a=paint.a;
    if(a<=.0001f)discard_fragment();
    return float4(body*a,a);
}

vertex Raster stackScreen(uint i [[vertex_id]]) {
    float2 uv=float2(i&1,i>>1);
    return {float4(uv*float2(2,-2)+float2(-1,1),0,1),uv,0};
}
fragment float4 stackLight(Raster v [[stage_in]],texture2d<float> plates [[texture(0)]],
                           constant uint &cards [[buffer(6)]],
                           texture2d<float> halo [[texture(1)]]) {
    constexpr sampler linearSampler(filter::linear,address::clamp_to_edge);
    float4 ice=plates.sample(linearSampler,v.xy);
    float4 haze=halo.sample(linearSampler,v.xy);
    // Carry the cyan draw material onto the solid ridges and side walls.
    if(cards==2u)ice.rgb=float3(ice.g*ice.g/max(.0001f,ice.a),.75f*ice.r+.25f*ice.g,min(ice.a,ice.b*1.16f));
    float glow=saturate(haze.a*(cards==3u ? 1.10f:cards==1u ? 1.32f:1.46f));
    float alpha=ice.a+(1-ice.a)*glow;
    float3 tint=mix(float3(.67,.32,.95),float3(1,.62,.94),saturate(haze.a*2));
    if(cards==1u)tint=mix(float3(.19,.21,.92),float3(.42,.59,1),saturate(haze.a*2));
    if(cards==2u)tint=mix(float3(.01,.35,.96),float3(.12,.88,1),saturate(haze.a*2));
    if(cards==3u)tint=mix(float3(.97,.17,.45),float3(1,.61,.81),saturate(haze.a*2));
    float3 rgb=ice.rgb*(1+(cards==1u || cards==3u ? .025f:.24f)*haze.a)+(1-ice.a)*tint*glow;
    return float4(rgb/max(alpha,.0001f),alpha);
}
