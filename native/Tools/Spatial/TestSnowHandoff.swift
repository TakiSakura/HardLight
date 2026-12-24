import Foundation
import simd

/// Sweep is a tilted plane. Chain must pick up that exact image before
/// bending it onto the fixed circle and revealing any additional links.
func testSnowHandoff() {
    let k=MetricK(SIMD4<Float>(1550,1550,960,720))!
    let body=SnowBody(front:XYZ(0,0,1.08),right:XYZ(1,0,0),halfWidth:0.20)
    var maxSeam:Float=0,maxSpeed:Float=0

    func checkPickup(_ patch:SnowPatch,_ seed:SnowSprite,_ z:V) {
        let flat=SnowPatch.flat(seed,k,z.x,z.y)
        precondition(distance(patch.center,flat.center)<0.00005)
        precondition(distance(patch.flake.center,seed.center)<0.01)
        precondition(patch.flake.style==flat.flake.style)
        // Choosing any of the six spokes as the new axis is equivalent.
        // Recover that choice from the screen projection, independently
        // of which two spokes became head and tail in camera space.
        let spoke=(patch.mesh[102].lowHalf+patch.mesh[103].lowHalf)*0.5-seed.center
        let turn=atan2(spoke.y,spoke.x)-seed.pose.w
        precondition(abs(turn.remainder(dividingBy:Float.pi/3))<0.0001)
        let across=(patch.mesh[55].lowHalf-patch.mesh[54].lowHalf)/2.25
        precondition(abs(length(spoke)-seed.radius)<0.01 && abs(length(across)-seed.radius)<0.01)
        precondition(abs(dot(normalize(spoke),normalize(across)))<0.0001)
        let original=V(cos(seed.pose.w),sin(seed.pose.w))
        for (i,p) in patch.mesh.enumerated() {
            let x=Float(i/2)/24-1.125,y:Float=i%2==0 ? -1.125:1.125
            precondition(distance(p.lowHalf,seed.center+spoke*x+across*y)<0.02)
            let u=dot(p.lowHalf-seed.center,original)/seed.radius
            let depth=1/((0.5+0.5*u)/z.x+(0.5-0.5*u)/z.y)
            precondition(abs(p.z-depth)<0.00005)
        }
    }

    func run(_ fps:Int,_ sign:Float,_ fast:Bool) {
        let sweep=fast ? V(0.71,0.79):V(0.78,0.72)
        let seed=SnowSprite(V(960+sign*82,615),208,sign*(fast ? 1.43:-0.74))
        let entry=V(sign*(fast ? 800:221),fast ? -195:137)
        let start=8.0
        let turn=1.0/3.0, end=turn+0.20
        var orbit=SnowOrbit(seed,k,body,0.75,entry,start,sweep:sweep)
        var instant=SnowOrbit(seed,k,body,0.75,entry,start)
        let guide=orbit.guide
        precondition(!guide.isEmpty && guide==instant.guide)
        var frame=0,finished=false,revealed=false
        var previousReveal:Float=0
        var previous=[SIMD4<Float>](),baseline=[SnowPatch]()
        func step(_ offset:Float?)->[SnowPatch] {
            let age=Double(frame)/Double(fps),t=start+age
            let x=offset.map{seed.center.x+sign*$0}
            let row=orbit.row(x,k,t)
            baseline=instant.row(x,k,t)
            precondition(!row.isEmpty && !instant.transitioning && orbit.guide==guide)
            // Rotation and delayed branches cannot change either the
            // palm's response or the highlighted portion of the circle.
            precondition(orbit.progress==instant.progress && orbit.travel==instant.travel)
            precondition(orbit.diagram==instant.diagram && orbit.locked==instant.locked)
            precondition(instant.axis==nil && orbit.iceProgress<=orbit.progress)
            if let axis=orbit.axis {
                precondition(orbit.transitioning && !orbit.ready)
                precondition(distance(axis.tail,orbit.diagram.last!)<0.00005)
                precondition(distance(axis.tail,baseline.last!.tail)<0.00005)
                if age>=turn {
                    precondition(distance(axis.head,row.last!.tail)<0.00005)
                } else {
                    precondition(distance(k.project(axis.head),seed.center)<0.01)
                }
                for col in 0...54 {
                    let a=axis.mesh[2*col],b=axis.mesh[2*col+1]
                    let mid=(k.unproject(a.lowHalf,a.z)+k.unproject(b.lowHalf,b.z))*0.5
                    precondition(abs(mid.y-orbit.center.y)<0.00005)
                    precondition(abs(distance(mid,orbit.center)-orbit.orbitRadius)<0.00005)
                }
            } else {precondition(orbit.travel-orbit.radius-orbit.iceProgress*(orbit.limit-orbit.radius)<0.00001)}
            if orbit.transitioning {
                precondition(!finished && !orbit.ready && age<end-1e-6)
            } else {
                precondition(age>=end-1e-6)
                finished=true
            }
            if age<=turn {
                precondition(row.count==1 && orbit.iceProgress==0)
                precondition(orbit.axis != nil && orbit.travel>orbit.radius)
                // At the old 200 ms cutoff the first flake must still be turning.
                if frame==fps/5 {precondition(row[0].mesh != baseline[0].mesh)}
            }
            if age>=turn {precondition(row[0].mesh==baseline[0].mesh)}
            if age>turn && age<end && row.count>1 {revealed=true}
            // Divide out the moving hand target. Even with an instant
            // full sweep, the reveal itself must take multiple frames.
            if age<=end {
                precondition(instant.progress>0)
                let reveal=orbit.iceProgress/instant.progress
                let rate=(reveal-previousReveal)*Float(fps)
                precondition(rate >= -0.001 && rate<11 && reveal<=1.0001)
                previousReveal=reveal
            }
            if finished {precondition(orbit.axis==nil && orbit.iceProgress==orbit.progress)}
            for (i,patch) in row.enumerated() {
                precondition(patch.mesh.count==110)
                precondition(patch.mesh.allSatisfy{$0.x.isFinite && $0.y.isFinite && $0.z>0.09 && $0.w==1})
                if i>0 {
                    let gap=distance(row[i-1].tail,patch.head)
                    maxSeam=max(maxSeam,gap)
                    precondition(gap<0.00005)
                }
            }
            if frame==0 {checkPickup(row[0],seed,sweep)}
            // A single-frame jump from the flat image to the bent mesh
            // would have a velocity proportional to the display rate.
            for (a,b) in zip(previous,row[0].mesh) {
                let speed=distance(a.lowHalf,b.lowHalf)*Float(fps)/seed.radius
                maxSpeed=max(maxSpeed,speed)
            }
            previous=row[0].mesh
            frame+=1
            return row
        }
        func checkSettled(_ row:[SnowPatch]) {
            precondition(finished && !orbit.transitioning && orbit.ready==instant.ready)
            precondition(row.count==baseline.count && abs(orbit.travel-instant.travel)<0.00001)
            for (a,b) in zip(row,baseline) {
                precondition(a.mesh==b.mesh && a.flake.style==b.flake.style && a.flake.handoff==b.flake.handoff)
            }
        }

        // The fast case starts at full reach. The slow one keeps moving
        // throughout both phases and finishes after the animation ends.
        var row=[SnowPatch]()
        for i in 0...fps {
            let x=fast ? 800:221+579*Float(i)/Float(fps)
            row=step(x)
        }
        for _ in 0..<fps/2 {row=step(800)}
        precondition(revealed && orbit.ready && row.count>3)
        checkSettled(row)
        let full=row
        for _ in 0..<fps/3 {
            row=step(nil)
            checkSettled(row)
            precondition(row.count==full.count && row.last!.mesh==full.last!.mesh)
        }
        for _ in 0..<fps/2 {
            row=step(0)
            precondition(row[0].mesh==full[0].mesh)
        }
        checkSettled(row)
        precondition(orbit.locked && !orbit.ready && row.count==1)
        for _ in 0..<fps/2 {row=step(800)}
        checkSettled(row)
        precondition(orbit.ready && row.count==full.count)
        for (a,b) in zip(row,full) {precondition(a.mesh==b.mesh)}

        // Reverse, hold, and re-extend before the seed has finished.
        var reversing=SnowOrbit(seed,k,body,0.75,entry,start,sweep:sweep)
        for i in 0...fps/3 {
            let now=start+Double(i)/Double(fps)
            let pull:Float=i<fps/10 ? 0.63:i<fps/5 ? 0:0.28
            let justSeed=reversing.render(pull,k,now)
            precondition(justSeed.count==1 && reversing.transitioning && !reversing.ready)
            precondition((reversing.axis != nil)==(pull>0) && reversing.progress==pull)
            precondition(reversing.guide==guide && reversing.iceProgress==0)
        }
    }
    for fps in [30,60,120] {
        for sign:Float in [-1,1] {run(fps,sign,false);run(fps,sign,true)}
    }
    precondition(maxSpeed>0.5 && maxSpeed<12)
    print("PASS Snowflake Sweep → Chain at 30/60/120 Hz, both directions, slow and fast. Max seam (mm), seed radii/s",maxSeam*1000,maxSpeed)
}
