import Foundation
import Metal

// Only a spatial renderer creates this object. Unavailable depth frames
// leave the textures bound with Zref=0, disabling both masks.
final class MetricOcclusion:CrystalDepthBinding {
    private let z,q,shield,empty,fingerProfile:MTLTexture
    private var hasProfile=false
    private var covered=false
    private var reference:Float=0
    private var useQ=false

    init(_ device:MTLDevice)throws {
        func texture(_ format:MTLPixelFormat,_ width:Int=256,_ height:Int=192)throws ->MTLTexture {
            let d=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:format,width:width,height:height,mipmapped:false)
            d.usage = .shaderRead
            d.storageMode = .shared
            guard let result=device.makeTexture(descriptor:d) else {
                throw NSError(domain:"SpatialStack.DepthTexture",code:1)
            }
            return result
        }
        z=try texture(.r32Float)
        q=try texture(.r8Uint)
        shield=try texture(.r32Float,640,480)
        fingerProfile=try texture(.r8Unorm,640,480)
        empty=try texture(.r32Float,1,1)
        var zero:Float=0
        empty.replace(region:MTLRegionMake2D(0,0,1,1),mipmapLevel:0,withBytes:&zero,bytesPerRow:4)
    }

    func update(_ map:UnsafePointer<Float>?,_ quality:UnsafePointer<UInt8>?,_ referenceZ:Float,_ hand:[Float]?) {
        reference=0;useQ=false;covered=false
        guard let map,referenceZ.isFinite,referenceZ>0 else{return}
        let area=MTLRegionMake2D(0,0,256,192)
        z.replace(region:area,mipmapLevel:0,withBytes:map,bytesPerRow:256*4)
        if let quality {
            q.replace(region:area,mipmapLevel:0,withBytes:quality,bytesPerRow:256)
            useQ=true
        }
        if let hand,hand.count==640*480 {
            hand.withUnsafeBytes{shield.replace(region:MTLRegionMake2D(0,0,640,480),mipmapLevel:0,withBytes:$0.baseAddress!,bytesPerRow:2560)}
            covered=true
        }
        reference=referenceZ
    }

    func bind(_ enc:MTLRenderCommandEncoder,_ size:SIMD4<Float>) {
        var params=SIMD2<Float>(reference,useQ ? 1:0)
        var dims=size
        enc.setFragmentBytes(&dims,length:16,index:0)
        enc.setFragmentBytes(&params,length:8,index:1)
        enc.setFragmentTexture(z,index:0)
        enc.setFragmentTexture(q,index:1)
        enc.setFragmentTexture(covered ? shield:empty,index:2)
    }

    func updateFoldProfile(_ labels:[UInt8]?) {
        hasProfile=false
        guard covered,let labels,labels.count==640*480 else {return}
        labels.withUnsafeBytes {
            fingerProfile.replace(region:MTLRegionMake2D(0,0,640,480),mipmapLevel:0,
                                  withBytes:$0.baseAddress!,bytesPerRow:640)
        }
        hasProfile=true
    }

    func bindCrystal(_ encoder:MTLRenderCommandEncoder,_ depths:[SIMD4<Float>],_ count:Int,_ folding:Bool) {
        // Match the face block exactly. A single zero sentinel is safe
        // when disabled because the fragment shader skips the table.
        let enabled=reference>0 && count>0 && depths.count==count
        let table=enabled ? depths:[SIMD4<Float>.zero]
        var params=SIMD4<Float>(enabled ? reference:0,useQ ? 1:0,folding ? 1:0,0)
        encoder.setFragmentBytes(&params,length:16,index:3)
        table.withUnsafeBytes{encoder.setFragmentBytes($0.baseAddress!,length:$0.count,index:4)}
        encoder.setFragmentTexture(z,index:1)
        encoder.setFragmentTexture(q,index:2)
        encoder.setFragmentTexture(covered ? shield:empty,index:3)
        encoder.setFragmentTexture(folding && hasProfile ? fingerProfile:empty,index:4)
    }

    func bindComposite(_ enc:MTLRenderCommandEncoder,_ size:SIMD4<Float>,_ plates:[SnowSprite]) {
        // If a flake's entire bounding sphere is in front of the hand,
        // its own bloom remains visible too.
        var sources=[SIMD4<Float>]()
        var fronts=[Float]()
        if covered {
            for plate in plates.prefix(41) {
                let farZ=reference*(1+plate.orbit.z)*(1+1.1*plate.surface.z)
                let extent=1.10*abs(sin(plate.style.z))+0.16*abs(cos(plate.style.z))
                fronts.append(reference*(1+plate.orbit.z)*(1-extent*plate.surface.z))
                sources.append(SIMD4<Float>(plate.center.x,plate.center.y,plate.radius*1.2+36,farZ))
            }
        }
        var count=UInt32(sources.count)
        if sources.isEmpty {sources.append(.zero);fronts.append(0)}
        fronts.withUnsafeBytes{enc.setFragmentBytes($0.baseAddress!,length:$0.count,index:5)}
        sources.withUnsafeBytes{enc.setFragmentBytes($0.baseAddress!,length:$0.count,index:4)}
        enc.setFragmentBytes(&count,length:4,index:3)
        var dims=size
        enc.setFragmentBytes(&dims,length:16,index:0)
        enc.setFragmentTexture(covered ? shield:empty,index:2)
    }

    static func source(_ original:String)throws ->String {
        let entry="fragment float4 stackFacet(PrismVarying v [[stage_in]], texture2d_array<float> prints [[texture(3)]]) {"
        let exit="    return float4(body*a,a);"
        guard original.components(separatedBy:entry).count==2,
              original.components(separatedBy:exit).count==2 else {
            throw NSError(domain:"SpatialStack.ShaderLayout",code:1)
        }
        let haloEntry="texture2d<float> halo [[texture(1)]]) {"
        let haloSample="float4 haze=halo.sample(linearSampler,v.xy);"
        guard original.contains(haloEntry),original.contains(haloSample) else{
            throw NSError(domain:"SpatialStack.HaloLayout",code:1)
        }
        let haloInput="texture2d<float> halo [[texture(1)]], texture2d<float> hand [[texture(2)]], constant float4 &dims [[buffer(0)]],constant uint &numLights [[buffer(3)]],constant float4 *lights [[buffer(4)]],constant float *frontZ [[buffer(5)]]) {"
        let haloCode="""
            float4 haze=halo.sample(linearSampler,v.xy);
            // The halo blur runs after the depth prepass. Stop it spilling
            // back onto a hand, while keeping any nearer mesh fragments.
            if(hand.get_width()>1) {
                float2 uv=(v.xy-.5f)*dims.xy/(min(dims.x/dims.z,dims.y/dims.w)*dims.zw)+.5f;
                // Zero is empty space, not a depth at the camera. Keep
                // silhouette coverage separate from the mean occupied Z.
                float2 hxy=uv*float2(640,480)-.5f;
                int2 index=int2(floor(hxy));
                float2 f=fract(hxy);
                float coverage=0.f;
                float weightedZ=0.f;
                for(int j=0;j<2;j++) for(int i=0;i<2;i++) {
                    uint2 loc=uint2(clamp(index+int2(i,j),int2(0),int2(639,479)));
                    float value=hand.read(loc).r;
                    if(value<.12f) continue;
                    float weight=(i?f.x:1.f-f.x)*(j?f.y:1.f-f.y);
                    coverage+=weight;
                    weightedZ+=weight*value;
                }
                float support=weightedZ/max(coverage,1.e-6f);
                float mask=smoothstep(.015f,.18f,coverage);
                if(coverage>.18f && (haze.a>0.f || ice.a>0.f)) {
                    bool front=false;
                    float2 pixel=uv*dims.zw;
                    for(uint j=0;j<numLights;j++) {
                        float4 light=lights[j];
                        float2 dist=pixel-light.xy;
                        if(dot(dist,dist)>=light.z*light.z) continue;
                        if(frontZ[j]<support-.003f) front=true;
                        if(light.w<support-.01f) {mask=0.f;front=true;break;}
                    }
                    // Reject isolated edge samples if no mesh in this
                    // footprint can protrude in front of the surface.
                    if(!front) ice=float4(0.f);
                }
                haze*=1.f-mask;
            }
        """
        let crystalEntry="fragment float4 illuminate(Raster in [[stage_in]],"
        let crystalArgs="constant uint &live [[buffer(2)]]) {"
        let crystalExit="    return light;"
        for marker in [crystalEntry,crystalArgs,crystalExit] {
            guard original.components(separatedBy:marker).count==2 else {
                throw NSError(domain:"HardLight.CrystalShaderLayout",code:1)
            }
        }
        let crystalInput="""
        constant uint &live [[buffer(2)]],
        constant float4 &occ [[buffer(3)]], constant float4 *depths [[buffer(4)]],
        texture2d<float,access::read> sceneZ [[texture(1)]],
        texture2d<uint,access::read> quality [[texture(2)]],
        texture2d<float,access::read> hand [[texture(3)]],
        texture2d<float,access::read> fingers [[texture(4)]]) {
        """
        let crystalOutput="""
            if(occ.x>0.f && light.a>0.f) {
                float z=hlFacetZ(p,a,b,c,f.info.z>.5f,depths[in.id-1]);
                if(z>0.f) light.a*=hlVisibility(uv,z,occ.xy,sceneZ,quality,hand,fingers,true,occ.z>.5f);
            }
            return light;
        """
        let helpers="""
        // XY are squared screen distance and inverse optical depth at
        // the nearest point on an edge, including a collapsed segment.
        float2 hlEdge(float2 p,float2 a,float2 b,float za,float zb) {
            float2 d=b-a;
            float t=saturate(dot(p-a,d)/max(1.e-6f,dot(d,d)));
            float2 diff=p-a-d*t;
            return float2(dot(diff,diff),mix(za,zb,t));
        }
        float hlFacetZ(float2 p,float2 a,float2 b,float2 c,bool triangle,float4 z) {
            if(!(z.w>.5f && z.x>0.f && z.y>0.f) || (triangle && !(z.z>0.f))) return 0.f;
            float3 inv=1.f/float3(z.xy,triangle?z.z:z.y);
            float area=det2(b-a,c-a);
            if(triangle && abs(area)>1.e-5f) {
                float wb=det2(p-a,c-a)/area,wc=det2(b-a,p-a)/area;
                float3 weights=float3(1.f-wb-wc,wb,wc);
                if(all(weights>=0.f)) return 1.f/dot(weights,inv);
            }
            // Never extrapolate a face plane into its glow, especially
            // when the projected triangle is nearly edge-on.
            float2 best=hlEdge(p,a,b,inv.x,inv.y);
            if(triangle) {
                float2 bc=hlEdge(p,b,c,inv.y,inv.z);
                float2 ca=hlEdge(p,c,a,inv.z,inv.x);
                if(bc.x<best.x) best=bc;
                if(ca.x<best.x) best=ca;
            }
            return 1.f/best.y;
        }
        // Compare per sample, then interpolate visibility. Interpolating
        // metres first would invent surfaces at hand/background edges.
        float hlVisibility(float2 uv, float meshZ, float2 params,
                           texture2d<float,access::read> sceneZ,
                           texture2d<uint,access::read> quality, texture2d<float,access::read> hand,
                           texture2d<float,access::read> fingers,bool crystal,bool fold) {
            if (params.x<=0.f) return 1.f;
            if (any(uv<0.f)||any(uv>=1.f)) return 1.f;
            uv.x=1.f-uv.x;
            float2 texel=uv*float2(256,192)-.5f;
            int2 base=int2(floor(texel));
            float2 f=fract(texel);
            float hidden=0.f;
            for(int j=0;j<2;j++) for(int i=0;i<2;i++) {
                uint2 xy=uint2(clamp(base+int2(i,j),int2(0),int2(255,191)));
                float z=sceneZ.read(xy).r;
                uint q=params.y>0.f ? quality.read(xy).r : 2u;
                if (!(z>.16f && z<3.8f) || q==0u || q>2u) continue;
                float weight=(i?f.x:1.f-f.x)*(j?f.y:1.f-f.y);
                float bias=q==1u?.006f:.004f;
                // Ease through the contact band for translucent Crystal
                // faces. Keep the original Spatial plate response intact.
                float gap=meshZ-z;
                float hide=fold ? smoothstep(.002f,.024f,gap)
                    : crystal ? smoothstep(.001f,.019f,gap) : smoothstep(bias,bias+.007f,gap);
                hidden+=weight*hide;
            }
            if(hand.get_width()>1) {
                // Reconstructed visible hand is mirrored and has finer
                // coverage than sceneDepth. Interpolate visibility, not Z.
                float2 hxy=float2(1.f-uv.x,uv.y)*float2(640,480)-.5f;
                int2 index=int2(floor(hxy));
                float2 g=fract(hxy);
                float cover=0.f;
                for(int j=0;j<2;j++) for(int i=0;i<2;i++) {
                    uint2 pos=uint2(clamp(index+int2(i,j),int2(0),int2(639,479)));
                    float handZ=hand.read(pos).r;
                    if(handZ<.12f) continue;
                    float weight=(i?g.x:1.f-g.x)*(j?g.y:1.f-g.y);
                    float gap=meshZ-handZ;
                    // A Fold rim and its gripping finger share the same
                    // measured depth. Resolve that tie inside the hand only.
                    // A face at least 20 mm in front stays fully visible.
                    float hide=fold ? smoothstep(-.020f,.003f,gap)
                        : crystal ? smoothstep(.000f,.016f,gap) : smoothstep(-.013f,-.004f,gap);
                    if(fold && fingers.get_width()>1) {
                        float label=fingers.read(pos).r;
                        if(label>0.f) {
                            // A gripping pad wins ties. Other fingers must
                            // actually pass in front of the translucent face.
                            float pad=smoothstep(-.011f,.003f,gap);
                            float shaft=smoothstep(-.002f,.013f,gap);
                            hide=mix(pad,shaft,saturate((label*255.f-1.f)/254.f));
                        }
                    }
                    cover+=weight*hide;
                }
                hidden=max(hidden,cover);
            }
            return saturate(1.f-hidden);
        }
        """
        let fragment="""
        fragment float4 stackFacet(PrismVarying v [[stage_in]],
                                    texture2d_array<float> prints [[texture(3)]],
                                    constant float4 &dims [[buffer(0)]],
                                    constant float2 &occ [[buffer(1)]],
                                    texture2d<float,access::read> sceneZ [[texture(0)]],
                                    texture2d<uint,access::read> quality [[texture(1)]],
                                    texture2d<float,access::read> hand [[texture(2)]]) {
        """
        let output="""
            float scale=min(dims.x/dims.z,dims.y/dims.w);
            float2 uv=(v.position.xy-.5f*dims.xy)/(scale*dims.zw)+.5f;
            // Fragment position.w is reciprocal clip W. Multiplying the
            // plate centre Z by clip W restores the facet's optical Z.
            float meshZ=occ.x*(1.f+v.material.y)/max(1.e-5f,v.position.w);
            float visibility=hlVisibility(uv,meshZ,occ,sceneZ,quality,hand,hand,false,false);
            if (visibility < .001f) discard_fragment();
            // Remove occluded fragments before resolving MSAA and blurring
            // the glow, so hidden crystals cannot light up through a hand.
            a*=visibility;
            return float4(body*a,a);
        """
        // Factor the original fragment body into a shared helper rather
        // than maintaining a second copy of the snowflake growth shader.
        let snowEntry="""
        fragment float4 snowLight(Raster in [[stage_in]],constant float4 &size [[buffer(0)]],
                                   constant Ice *flakes [[buffer(1)]]) {
        """
        guard original.components(separatedBy:snowEntry).count==2 else {
            throw NSError(domain:"HardLight.SnowShaderLayout",code:1)
        }
        let snowHelper="inline float4 hlSnow(Raster in,constant float4 &size,constant Ice *flakes) {"
        let snowStages="""

        \(snowEntry)
            return hlSnow(in,size,flakes);
        }

        vertex Raster metricSnowQuad(uint i [[vertex_id]],uint id [[instance_id]],
                                     constant float4 &size [[buffer(0)]],
                                     constant float4 *mesh [[buffer(2)]]) {
            float4 p=mesh[110u*id+i];
            float2 d=float2(float(i>>1)/24.f-1.125f,(i&1)?1.125f:-1.125f);
            float scale=min(size.x/size.z,size.y/size.w);
            float2 ndc=(p.xy-.5f*size.zw)*scale/size.xy*float2(2,-2);
            // XY already includes growth, bending, rotation and projection.
            // Optical Z as clip W makes d perspective-correct. The CPU
            // supplies back-to-front draw order for these translucent faces.
            return {float4(ndc*p.z,0.f,p.z),d,id};
        }
        fragment float4 metricSnowLight(Raster in [[stage_in]],
                                        constant float4 &size [[buffer(0)]],
                                        constant float2 &occ [[buffer(1)]],
                                        constant Ice *flakes [[buffer(2)]],
                                        texture2d<float,access::read> sceneZ [[texture(0)]],
                                        texture2d<uint,access::read> quality [[texture(1)]],
                                        texture2d<float,access::read> hand [[texture(2)]]) {
            float4 light=hlSnow(in,size,flakes);
            if(occ.x>0.f && light.a>0.f) {
                float scale=min(size.x/size.z,size.y/size.w);
                float2 uv=(in.position.xy-.5f*size.xy)/(scale*size.zw)+.5f;
                float z=1.f/max(in.position.w,1.e-5f);
                light.a*=hlVisibility(uv,z,occ,sceneZ,quality,hand,hand,true,false);
            }
            return light;
        }
        """
        return original.replacingOccurrences(of:crystalEntry,with:helpers+"\n"+crystalEntry)
            .replacingOccurrences(of:crystalArgs,with:crystalInput)
            .replacingOccurrences(of:crystalExit,with:crystalOutput)
            .replacingOccurrences(of:entry,with:fragment)
            .replacingOccurrences(of:exit,with:output)
            .replacingOccurrences(of:haloEntry,with:haloInput)
            .replacingOccurrences(of:haloSample,with:haloCode)
            .replacingOccurrences(of:snowEntry,with:snowHelper) + snowStages
    }
}
