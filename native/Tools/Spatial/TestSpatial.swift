import Foundation
import CoreVideo
import Metal
import simd

/// Camera-free regression tests. Run from native/ or supply Light.metal as argv[1].
@main struct TestSpatial {
    static func main() throws {
        precondition(Mode.allCases == [.crystal,.snow,.duo,.stack,.spatial,.cards,.spin])
        precondition(Mode.allCases.filter{$0.usesLiDAR} == [.crystal,.snow,.spatial,.cards,.spin])
        precondition(Mode.stack.isPairSnow && !Mode.spatial.isPairSnow && !Mode.cards.isPairSnow)
        testMotion()
        testInward()
        testEdgePoses()
        try checkFrames()
        try testCrystalDepth()
        try testCrystalFlicker()
        testFoldFingers()
        testCrystalTracking()
        testSnowBody()
        testSnowHands()
        testSnowOrbit()
        testSnowHandoff()
        try testSnowMetal()
        testSpatialSnow()
        testSpin()
    }

    static func checkFrames() throws {
        let w=1920,h=1440
        let k=MetricK(SIMD4<Float>(1550,1550,960,720))!
        let bgra=buffer(w,h)
        CVPixelBufferLockBaseAddress(bgra,[])
        memset(CVPixelBufferGetBaseAddress(bgra),0,CVPixelBufferGetBytesPerRow(bgra)*h)
        CVPixelBufferUnlockBaseAddress(bgra,[])
        func hand(_ x:Float,_ side:Float)->Hand {
            var p=[V](repeating:V(x,820),count:21)
            for i in 0..<5 {
                for j in 0..<4 {
                    let u=x+side*(2.5-Float(i))*46
                    p[1+4*i+j]=V(u,640-Float(j)*42)
                }
            }
            return Hand(p:p,z:[Float](repeating:0,count:21))
        }
        let hands=[hand(480,1),hand(1440,-1)]
        let map=[Float](repeating:0.72,count:256*192)
        let confidence=[UInt8](repeating:2,count:map.count)
        testCardRecovery(hands,k,map,confidence)
        var baseline=SpatialGesture(),live=SpatialGesture()
        baseline.tracker.flakeScale=1
        precondition(live.tracker.rapid && live.tracker.enhanced && live.tracker.flakeScale==1.25)
        func step(_ g:inout SpatialGesture,_ frame:Int,_ input:[Hand])->Scene {
            map.withUnsafeBufferPointer { z in
                confidence.withUnsafeBufferPointer { q in
                    g.step(input,Double(frame)/60,bgra,z.baseAddress!,k,q.baseAddress,1)
                }
            }
        }
        var scene=Scene(faces:[]),original=Scene(faces:[])
        for f in 0..<60 {
            original=step(&baseline,f,hands)
            scene=step(&live,f,hands)
        }
        precondition(live.tracker.fresh==2 && live.tracker.rendered && !live.tracker.reversed)
        precondition(scene.ice.count>=5 && original.ice.count==scene.ice.count)
        for (a,b) in zip(original.ice,scene.ice) {
            precondition(a.isPlate && b.isPlate && !a.isCard && !b.isCard && a.pose.z>0 && a.surface.z>0)
            precondition(abs(b.pose.z/a.pose.z-1.25)<0.0001)
            precondition(abs(b.surface.z/a.surface.z-1.25)<0.0001)
            precondition(abs(b.pose.z/k.fx-b.surface.z)<0.0001)
            precondition(distance(a.center,b.center)<0.001 && abs(a.orbit.z-b.orbit.z)<0.0001)
        }
        let reference=live.tracker.zRef
        precondition(abs(reference-0.72)<0.005)
        _=step(&live,60,[hands[0]])
        precondition(live.tracker.predicted && live.tracker.rendered)
        for f in 61..<94 {_=step(&live,f,[])}
        precondition(!live.tracker.rendered && step(&live,94,[]).ice.isEmpty)
        var fist=hands[1]
        for i in [8,12,16,20] {fist.p[i]=fist.p[i-2]}
        for f in 60..<77 {_=step(&baseline,f,[hands[0],fist])}
        precondition(baseline.bursting)
        print("PASS mode order, RGB-only Stack, 125% spatial radius and depth scale, brief occlusion, fist burst")

        guard let device=MTLCreateSystemDefaultDevice() else {fatalError("Metal device required")}
        let shader=URL(fileURLWithPath:CommandLine.arguments.dropFirst().first ?? "Light.metal")
        let stack=try Renderer(device,shader)
        let spatial=try Renderer(device,shader,spatial:true)
        let desc=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:w,height:h,mipmapped:false)
        desc.storageMode = .shared
        desc.usage = .renderTarget
        let target=device.makeTexture(descriptor:desc)!
        func render(_ renderer:Renderer,_ input:Scene)->[UInt8] {
            guard let cmd=renderer.render(input,to:target) else {fatalError("Unable to render synthetic scene")}
            cmd.waitUntilCompleted()
            precondition(cmd.status == .completed && cmd.error==nil)
            var bytes=[UInt8](repeating:0,count:w*h*4)
            target.getBytes(&bytes,bytesPerRow:w*4,from:MTLRegionMake2D(0,0,w,h),mipmapLevel:0)
            return bytes
        }
        let old=Scene.preview(3.6,.stack),preview=Scene.preview(3.6,.spatial)
        precondition(old.ice.contains{$0.isPlate} && preview.ice.contains{$0.isPlate})
        precondition(old.ice.count != preview.ice.count || old.ice[0].center != preview.ice[0].center)
        let clean=render(stack,old)
        precondition(clean != render(stack,Scene(faces:[])))
        precondition(render(spatial,preview) != clean)
        let cards=testCards(hands,k,step:step,render:{render(spatial,$0)})

        // Count actual lit pixels in the two halves of a full spatial frame.
        // Raw depth is unmirrored, whereas the separate hand mask is mirrored.
        func lit(_ input:Scene,_ z:[Float]?,_ q:[UInt8],_ shield:[Float]?=nil)->[Int] {
            if let z {
                z.withUnsafeBufferPointer { d in
                    q.withUnsafeBufferPointer { c in
                        spatial.updateOcclusion(d.baseAddress,c.baseAddress,reference,shield)
                    }
                }
            } else {spatial.updateOcclusion(nil,nil,0)}
            let pixels=render(spatial,input)
            var count=[0,0]
            for i in 0..<(w*h) where pixels[i*4]>60 {count[(i%w)/(w/2)]+=1}
            return count
        }
        let near=[Float](repeating:0.30,count:map.count)
        var half=near
        for i in half.indices where i%256<128 {half[i]=1.50}
        let none=[UInt8](repeating:0,count:confidence.count)
        var shield=[Float](repeating:0,count:640*480)
        for i in shield.indices where i%640<320 {shield[i]=0.30}
        func checkMasks(_ name:String,_ input:Scene)->[Int] {
            let visible=lit(input,nil,confidence),hidden=lit(input,near,confidence)
            let split=lit(input,half,confidence),low=lit(input,near,none)
            let protected=lit(input,near,none,shield)
            print(name,"Metal lit pixels L/R",visible,"near",hidden,"split",split,"low confidence",low,"shield",protected)
            precondition(visible.min()!>1000 && hidden==[0,0])
            precondition(split[0]<visible[0]/8 && split[1]>visible[1]*8/10)
            precondition(low==visible && protected[0]<visible[0]/8 && protected[1]>visible[1]*8/10)
            return visible
        }
        let visible=checkMasks("Spatial",scene)
        precondition(lit(scene,nil,confidence)==visible)
        let visibleCards=checkMasks("Cards",cards)
        var pink=cards
        pink.pinkCards=true
        _=checkMasks("Pink Cards",pink)
        // Leave both spatial masks active. Even an erroneous mask update
        // on the original renderer must have no effect on Stack output.
        near.withUnsafeBufferPointer {z in
            confidence.withUnsafeBufferPointer {q in
                stack.updateOcclusion(z.baseAddress,q.baseAddress,reference,shield)
            }
        }
        precondition(render(stack,old)==clean)
        precondition(lit(cards,nil,confidence)==visibleCards)
        precondition(lit(scene,nil,confidence)==visible)
        print("PASS Metal scene depth, confidence and hand masks in Spatial and Cards, clean Stack, mask reset")
    }
}
