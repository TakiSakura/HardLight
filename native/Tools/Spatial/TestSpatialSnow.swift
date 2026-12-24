import Foundation
import simd

/// End-to-end Snowflake gestures, including metric hand tracking. Only the
/// observations, shoulder sample and optical-depth image are synthetic.
func testSpatialSnow() {
    enum Pose {case pinch,open,fist}
    let k=MetricK(SIMD4<Float>(1550,1550,960,720))!
    let options=SpatialOptions(mode:.snow)
    let shoulders=ShoulderFrame(center:V(960,1000),axis:V(1,0),span:620)
    let q=[UInt8](repeating:2,count:256*192)
    var snow=SpatialSnow(),scene=Scene(faces:[]),frame=0
    var fixedGuide=[XYZ]()
    func hand(_ x:Float,_ y:Float,_ pose:Pose)->Hand {
        let center=V(x,y),size:Float=130
        var p=[V](repeating:center,count:21)
        p[0]=center+V(0,0.80)*size
        for i in 0..<4 {
            let base=5+4*i,dx=Float(i)/3-0.5
            p[base]=center+V(dx,-0.20)*size
            p[base+1]=center+V(dx,-0.51)*size
            p[base+2]=center+V(dx,-0.74)*size
            p[base+3]=center+V(dx,pose == .fist ? 0.20:-1.10)*size
        }
        if pose == .pinch {p[4]=center-V(3,0);p[8]=center+V(3,0)}
        if pose == .open {p[4]=center+V(0.8,0.25)*size}
        return Hand(p:p,z:[Float](repeating:0,count:21))
    }
    func step(_ hands:[Hand],_ frames:Int,depth:Float=0.72,shoulder:ShoulderFrame?=nil) {
        // Separate the hand and chest bands so the fitted torso stays at
        // one metre while the palm travels away from the camera.
        var z=[Float](repeating:depth,count:q.count)
        for i in 136*256..<z.count {z[i]=1}
        z.withUnsafeBufferPointer { map in
            q.withUnsafeBufferPointer { confidence in
                for _ in 0..<frames {
                    frame+=1
                    let input=frame%2==0 ? hands:Array(hands.reversed())
                    scene=snow.step(input,Double(frame)/60,nil,map.baseAddress!,k,confidence.baseAddress,
                                    options,shoulderSample:shoulder)
                    if snow.status=="Fixed" && snow.phase == .chain {
                        if fixedGuide.isEmpty {fixedGuide=snow.guide}
                        precondition(!fixedGuide.isEmpty && snow.guide==fixedGuide)
                    } else {precondition(snow.guide.isEmpty)}
                    let meshCount=scene.snowMesh.count/110
                    precondition(scene.snowMesh.count==110*meshCount && meshCount<=scene.ice.count)
                    precondition(scene.ice.prefix(meshCount).allSatisfy{!$0.isPlate && $0.surface.w==1})
                    precondition(scene.snowMesh.allSatisfy{$0.x.isFinite && $0.y.isFinite && $0.z>0.09 && $0.w==1})
                }
            }
        }
    }
    func pair(_ radius:Float)->[Hand] {
        [hand(960,580-radius,.pinch),hand(960,580+radius,.pinch)]
    }
    precondition(snow.phase == .pinch)
    step(pair(38),14)
    precondition(snow.phase == .draw && scene.faces.count==1 && scene.facetDepth.count==1)
    precondition(abs(scene.facetDepth[0].x-0.711)<0.004 && scene.facetDepth[0].w==1)
    precondition(snow.measuredJoints==40 && snow.shield != nil)
    step(pair(150),12)
    precondition(snow.phase == .draw && scene.snowMesh.count==110)
    precondition(scene.ice[0].style.x>0 && scene.ice[0].style.x<1)
    step(pair(270),16)
    precondition(snow.phase == .bloom && scene.snowMesh.count==110 && scene.ice[0].style.x==1)
    step([hand(960,580,.open)],14)
    precondition(snow.phase == .sweep && snow.count==1 && scene.snowMesh.count==110)
    let start=hand(1280,580,.open)
    step([start],24)
    // A valid hand alone cannot calibrate the wearer's orbit.
    precondition(snow.phase == .chain && snow.body==nil && snow.travel==0)
    precondition(snow.controls.isEmpty && scene.ice.count==1 && scene.snowMesh.count==110)
    step([start],12,shoulder:shoulders)
    guard let anchor=snow.body else {preconditionFailure("No torso at pickup")}
    precondition(abs(anchor.front.z-1)<0.002 && abs(anchor.halfWidth-0.20)<0.002)
    precondition(snow.status=="Fixed" && snow.travel>0)
    precondition(snow.transitioning && snow.progress>0 && scene.ice.count==2)
    precondition(scene.ice.filter{$0.style.w == -2}.count==1)
    precondition(scene.snowMesh.count==220 && snow.controls.count==52)
    func checkAnchor() {
        precondition(snow.status=="Fixed" && snow.body?.front==anchor.front)
        precondition(snow.body?.right==anchor.right && snow.body?.halfWidth==anchor.halfWidth)
    }
    func reach(_ i:Int,_ frames:Int=1,_ pose:Pose = .open) {
        let u=Float(i)/40
        step([hand(960+570*u,580-85*u,pose)],frames,depth:0.72+0.37*u*u)
    }
    for i in 23...40 {reach(i)}
    reach(40,48)
    checkAnchor()
    let travel=snow.travel,links=scene.ice.count
    precondition(snow.phase == .chain && snow.count==1 && !snow.lost)
    precondition(links>=4 && scene.snowMesh.count==110*links && travel>0.42)
    let arc=snow.controls.dropFirst(3)
    precondition(arc.count>3 && arc.last!.z-arc.first!.z>0.25)
    precondition(arc.last!.x-arc.first!.x>0.25)
    // The camera is centred on the torso. Recover the circle's axial Z
    // from the endpoints, then test every intermediate point independently.
    func xz(_ p:XYZ)->V {V(p.x,p.z)}
    let a=xz(arc.first!),b=xz(arc.last!)
    let center=V(0,(length_squared(b)-length_squared(a))/(2*(b.y-a.y)))
    let radius=distance(a,center)
    let height=k.unproject(V(960,580),0.702).y
    precondition(abs(center.y-1.10)<0.04 && abs(radius-0.40)<0.04)
    func onCircle(_ p:XYZ)->Bool {
        abs(p.y-height)<0.001 && abs(distance(xz(p),center)-radius)<0.0005
    }
    precondition(arc.allSatisfy(onCircle) && fixedGuide.allSatisfy(onCircle))
    // Recover each strip's centreline from its projected edges. The
    // renderer receives the same horizontal circle as the inset.
    func world(_ vertex:SIMD4<Float>)->XYZ {k.unproject(vertex.lowHalf,vertex.z)}
    for i in stride(from:0,to:scene.snowMesh.count,by:2) {
        precondition(onCircle(0.5*(world(scene.snowMesh[i])+world(scene.snowMesh[i+1]))))
    }
    let centers=(0..<links).map{scene.snowMesh[$0*110+54].z}
    precondition(centers==centers.sorted(by:>) && centers.first!-centers.last!>0.20)
    // Far-to-near rendering places the unfinished tip first. All fully
    // revealed strips must stay fixed even as the tip grows or retracts.
    let complete=scene.snowMesh.dropFirst(110)
    func checkFixedRow() {
        checkAnchor()
        precondition(snow.controls.count==arc.count+3)
        for (p,old) in zip(snow.controls.dropFirst(3),arc) {precondition(distance(p,old)<0.001)}
        precondition(scene.snowMesh.suffix(complete.count).elementsEqual(complete))
    }
    let moved=ShoulderFrame(center:V(1190,1070),axis:normalize(V(1,0.16)),span:530)
    step([hand(1530,495,.open)],36,depth:1.09,shoulder:moved)
    checkFixedRow()
    // Raise the palm without changing X/Z and remove shoulder observations
    // for well over half a second. All further gestures use only this hand.
    step([hand(1530,310,.open)],42,depth:1.09)
    checkFixedRow()
    reach(40,18)
    for i in (0..<40).reversed() {reach(i)}
    reach(0,18)
    checkAnchor()
    precondition(snow.phase == .chain && snow.travel<travel*0.35 && scene.ice.count==1)
    precondition(scene.snowMesh.elementsEqual(complete.suffix(110)))
    for i in 1...40 {reach(i)}
    reach(40,48)
    checkFixedRow()
    precondition(scene.ice.count==links && abs(snow.travel-travel)<0.01)
    reach(40,8,.fist)
    precondition(snow.phase == .burst && !scene.snowMesh.isEmpty)
    precondition(scene.ice.count>scene.snowMesh.count/110 && snow.controls.isEmpty)
    step([],18)
    precondition(snow.phase == .burst && scene.snowMesh.isEmpty && !scene.ice.isEmpty)
    step([],84)
    precondition(snow.phase == .pinch && scene.snowMesh.isEmpty && scene.ice.isEmpty)
    precondition(snow.travel==0 && snow.reference==0 && snow.shield==nil)
    precondition(snow.body==nil && snow.status=="Hold")
    print("PASS spatial Snowflake fixed circle, shoulder motion/loss, raised palm, retract, burst, reset",links,travel)
}
