import Foundation
import simd

/// The orbit stays fixed after pickup. Only absolute screen X controls
/// the visible length, regardless of optical depth or hand height.
func testSnowOrbit() {
    let k=MetricK(SIMD4<Float>(1550,1550,960,720))!
    let body=SnowBody(front:XYZ(0,0,1.10),right:XYZ(1,0,0),halfWidth:0.20)
    let seed=SnowSprite(V(960,720),154,0.23)
    let z:Float=0.86
    let origin=k.unproject(seed.center,z)
    let flat=SnowPatch.flat(seed,k,0.66,0.85)
    let spoke=V(cos(seed.pose.w),sin(seed.pose.w))*seed.radius
    precondition(distance(k.project(flat.head),seed.center-spoke)<0.002)
    precondition(distance(k.project(flat.tail),seed.center+spoke)<0.002)
    precondition(abs(flat.head.z-0.85)<1e-5 && abs(flat.tail.z-0.66)<1e-5)

    var maxSeam:Float=0,maxRadial:Float=0,maxHeight:Float=0
    var leftTrace=[Float]()
    for sign:Float in [-1,1] {
        var orbit=SnowOrbit(seed,k,body,z,V(sign*seed.radius,0),0)
        let center=orbit.center,r=orbit.orbitRadius
        precondition(r>0 && distance(origin,center)>0)
        var tick=0
        func x(_ displacement:Float)->Float {seed.center.x+sign*displacement}
        func checkCircle(_ p:XYZ) {
            let v=p-center
            maxRadial=max(maxRadial,abs(length(V(v.x,v.z))-r))
            maxHeight=max(maxHeight,abs(v.y))
        }
        func step(_ palmX:Float?)->[SnowPatch] {
            tick+=1
            let patches=orbit.row(palmX,k,Double(tick)/60)
            if sign<0 {leftTrace.append(orbit.travel)}
            else {precondition(abs(leftTrace[tick-1]-orbit.travel)<0.0001)}
            precondition(!patches.isEmpty && orbit.center==center && orbit.orbitRadius==r)
            for i in patches.indices {
                let patch=patches[i]
                precondition(patch.mesh.count==110 && patch.mesh.allSatisfy{$0.x.isFinite && $0.y.isFinite && $0.z>0.09 && $0.w==1})
                precondition(distance(k.project(patch.center),patch.flake.center)<0.002)
                // Undo projection before averaging each pair of vertices.
                // Columns 3 and 51 coincide with the joined tips.
                func column(_ col:Int)->XYZ {
                    let a=patch.mesh[2*col],b=patch.mesh[2*col+1]
                    return 0.5*(k.unproject(a.lowHalf,a.z)+k.unproject(b.lowHalf,b.z))
                }
                precondition(distance(column(3),patch.head)<0.00005 && distance(column(51),patch.tail)<0.00005)
                if i>0 {maxSeam=max(maxSeam,distance(patches[i-1].tail,patch.head))}
                // Even the seed at pickup and the incomplete link are on the circle.
                checkCircle(patch.head);checkCircle(patch.center);checkCircle(patch.tail)
                for col in 0...54 {checkCircle(column(col))}
            }
            precondition(maxSeam<0.00005 && maxRadial<0.0001 && maxHeight<0.00005)
            return patches
        }
        func settle(_ offset:Float)->[SnowPatch] {
            var row=[SnowPatch]()
            for _ in 0..<48 {row=step(x(offset))}
            return row
        }
        func sweep(_ from:Int,_ to:Int)->[SnowPatch] {
            let steps=max(1,abs(to-from)/12)
            let increasing=to>from
            for i in 1...steps {
                let before=orbit.travel
                _=step(x(Float(from)+Float(to-from)*Float(i)/Float(steps)))
                let delta=orbit.travel-before
                precondition(increasing ? delta >= -0.0001:delta <= 0.0001)
            }
            return settle(Float(to))
        }

        let initial=step(x(0))
        precondition(initial.count==1 && distance(initial[0].center,origin)<0.0001)
        let middle=sweep(0,420)
        let distanceAtRest=orbit.travel
        precondition(middle.count>1 && distanceAtRest>orbit.radius && distanceAtRest<orbit.limit)
        // Different 3D positions with identical projected X cannot add
        // travel. Vary both height and optical range in the fixture.
        for i in 0..<36 {
            let pixel=V(x(420),i%2==0 ? 450:970)
            let sample=k.unproject(pixel,i%3==0 ? 0.49:1.18)
            let held=step(k.project(sample).x)
            precondition(abs(orbit.travel-distanceAtRest)<0.001)
            precondition(distance(held.last!.tail,middle.last!.tail)<0.001)
        }
        // Sub-link changes should be responsive in both directions.
        _=settle(428)
        let fine=orbit.travel-distanceAtRest
        precondition(fine>0.0005 && fine<orbit.radius*0.6)
        _=settle(412)
        precondition(orbit.travel<distanceAtRest-0.0005)
        _=settle(420)
        precondition(abs(orbit.travel-distanceAtRest)<0.003)

        let full=sweep(420,840)
        let fullTravel=orbit.travel
        precondition(orbit.ready && orbit.locked && full.count>middle.count)
        precondition(abs(fullTravel-orbit.limit)<0.002)
        precondition(full.last!.flake.handoff.w>0.99)
        precondition(sign*(full.last!.tail.x-origin.x)>0 && full.last!.tail.z>origin.z+0.6*r)
        // Lose the hand during a fast retreat. No residual spring motion
        // can change the arc if no fresh screen coordinate is available.
        let partial=step(x(630))
        let stopped=orbit.travel
        for _ in 0..<12 {
            let held=step(nil)
            precondition(held.count==partial.count && orbit.travel==stopped)
            for i in held.indices {precondition(held[i].mesh==partial[i].mesh)}
        }
        _=settle(630)
        let retreat=sweep(630,420)
        precondition(abs(orbit.travel-distanceAtRest)<0.003)
        precondition(distance(retreat.last!.tail,middle.last!.tail)<0.003)
        let retracted=sweep(420,0)
        precondition(orbit.locked && !orbit.ready && retracted.count==1)
        precondition(abs(orbit.travel-orbit.radius)<0.0001)
        precondition(distance(retracted[0].center,origin)<0.0001)
        let reopened=sweep(0,840)
        precondition(orbit.ready && abs(orbit.travel-fullTravel)<0.001 && reopened.count==full.count)
        precondition(reopened.last!.flake.handoff.w>0.99)
        for i in full.indices {
            precondition(distance(full[i].head,reopened[i].head)<0.001)
            precondition(distance(full[i].tail,reopened[i].tail)<0.001)
        }
    }
    print("PASS fixed Snow orbit, symmetric X travel, fine reversal, depth/height invariance, hold, re-pull and final branches. Max seam/radial/height error (mm)",1000*maxSeam,1000*maxRadial,1000*maxHeight)
}
