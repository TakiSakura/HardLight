#version 300 es
precision highp float;
uniform vec4 size;
struct Ice {vec4 pose, style, surface, orbit, handoff;};
layout(location=0) in vec4 pose;
layout(location=1) in vec4 style;
layout(location=2) in vec4 surface;
layout(location=3) in vec4 orbit;
layout(location=4) in vec4 handoff;
out vec2 uv;
flat out vec4 vPose, vStyle, vSurface, vHand;
// Matched by Trail.column. Evaluate the same orbit on both sides
// of a joint, including the two outside arms of the original flake.
vec3 orbitColumn(float s,Ice f) {
    vec4 arc=f.orbit;
    float u=s/f.surface.w-arc.x,side=u<0.0?arc.x:1.0-arc.x;
    float t=abs(u)/side,v=min(1.f,t),k=arc.y;
    float factor=(1.0+k)/(1.0+k*v*v),extra=(t-v)/(1.0+k);
    float x=v*factor+extra*(1.0-k),depth=v*v*factor+2.0*extra;
    float dx=arc.z*(arc.x+(u<0.0?-side:side)*x);
    return vec3(dx,dx*f.surface.y+arc.w*(1.0-depth),arc.z/f.surface.w*factor*(1.0+.18*k*v*v));
}
void main(){
    int i=gl_VertexID;
    Ice f=Ice(pose,style,surface,orbit,handoff);
    vec2 xy,d;
    if(f.surface.w>0.0) {
        // A strip of 54 sections follows the cylinder. The +/-1 tips land on
        // actual vertices of the mesh, shared in world space with their peers.
        vec2 axis=vec2(f.surface.x,0.0);
        vec2 down=vec2(-axis.y,axis.x)*sign(axis.x);
        vec2 local=vec2(float(i>>1)/24.f-1.125,((i&1)!=0)?1.125:-1.125);
        vec3 base=orbitColumn(f.surface.z,f);
        // Stretch the whole growing flake from its fixed incoming tip.
        // Project after scaling so both tips stay on the same curved strip.
        vec2 offset=local;
        if(f.style.w<0.0 && f.style.x<1.f) {
            offset=vec2((local.x+1.f)*f.style.x-1.f,local.y*f.style.x);
        }
        vec3 column=orbitColumn(f.surface.z+offset.x,f);
        vec2 projected=column.xy-base.xy+vec2(0.0,offset.y*column.z);
        // Rotate both bases into the same frame before bending the seed.
        // Trail.pull uses this transform at the shared tip as well.
        if(f.handoff.z>0.0) {
            vec2 spoke=f.handoff.xy;
            vec2 flatSpoke=local.x*spoke+local.y*vec2(-spoke.y,spoke.x);
            vec2 rot=vec2(cos(f.handoff.w),sin(f.handoff.w));
            vec2 turned=projected.x*rot+projected.y*vec2(-rot.y,rot.x);
            projected=mix(turned*(f.style.z/base.z),flatSpoke,f.handoff.z);
        }
        xy=f.pose.xy+f.pose.z*(axis*projected.x+down*projected.y);
        d=local;
    } else {
        d=(vec2(i&1,i>>1)*2.0-1.0)*1.12;
        vec2 sc=vec2(cos(f.pose.w),sin(f.pose.w));
        xy=f.pose.xy+f.pose.z*(d.x*sc+d.y*f.style.z*vec2(-sc.y,sc.x));
    }
    float scale=min(size.x/size.z,size.y/size.w);
    vec2 ndc=(xy-size.zw*.5)*scale/size.xy*vec2(2.0,-2.0);
    gl_Position=vec4(ndc,0.,1.);
    uv=d;
    vPose=pose;
    vStyle=style;
    vSurface=surface;
    vHand=handoff;
}
