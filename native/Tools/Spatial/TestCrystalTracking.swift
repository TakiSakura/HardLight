import Foundation
import CoreVideo
import simd

/// Drive the RGB-D adapter itself. Inputs are synthetic, including the black
/// camera texture and the optical-Z map. Coordinates are mirrored pixels.
func testCrystalTracking() {
    let k=MetricK(SIMD4(1550,1550,960,720))!
    let image=buffer(1920,1440)
    CVPixelBufferLockBaseAddress(image,[])
    memset(CVPixelBufferGetBaseAddress(image),0,CVPixelBufferGetBytesPerRow(image)*1440)
    CVPixelBufferUnlockBaseAddress(image,[])
    let map=[Float](repeating:0.72,count:256*192)
    let good=[UInt8](repeating:2,count:map.count)
    let bad=[UInt8](repeating:0,count:map.count)
    func pose(_ x:Float,_ y:Float,_ gap:Float=16,_ closed:Bool=false)->Hand {
        var p=[V](repeating:V(x,y),count:21)
        p[0]=V(x,y+120)
        for i in 0..<4 {
            let a=x+Float(2*i-3)*17
            let j=5+i*4
            p[j]=V(a,y+16)
            p[j+1]=V(a,y-24)
            p[j+2]=V(a,y-54)
            p[j+3]=V(a,closed ? y+14:y-90)
        }
        p[4]=V(x-gap/2,y);p[8]=V(x+gap/2,y)
        return Hand(p:p,z:[Float](repeating:0,count:21))
    }
    for swap in [false,true] {
        let sign:Float=swap ? -1:1
        var tracker=CrystalTracking(swap:swap)
        var options=SpatialOptions(mode:.crystal,swapped:swap)
        var scene=Scene(faces:[])
        var stages=Set<Int>()
        var n=0
        func tick(_ hands:[Hand],_ count:Int=1,_ confidence:[UInt8]=good) {
            for _ in 0..<count {
                n+=1
                let observed=n%2==0 ? Array(hands.reversed()):hands
                scene=map.withUnsafeBufferPointer { z in
                    confidence.withUnsafeBufferPointer { q in
                        tracker.step(observed,Double(n)/60,image,z.baseAddress!,k,q.baseAddress,options)
                    }
                }
                stages.insert(tracker.gesture.stage.rawValue)
                precondition(scene.facetDepth.isEmpty || scene.facetDepth.count==scene.faces.count)
                precondition(scene.facetDepth.allSatisfy{
                    $0.w==1 && min($0.x,$0.y,$0.z)>0.1 && max($0.x,$0.y,$0.z)<3.8
                })
            }
        }
        func pair(_ offset:Float,_ lift:Float=0,_ gap:Float=16)->[Hand] {
            [pose(960+sign*offset,720-lift),pose(960-sign*offset,720,gap)]
        }
        tick(pair(120),10)
        precondition(tracker.gesture.stage == .draw && scene.faces.count==1)
        precondition(scene.faces[0].info.z==0 && scene.facetDepth.count==1)
        precondition(tracker.covered && tracker.measuredJoints==40)
        tick(pair(120,320),10)
        precondition(tracker.gesture.stage == .stretch)
        tick(pair(120,320,190),10)
        precondition(tracker.gesture.opened && scene.faces[0].info.z==1)
        tick([],4)
        precondition(!scene.faces.isEmpty && !tracker.covered)
        tick(pair(56),12)
        precondition(tracker.gesture.stage == .weave && scene.facetDepth.count==6)
        tick(pair(380),12)
        precondition(tracker.gesture.stage == .fold && scene.folding)
        // Brief LiDAR holes retain the hand mask at the present landmarks,
        // then the six panels fade instead of flashing at full opacity.
        let spread=pair(380)
        tick(spread,3,bad)
        precondition(scene.facetDepth.count==6 && tracker.covered && tracker.measuredJoints==0)
        tick(spread,5,bad)
        precondition(scene.facetDepth.count==6 && tracker.covered && scene.faces[0].info.w<0.74)
        tick(spread,8,bad)
        precondition(scene.faces.isEmpty && scene.facetDepth.isEmpty && !tracker.covered)
        tick(spread,5)
        precondition(scene.faces.count==6 && scene.folding && tracker.covered)
        for i in 0..<36 {
            let moving=pair(210+Float(abs(i-18))*5,Float(i-18)*3)
            tick(moving)
            let visible=tracker.gesture.visible
            precondition(visible.count==2 && tracker.gesture.stage == .fold)
            precondition((visible[0].wrist.x-visible[1].wrist.x)*sign>0)
            let join=(avg(visible[0].rim)+avg(visible[1].rim))*0.5
            precondition(scene.faces.count==6 && scene.facetDepth.count==6)
            for j in 0..<6 {
                precondition(distance(scene.faces[j].ab.lowHalf,join)<0.001)
                precondition(scene.faces[j].ab.highHalf==visible[j/3].rim[j%3])
                precondition(scene.facetDepth[j].x==scene.facetDepth[0].x)
                precondition(scene.facetDepth[j].z==scene.facetDepth[(j/3)*3+(j+1)%3].y)
            }
        }
        for _ in 0..<18 {
            tick(pair(70))
            if tracker.gesture.stage == .transfer {break}
        }
        precondition(tracker.gesture.stage == .transfer && tracker.gesture.seal.count==6 && !scene.folding)
        precondition(scene.faces[0].ab.lowHalf==scene.faces[3].ab.lowHalf)
        let owner=pose(960+sign*70,720,180)
        tick([owner],48)
        precondition(tracker.gesture.stage == .hold && scene.facetDepth.count==6)
        precondition(tracker.covered && tracker.measuredJoints==20)
        precondition(distance(scene.faces[0].ab.lowHalf,scene.faces[3].ab.lowHalf)>100)
        let depthRange=scene.facetDepth.flatMap{[$0.x,$0.y,$0.z]}
        precondition(depthRange.max()!-depthRange.min()!>0.05)
        let hold=tracker.gesture.anchor
        tick([owner],20)
        precondition(distance(hold,tracker.gesture.anchor)<1)
        // A short hole may coast. Sustained invalid range must drop the
        // depth mask without interrupting RGB ownership or the hold.
        tick([owner],3,bad)
        precondition(!tracker.covered && scene.facetDepth.count==6)
        tick([owner],12,bad)
        precondition(!tracker.covered && tracker.reference==0 && scene.facetDepth.isEmpty)
        precondition(tracker.gesture.stage == .hold && scene.faces.count==6)
        tick([owner],8)
        precondition(tracker.covered && scene.facetDepth.count==6)
        options.occlude=false
        tick([owner])
        precondition(!tracker.covered && scene.facetDepth.count==6)
        options.occlude=true
        // A free hand crosses the moving owner's X coordinate, then is
        // the only observation for 400 ms. It must not take the crystal.
        var peak:Float=0
        let target=pose(960-sign*290,720,180)
        let other=pose(960+sign*290,490,180)
        for i in 0...24 {
            let a=pose(960+sign*(70-15*Float(i)),720,180)
            let b=pose(960-sign*(70-15*Float(i)),490,180)
            tick([a,b])
            precondition(tracker.gesture.stage == .hold && tracker.handCount==2)
            precondition(distance(tracker.gesture.visible[0].wrist,a.wrist)<20)
            peak=max(peak,tracker.fast)
        }
        precondition(peak>0.7 && (hold.x-tracker.gesture.anchor.x)*sign>300)
        tick([other],3)
        precondition(tracker.gesture.lost && tracker.gesture.stage == .hold)
        // Keep the supporting hand visible past the initial 330 ms
        // assignment gate. Once the owner times out, stale geometry fades.
        tick([other],21)
        precondition(tracker.gesture.lost && tracker.gesture.stage == .hold)
        precondition(scene.faces.isEmpty && scene.facetDepth.isEmpty && !tracker.covered)
        tick([target],16)
        precondition(!tracker.gesture.lost && tracker.covered && scene.faces.count==6)
        precondition(abs(tracker.gesture.anchor.x-target.palm.x)<1)
        tick([pose(target.palm.x,720,20,true)],18)
        precondition(tracker.gesture.stage == .done && scene.faces.isEmpty)
        precondition(scene.facetDepth.isEmpty && !tracker.covered && tracker.reference==0)
        tick(pair(110),10)
        precondition(tracker.gesture.stage == .draw && scene.facetDepth.count==1)
        precondition(stages.count==Stage.allCases.count)
        print("PASS Crystal RGB-D eight stages, seal, hold, depth dropout, crossing, release and restart. Swap",swap,"frames",n)
    }
}
