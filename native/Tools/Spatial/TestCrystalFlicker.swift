import Foundation
import CoreVideo
import Metal
import simd

/// Replay deterministic 60 Hz noise through the same offscreen Crystal shader
/// with and without temporal filtering. No sensor data or wall clock needed.
func testCrystalFlicker() throws {
    guard let device=MTLCreateSystemDefaultDevice() else {fatalError("Metal required")}
    let url=URL(fileURLWithPath:CommandLine.arguments.dropFirst().first ?? "Light.metal")
    let renderer=try Renderer(device,url,spatial:true)
    let w=256,h=192,x=w/2,y=h/2
    let camera=buffer(w,h)
    CVPixelBufferLockBaseAddress(camera,[])
    memset(CVPixelBufferGetBaseAddress(camera),0,CVPixelBufferGetBytesPerRow(camera)*h)
    CVPixelBufferUnlockBaseAddress(camera,[])
    let desc=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:w,height:h,mipmapped:false)
    desc.storageMode = .shared
    desc.usage = .renderTarget
    let target=device.makeTexture(descriptor:desc)!
    // Match a depth texel centre exactly, including the RGB mirror.
    let centre=V(Float(x)+0.5,Float(y)+0.5)
    let line=Face(centre-V(96,0),centre+V(96,0))
    let lineZ:Float=0.700
    let scene=Scene(video:camera,faces:[line],facetDepth:[SIMD4(lineZ,lineZ,0,1)])
    let high=[UInt8](repeating:2,count:w*h)
    let invalid=[UInt8](repeating:0,count:w*h)
    var hole=high
    hole[y*w+(w-1-x)]=0
    func surface(_ z:Float)->[Float] {[Float](repeating:z,count:w*h)}
    func hand(_ z:Float)->[Float] {
        var mask=[Float](repeating:0,count:640*480)
        for j in 214..<270 {for i in 291..<355 {mask[j*640+i]=z}}
        return mask
    }
    let near=surface(lineZ-0.070),far=surface(lineZ+0.160)
    let zNoise=[surface(lineZ-0.008-0.006),surface(lineZ-0.008+0.006)]
    let hNoise=[hand(lineZ-0.008-0.005),hand(lineZ-0.008+0.005)]
    func brightness(_ z:[Float],_ q:[UInt8],_ mask:[Float]?)->Double {
        precondition(z.count==w*h && q.count==w*h)
        renderer.updateOcclusion(z,q,lineZ,mask)
        guard let command=renderer.render(scene,to:target) else {fatalError("No Crystal pass")}
        command.waitUntilCompleted()
        precondition(command.status == .completed && command.error==nil)
        var bgra=SIMD4<UInt8>.zero
        target.getBytes(&bgra,bytesPerRow:4,from:MTLRegionMake2D(x,y,1,1),mipmapLevel:0)
        return 0.0722*Double(bgra.x)+0.7152*Double(bgra.y)+0.2126*Double(bgra.z)
    }
    let visible=brightness(far,high,nil),hidden=brightness(near,high,nil)
    precondition(visible>120 && hidden<1)
    var filter=CrystalStability()
    var frame=0
    func step(_ z:[Float],_ q:[UInt8],_ mask:[Float]?=nil)->Double {
        let t=Double(frame)/60
        frame+=1
        let output=z.withUnsafeBufferPointer { depth in
            q.withUnsafeBufferPointer { confidence in
                filter.update(depth.baseAddress!,confidence.baseAddress,t)
            }
        }
        let stabilizedHand=filter.hand(mask)
        return brightness(output.z,output.q,stabilizedHand)
    }
    func meanJump(_ samples:[Double])->Double {
        zip(samples,samples.dropFirst()).reduce(0.0){$0+abs($1.1-$1.0)}/Double(samples.count-1)
    }
    func compare(_ name:String,_ input:(Int)->([Float],[UInt8],[Float]?)) {
        filter=CrystalStability()
        var raw=[Double](),stable=[Double]()
        for i in 0..<36 {
            let (z,q,mask)=input(i)
            let a=brightness(z,q,mask),b=step(z,q,mask)
            // Ignore initial acquisition in both traces.
            if i>=6 {raw.append(a);stable.append(b)}
        }
        let a=meanJump(raw),b=meanJump(stable)
        print("Crystal 60 Hz",name,"mean |ΔY| on 0–255 scale",String(format:"%.2f → %.2f",a,b))
        precondition(a>20 && b<a*0.85,"Unexpected flicker in "+name)
    }
    compare("scene ±6 mm"){(zNoise[$0%2],high,nil)}
    compare("hand ±5 mm"){(far,high,hNoise[$0%2])}
    compare("both"){(zNoise[$0%2],high,hNoise[$0%2])}
    compare("single confidence hole"){(near,$0%3==0 ? hole:high,nil)}

    // A real foreground withdrawal must be visible in the very next frame.
    filter=CrystalStability()
    for _ in 0..<5 {precondition(step(near,high)<1)}
    precondition(abs(step(far,high)-visible)<1,"Stale scene after 230 mm depth step")
    let front=hand(lineZ-0.075)
    for _ in 0..<5 {precondition(step(far,high,front)<1)}
    precondition(abs(step(far,high,nil)-visible)<1,"Stale hand after withdrawal")
    for _ in 0..<5 {precondition(step(near,high)<1)}
    precondition(step(near,hole)<1 && step(near,hole)<1)
    precondition(abs(step(near,hole)-visible)<1,"An isolated hole persisted beyond two frames")
    precondition(step(near,high)<1)
    _=step(near,invalid);_=step(near,invalid)
    precondition(abs(step(near,invalid)-visible)<1,"Scene occlusion persisted after confidence loss")
    print("PASS Crystal flicker, immediate depth step, hand withdrawal and sustained confidence loss")

    // Fold draws two three-face fans with a common tip. Drive the two
    // palm patches out of phase so flicker cannot cancel in a global mean.
    let left=[centre+V(-94,0),centre+V(-58,-42),centre+V(-58,42)]
    let right=left.map{2*centre-$0}
    let join=(avg(left)+avg(right))*0.5
    let panels=fan(join,left)+fan(join,right)
    let faceZ=[SIMD4<Float>](repeating:SIMD4(lineZ,lineZ,lineZ,1),count:6)
    var fold=Scene(video:camera,faces:panels,facetDepth:faceZ)
    fold.folding=true
    precondition(panels.count==6 && panels.allSatisfy{$0.ab.lowHalf==centre})
    let reach=58
    // Same silhouettes on the two grids. The depth sampler uses raw
    // (unmirrored) texels while the refined hand mask uses mirrored pixels.
    func palmAt(_ u:Float,_ v:Float)->Int {
        let delta=V(u,v)-centre
        let dx=(abs(delta.x)-Float(reach))/24
        let dy=delta.y/35
        return dx*dx+dy*dy<1 ? (delta.x<0 ? -1:1):0
    }
    typealias Inputs=(z:[Float],mask:[Float]?)
    func pair(_ gap:Float,_ phase:Float,_ keepLeft:Bool=true)->Inputs {
        var z=far,mask=[Float](repeating:0,count:640*480)
        for j in 0..<h {for i in 0..<w {
            let side=palmAt(Float(w-i)-0.5,Float(j)+0.5)
            if side==1 || (side == -1 && keepLeft) {
                z[j*w+i]=lineZ-gap+Float(side)*phase*0.006
            }
        }}
        for j in 0..<480 {for i in 0..<640 {
            let side=palmAt((Float(i)+0.5)*0.4,(Float(j)+0.5)*0.4)
            if side==1 || (side == -1 && keepLeft) {
                mask[j*640+i]=lineZ-gap+Float(side)*phase*0.005
            }
        }}
        return (z,mask)
    }
    func readFold(_ input:Inputs,_ stabilize:Bool,_ profile:[UInt8]?=nil)->[Double] {
        if stabilize {
            let t=Double(frame)/60
            frame+=1
            let output=input.z.withUnsafeBufferPointer { depth in
                high.withUnsafeBufferPointer { q in
                    filter.update(depth.baseAddress!,q.baseAddress,t)
                }
            }
            renderer.updateOcclusion(output.z,output.q,lineZ,filter.hand(input.mask),profile)
        } else {renderer.updateOcclusion(input.z,high,lineZ,input.mask,profile)}
        guard let command=renderer.render(fold,to:target) else {fatalError("No Fold pass")}
        command.waitUntilCompleted()
        precondition(command.status == .completed && command.error==nil)
        // Read one strip along the shared crease, through both palm areas.
        var pixels=[UInt8](repeating:0,count:w*4)
        target.getBytes(&pixels,bytesPerRow:w*4,from:MTLRegionMake2D(0,y,w,1),mipmapLevel:0)
        return [x-reach,x+reach,x].map { i in
            0.0722*Double(pixels[4*i])+0.7152*Double(pixels[4*i+1])+0.2126*Double(pixels[4*i+2])
        }
    }
    let unmasked=readFold((far,nil),false)
    precondition(unmasked.min()!>100,"Both Fold creases and the common tip must be visible")
    for gap:Float in [0,-0.008] {
        let phases=[pair(gap,-1),pair(gap,1)]
        filter=CrystalStability()
        var raw=[[Double]](),stable=[[Double]]()
        for i in 0..<30 {
            let input=phases[i%2]
            let a=readFold(input,false),b=readFold(input,true)
            precondition(abs(b[2]-unmasked[2])<1,"The two masks covered the unoccluded common tip")
            if i>=6 {raw.append(a);stable.append(b)}
        }
        for side in 0...1 {
            let a=meanJump(raw.map{$0[side]}),b=meanJump(stable.map{$0[side]})
            print("Fold 60 Hz",side==0 ? "left":"right","gap mm",Int((gap*1000).rounded()),"mean |ΔY|",String(format:"%.2f → %.2f",a,b))
            precondition(a>3 && b<a*0.85,"Fold contact flicker did not improve")
            if gap==0 {precondition(stable.allSatisfy{$0[side]<0.35*unmasked[side]},"Fold contact should favor the hand")}
        }
    }
    let blocking=pair(0.080,0)
    let occluded=readFold(blocking,true)
    precondition(occluded[0]<1 && occluded[1]<1)
    let onlyRight=readFold(pair(0.080,0,false),true)
    precondition(abs(onlyRight[0]-unmasked[0])<1 && onlyRight[1]<1,"Independent hand withdrawal failed")
    let clear=readFold((far,nil),true)
    precondition(clear==unmasked,"Fold glow persisted after both hands withdrew")
    let behind=readFold(pair(-0.110,0),true)
    precondition(behind==unmasked,"Fold occlusion reached a hand behind the virtual faces")
    print("PASS Crystal Fold six faces, per-hand noise, shared tip and independent withdrawal")
    // The same projected crease touches a gripping pad on the left
    // and crosses an ordinary finger on the right. At equal Z the shaft
    // must yield to the panel, while the grip stays attached.
    let labels=(0..<(640*480)).map { UInt8($0%640<320 ? 1:255) }
    let tie=readFold(pair(0,0),false,labels)
    precondition(tie[0]<unmasked[0]*0.35 && tie[1]>unmasked[1]*0.90)
    precondition(readFold(pair(-0.014,0),false,labels)==unmasked)
    let frontFingers=readFold(pair(0.020,0),false,labels)
    precondition(frontFingers[0]<1 && frontFingers[1]<1)
    let noProfile=readFold(pair(0,0),false)
    precondition(noProfile[1]<unmasked[1]*0.35)
    for gap:Float in [0,0.005] {
        let samples=[pair(gap,-1),pair(gap,1)]
        var unstable=[[Double]](),filtered=[[Double]]()
        filter=CrystalStability()
        for i in 0..<30 {
            let a=readFold(samples[i%2],false,labels)
            let b=readFold(samples[i%2],true,labels)
            if i>=6 {unstable.append(a);filtered.append(b)}
        }
        let j=gap==0 ? 0:1
        let raw=meanJump(unstable.map{$0[j]}),smooth=meanJump(filtered.map{$0[j]})
        precondition(smooth<0.35*raw)
        print("PASS Fold",j==0 ? "grip":"shaft","mean |ΔY|",String(format:"%.2f → %.2f",raw,smooth))
    }
    print("PASS Fold pad and finger at equal depth, in front, behind, and mask reset")
}
