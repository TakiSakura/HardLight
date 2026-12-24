import Foundation
import CoreVideo
import Metal
import simd

/// Synthetic BGRA and registered optical depth only. Compare the complete
/// offscreen Metal output with the original RGB pipeline at the same size.
func testCrystalDepth() throws {
    let w=1920,h=1440
    guard let device=MTLCreateSystemDefaultDevice() else {fatalError("Metal device required")}
    let shader=URL(fileURLWithPath:CommandLine.arguments.dropFirst().first ?? "Light.metal")
    let rgb=try Renderer(device,shader)
    let spatial=try Renderer(device,shader,spatial:true)
    let frame=buffer(w,h)
    CVPixelBufferLockBaseAddress(frame,[])
    let raw=CVPixelBufferGetBaseAddress(frame)!.assumingMemoryBound(to:UInt32.self)
    for y in 0..<h {
        let row=raw.advanced(by:y*CVPixelBufferGetBytesPerRow(frame)/4)
        for x in 0..<w { row[x]=0xff1e1204+UInt32((x/31+y/23)%16) }
    }
    CVPixelBufferUnlockBaseAddress(frame,[])
    let desc=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:w,height:h,mipmapped:false)
    desc.storageMode = .shared
    desc.usage = .renderTarget
    let texture=device.makeTexture(descriptor:desc)!
    let faces=[Face(V(180,250),V(1740,250)),
               Face(V(230,1230),V(1690,1230),V(960,490))]
    let varying:[SIMD4<Float>]=[SIMD4(0.48,1.14,1.14,1),SIMD4(1.14,1.14,0.48,1)]
    let scene=Scene(video:frame,faces:faces,facetDepth:varying)
    let ordinary=Scene(video:frame,faces:faces)
    func render(_ renderer:Renderer,_ input:Scene)->[UInt8] {
        guard let cmd=renderer.render(input,to:texture) else {fatalError("Crystal render failed")}
        cmd.waitUntilCompleted()
        precondition(cmd.status == .completed && cmd.error == nil)
        var bytes=[UInt8](repeating:0,count:w*h*4)
        texture.getBytes(&bytes,bytesPerRow:w*4,from:MTLRegionMake2D(0,0,w,h),mipmapLevel:0)
        return bytes
    }
    let background=render(rgb,Scene(video:frame,faces:[]))
    let full=render(rgb,ordinary)
    let near=[Float](repeating:0.28,count:256*192)
    let far=[Float](repeating:1.6,count:near.count)
    let good=[UInt8](repeating:2,count:near.count)
    let low=[UInt8](repeating:0,count:near.count)
    func update(_ renderer:Renderer,_ depth:[Float],_ quality:[UInt8],_ shield:[Float]?=nil) {
        depth.withUnsafeBufferPointer { z in
            quality.withUnsafeBufferPointer { q in
                renderer.updateOcclusion(z.baseAddress,q.baseAddress,0.75,shield)
            }
        }
    }
    func masked(_ depth:[Float],_ confidence:[UInt8],_ shield:[Float]?=nil)->[UInt8] {
        update(spatial,depth,confidence,shield)
        return render(spatial,scene)
    }
    func light(_ bytes:[UInt8],_ x:Int,_ y:Int)->Int {
        let i=(y*w+x)*4
        return Int(bytes[i])-Int(background[i])
    }
    // Check line core, its off-axis halo, triangle interior, and the glow
    // outside its base. A missed alpha multiplication leaves bright fringes.
    precondition(light(full,540,250)>100 && light(full,540,261)>5)
    precondition(light(full,960,630)>7 && light(full,960,1160)>7 && light(full,960,1241)>5)
    precondition(masked(far,good)==full)
    precondition(masked(near,good)==background)
    precondition(masked(near,low)==full)
    var half=near
    for i in half.indices where i%256<128 {half[i]=1.60}
    let split=masked(half,good)
    var left=0,right=0
    for i in 0..<(w*h) {
        let x=i%w,j=i*4
        if x<940 {
            precondition(split[j]==background[j])
            if full[j] != background[j] {left+=1}
        } else if x>980 {
            precondition(split[j]==full[j])
            if full[j] != background[j] {right+=1}
        }
    }
    precondition(min(left,right)>100_000)
    print("PASS Crystal Metal mirrored partial occlusion, complete face and halo, reference pixels L/R",left,right)

    let crossing=masked([Float](repeating:0.75,count:near.count),good)
    for y in [250,261] {
        precondition(light(crossing,540,y)==light(full,540,y) && light(crossing,1450,y)==0)
    }
    precondition(light(crossing,960,630)==light(full,960,630) && light(crossing,960,1160)==0)
    // The halfway sample lies at 0.676 m in perspective, while linear
    // interpolation in screen space would put it behind the 0.75 m mask.
    for y in [250,261,860] {
        precondition(light(full,960,y)>5 && light(crossing,960,y)==light(full,960,y))
    }
    var holes=good
    for y in 18..<48 {for x in 165..<202 {holes[y*256+x]=0}}
    let hole=masked(near,holes)
    precondition(light(hole,540,250)==light(full,540,250) && light(hole,1450,250)==0)
    precondition(light(hole,960,630)==0)

    // A real HandShield assembled from synthetic mirrored joints must
    // block only its own region even when all confidence samples are low.
    let k=MetricK(SIMD4(1550,1550,960,720))!
    var p=[V](repeating:V(540,350),count:21)
    for f in 0..<5 {for j in 0..<4 {
        p[1+4*f+j]=V(640-Float(f)*42,175-Float(j)*36)
    }}
    let hand=Hand(p:p,z:[Float](repeating:0,count:21))
    var shield=HandShield()
    let palm=PalmFit(center:k.unproject(hand.palm,0.34),across:XYZ(1,0,0),
                     up:XYZ(0,-1,0),normal:XYZ(0,0,-1),quality:1)
    shield.add(hand,palm,k)
    let protected=masked(near,low,shield.values)
    precondition(light(protected,540,250)==0 && light(protected,540,261)==0)
    precondition(light(protected,1450,250)==light(full,1450,250))
    precondition(light(protected,960,630)==light(full,960,630))
    // Depth holes do not turn a hand behind the crystal into a foreground mask.
    let behind=shield.values.map{$0>0 ? Float(1.60):0}
    precondition(masked(near,low,behind)==full)
    update(rgb,near,good,shield.values)
    precondition(render(rgb,scene)==full)
    update(spatial,near,good,shield.values)
    precondition(render(spatial,ordinary)==full)
    spatial.updateOcclusion(nil,nil,0)
    precondition(render(spatial,scene)==full)
    print("PASS Crystal varying line and triangle Z, low-confidence holes, hand coverage, RGB isolation and mask reset")
}
