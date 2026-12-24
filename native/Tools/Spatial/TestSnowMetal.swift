import Foundation
import CoreVideo
import Metal
import simd

/// GPU regression for CPU-projected strips, synthetic optical Z only.
func testSnowMetal() throws {
    guard let device=MTLCreateSystemDefaultDevice() else {fatalError("Metal required")}
    let url=URL(fileURLWithPath:CommandLine.arguments.dropFirst().first ?? "Light.metal")
    let renderer=try Renderer(device,url,spatial:true)
    let rgb=try Renderer(device,url)
    let w=640,h=480
    let frame=buffer(w,h)
    CVPixelBufferLockBaseAddress(frame,[])
    memset(CVPixelBufferGetBaseAddress(frame),0,CVPixelBufferGetBytesPerRow(frame)*h)
    CVPixelBufferUnlockBaseAddress(frame,[])
    let desc=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:w,height:h,mipmapped:false)
    desc.storageMode = .shared;desc.usage = .renderTarget
    let target=device.makeTexture(descriptor:desc)!
    func render(_ scene:Scene,_ pipeline:Renderer?=nil)->[UInt8] {
        guard let cmd=(pipeline ?? renderer).render(scene,to:target) else {fatalError("Snow render failed")}
        cmd.waitUntilCompleted()
        precondition(cmd.status == .completed && cmd.error==nil)
        var pixels=[UInt8](repeating:0,count:w*h*4)
        target.getBytes(&pixels,bytesPerRow:w*4,from:MTLRegionMake2D(0,0,w,h),mipmapLevel:0)
        return pixels
    }
    func blue(_ image:[UInt8],_ x:Int,_ y:Int=240)->UInt8 {image[(y*w+x)*4]}
    func strip(_ center:V,_ radius:Float,_ dx:Float=0,_ dy:Float=0)->[SIMD4<Float>] {
        (0..<110).map { i in
            let u=Float(i>>1)/24-1.125
            let v:Float=i%2==0 ? -1.125:1.125
            let z=0.70+dx*u+dy*v
            let pixel=center+V(u,v)*(radius*0.70/z)
            return SIMD4<Float>(pixel.x,pixel.y,z,1)
        }
    }
    let center=V(320.5,240.5),radius:Float=92
    // Intentionally wrong 2D location. The new mesh must fully determine
    // position even if occlusion is off, with no second orbit transform.
    var seed=SnowSprite(V(24,64),radius,1.2)
    seed.surface.w=1
    var scene=Scene(video:frame,faces:[],ice:[seed],snowMesh:strip(center,radius))
    let clear=render(Scene(video:frame,faces:[]))
    let full=render(scene)
    precondition(blue(full,320)>190 && blue(full,360)>160 && blue(full,24,64)==0)
    let good=[UInt8](repeating:2,count:256*192)
    let low=[UInt8](repeating:0,count:good.count)
    let near=[Float](repeating:0.43,count:good.count)
    let far=[Float](repeating:1.60,count:good.count)
    let front=[Float](repeating:0.50,count:w*h)
    let back=[Float](repeating:1.10,count:w*h)
    renderer.updateOcclusion(near,good,0.7)
    precondition(render(scene)==clear)
    renderer.updateOcclusion(near,low,0.7)
    precondition(render(scene)==full)
    renderer.updateOcclusion(far,good,0.7,front)
    precondition(render(scene)==clear)
    renderer.updateOcclusion(far,good,0.7,back)
    precondition(render(scene)==full)
    // Raw depth must mirror once. HandShield is already mirrored.
    var half=far
    for i in half.indices where i%256>=128 {half[i]=0.48}
    renderer.updateOcclusion(half,good,0.7)
    let halfDepth=render(scene)
    precondition(blue(halfDepth,280)==0 && blue(halfDepth,360)==blue(full,360))
    var shield=back
    for i in shield.indices where i%w>=320 {shield[i]=0.48}
    renderer.updateOcclusion(far,good,0.7,shield)
    let halfShield=render(scene)
    precondition(blue(halfShield,280)==blue(full,280) && blue(halfShield,360)==0)
    renderer.updateOcclusion(nil,nil,0)
    precondition(render(scene)==full)

    // Test both the densely tessellated X and the two-vertex Y direction.
    // Linear interpolation in screen space would miss the central spoke
    // on a surface tilted 30 cm in Z per unit of local Y.
    for alongX in [false,true] {
        scene.snowMesh=strip(center,radius,alongX ? 0.30:0,alongX ? 0:0.30)
        let visible=render(scene)
        let l=alongX ? (280,240):(296,198)
        let r=alongX ? (360,240):(344,282)
        precondition(blue(visible,320)>190)
        precondition(blue(visible,l.0,l.1)>90 && blue(visible,r.0,r.1)>90)
        let crossing=[Float](repeating:0.70,count:w*h)
        renderer.updateOcclusion(far,good,0.7,crossing)
        let split=render(scene)
        precondition(blue(split,l.0,l.1)==blue(visible,l.0,l.1) && blue(split,r.0,r.1)==0)
        renderer.updateOcclusion(nil,nil,0)
        precondition(render(scene)==visible)
    }

    // Three strips exceed a single inline upload. Verify the new batch
    // starts on the third strip and the original shatter pass follows it.
    var link=seed
    link.style.w = -1
    link.openLink(1,next:1)
    let fragment=SnowSprite(V(320.5,390.5),14,0,1,1,1,1)
    let centers=[V(108.5,240.5),center,V(532.5,240.5)]
    let chain=Scene(video:frame,faces:[],ice:[seed,link,link,fragment],
                    snowMesh:centers.flatMap{strip($0,radius)})
    let grown=render(chain)
    for p in centers {precondition(blue(grown,Int(p.x))>190)}
    precondition(blue(grown,320,390)>170)
    var growing=chain
    growing.ice[2].openLink(0.02,next:0)
    let early=render(growing)
    precondition(blue(early,532,390)==blue(grown,532,390))
    precondition(blue(early,532,240)<blue(grown,532,240))
    renderer.updateOcclusion(near,good,0.7)
    let hidden=render(chain)
    for p in centers {precondition(blue(hidden,Int(p.x))==0)}
    let debris=Scene(video:frame,faces:[],ice:[fragment])
    precondition(hidden==render(debris,rgb) && render(debris)==render(debris,rgb))
    print("PASS Snow Metal projection, optical-Z interpolation, occlusion switch, mask orientation, blue growth, multi-strip batches and RGB debris")

    // Sweep can move faster than the seed's turn. The live axis must
    // already be visible beyond the first crystal, before any new link.
    let k=MetricK(SIMD4(530,530,1600,240))!
    let body=SnowBody(front:XYZ(0,0,1),right:XYZ(1,0,0),halfWidth:0.21)
    let pickup=SnowSprite(center,40,-1.39)
    var orbit=SnowOrbit(pickup,k,body,0.70,V(40,0),0,sweep:V(repeating:0.70))
    let row=orbit.render(0.30,k,0.08)
    guard let axis=orbit.axis else {fatalError("Missing main axis during the first turn")}
    precondition(orbit.transitioning && row.count==1 && axis.mesh.count==110)
    // Column 45 has local X=0.75. Undo the pinhole divide before
    // averaging the upper and lower vertices to locate its centreline.
    let a=axis.mesh[90],b=axis.mesh[91]
    let uv=(a.lowHalf*a.z+b.lowHalf*b.z)/(a.z+b.z)
    precondition(uv.x>center.x+52 && uv.x<Float(w-2) && abs(uv.y-center.y)<2)
    let x=Int(uv.x),y=Int(uv.y)
    var seedOnly=Scene(video:frame,faces:[])
    SpatialSnow.compose(row,k,nil,&seedOnly,axis:nil)
    var turning=Scene(video:frame,faces:[])
    SpatialSnow.compose(row,k,nil,&turning,axis:axis)
    renderer.updateOcclusion(far,good,0.70)
    precondition(blue(render(seedOnly),x,y)==0)
    let axisPixel=blue(render(turning),x,y)
    precondition(axisPixel>80,"Main axis was not drawn before the turn completed")
    renderer.updateOcclusion(near,good,0.70)
    precondition(blue(render(turning),x,y)==0)
    renderer.updateOcclusion(far,good,0.70,shield)
    let handMasked=render(turning)
    precondition(blue(handMasked,x,y)==0)
    renderer.updateOcclusion(far,good,0.70)
    precondition(blue(render(turning),x,y)==axisPixel)
    let rolledBack=orbit.render(0,k,0.12)
    var retracted=Scene(video:frame,faces:[])
    SpatialSnow.compose(rolledBack,k,nil,&retracted,axis:orbit.axis)
    precondition(blue(render(retracted),x,y)==0)
    renderer.updateOcclusion(nil,nil,0)
    print("PASS Snow main axis during turn, scene and hand depth, retraction. Blue",axisPixel,"at",x,y)

    // The Spin pivot must stay on the palm even away from the optical
    // centre. An off-axis perspective divide makes an edge-on flake fan out.
    let pivot=V(127.5,158.5)
    for i in 0..<16 {
        let flake=SpinPreview.crystal(pivot,100,Float(i)*Float.pi/8,425,center)
        let spin=Scene(video:frame,faces:[],ice:[flake])
        renderer.updateOcclusion(far,good,0.7)
        let image=render(spin)
        for y in [70,158,246] {
            let peaks=(124...130).map {blue(image,$0,y)}
            precondition(peaks.max()!>60,"Spin tip left the centreline")
        }
        let occupied=(0...253).filter {x in
            (55...261).contains {y in blue(image,x,y)>120}
        }
        precondition(abs(occupied.first!+occupied.last!-254)<=3,"Asymmetric Spin silhouette")
        if i%8==4 {
            precondition(occupied.last!-occupied.first!<30,"Spin axis wobbled")
        }
        renderer.updateOcclusion(near,good,0.7)
        precondition(render(spin)==clear)
    }
    renderer.updateOcclusion(nil,nil,0)
    print("PASS Spin Metal fixed tips, centred silhouette, edge-on projection and depth occlusion")
}
