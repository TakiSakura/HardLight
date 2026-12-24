import Foundation
import simd

/// Uncrossed hands with the thumb side farther from the lens. Degrade
/// only model Z. Both the physical positions and rim depths remain fixed.
func testInward() {
    let k=MetricK(SIMD4<Float>(1550,1550,960,720))!
    let z:Float=0.72,width:Float=0.065,height:Float=0.084
    let depth=[Float](repeating:0.6875,count:256*192)
    let confidence=[UInt8](repeating:2,count:256*192)
    func makeHand(_ cx:Float,_ side:Float,_ modelSign:Float)->Hand {
        let center=k.unproject(V(cx,720),z)
        let up=XYZ(0,-1,0)
        let normal=XYZ(side,0,0)
        let wrist=center-0.565*height*up
        let row=XYZ(0,0,side)
        var joints=[XYZ](repeating:wrist,count:21)
        for f in 0..<4 {
            let mcp=wrist+up*height+row*(width*side*(0.5-Float(f)/3))
            for j in 0..<4 {joints[5+4*f+j]=mcp+up*(0.021*Float(j))}
        }
        for j in 0..<4 {
            let i=Float(j)
            joints[1+j]=wrist+up*(0.024+0.012*i)+row*(side*(0.023+0.011*i))+normal*0.004
        }
        return Hand(p:joints.map{k.project($0)},z:joints.map{modelSign*($0.z-wrist.z)*k.fx/z})
    }
    var failures=0
    for leftX:Float in [590,320] {
        let rightX=1920-leftX
        for modelSign:Float in [-1,0] {
            let hands=[makeHand(leftX,1,modelSign),makeHand(rightX,-1,modelSign)]
            let pair=DuoPair(hands)
            var tracker=SpatialTracker()
            tracker.enhanced=true
            var minima=[Float](repeating:.infinity,count:6)
            var passed=0
            for frame in 0..<48 {
                depth.withUnsafeBufferPointer { d in
                    confidence.withUnsafeBufferPointer { q in
                        tracker.update(hands,pair,k,d.baseAddress!,q.baseAddress,1+Double(frame)/60,1)
                    }
                }
                guard frame>=42,let curve=tracker.path,let a=tracker.seatL,let b=tracker.seatR else{continue}
                let start=k.project(curve.a),end=k.project(curve.d)
                let margins:[Float]=[
                    k.project(a.point).x-leftX,rightX-k.project(b.point).x,
                    k.project(curve.point(0.05)).x-start.x,end.x-k.project(curve.point(0.95)).x,
                    a.normal.x,-b.normal.x
                ]
                for i in 0..<6 {minima[i]=min(minima[i],margins[i])}
                if margins.allSatisfy({$0.isFinite && $0>0}) && start.x>leftX && end.x<rightX {passed+=1}
            }
            print("inward",Int(leftX),Int(rightX),"modelZ",Int(modelSign),"passed",passed,"/6 minima [offset px L/R, segment px L/R, normal x L/R]",minima)
            failures+=6-passed
        }
    }
    precondition(failures==0,"Inward hand contact, normal or curve segment failed in \(failures) of 24 settled frames")
}
