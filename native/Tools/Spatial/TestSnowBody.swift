import Foundation
import simd

/// Analytic optical-depth planes, with synthetic foreground, confidence
/// holes, camera-space translation and temporary shoulder loss.
func testSnowBody() {
    let k=MetricK(SIMD4<Float>(1550,1550,960,720))!
    let span:Float=590,axis=normalize(V(1,0.14)),down=V(-axis.y,axis.x)
    let shoulder=ShoulderFrame(center:V(865,505),axis:axis,span:span)
    let origin=shoulder.center+down*(0.24*span)
    let mapSize=256*192
    func pixel(_ i:Int)->V {
        return (V(Float(255-i%256),Float(i/256))+0.5)*7.5
    }
    let z:Float=1.05
    func plane(_ center:V,_ depth:Float,_ yaw:Float)->[Float] {
        return (0..<mapSize).map { i in
            let d=(pixel(i)-center)/span
            return 1/(1/depth+yaw*dot(d,axis)+0.035*dot(d,down))
        }
    }
    let original=plane(origin,z,-0.18)
    let a=k.unproject(origin-axis*span*0.5,1/(1/z+0.09))
    let b=k.unproject(origin+axis*span*0.5,1/(1/z-0.09))
    let correct=normalize(b-a)
    let expected=k.unproject(origin,z)
    var tracker=SnowBodyTracker()
    var depth=original
    var q=[UInt8](repeating:2,count:mapSize)
    func observe(_ time:Double,_ frame:ShoulderFrame?,_ hands:[Hand]=[])->SnowBody? {
        depth.withUnsafeBufferPointer {d in q.withUnsafeBufferPointer {c in
            tracker.update(frame,hands,k,d.baseAddress!,c.baseAddress,time)
        }}
    }
    func check(_ x:SnowBody) {
        precondition(distance(x.front,expected)<0.004)
        precondition(dot(x.right,correct)>0.999 && x.right.x>0 && x.right.y>0 && x.right.z>0)
        precondition(abs(x.halfWidth-0.5*distance(a,b))<0.004)
    }
    check(observe(0,shoulder)!)
    // Place a close hand across the chest, with scattered nearer samples
    // and a background leak on the right. Start cold to avoid a stale pass.
    var p=[V](repeating:origin+V(0,64),count:21)
    for i in 0..<5 {for j in 0..<4 {
        p[1+4*i+j]=origin+V((Float(i)-2.5)*28,-48-Float(j)*27)
    }}
    let hand=Hand(p:p,z:[Float](repeating:0,count:21))
    for i in depth.indices {
        let d=pixel(i)-origin
        if abs(d.x)<72 && abs(d.y)<100 {depth[i]=0.52}
        if d.x>142 && d.y>25 {depth[i]=2.7}
        if i%9==0 {q[i]=0;depth[i]=0.31}
        if i%29==0 {depth[i] = .nan}
    }
    tracker=SnowBodyTracker()
    check(observe(1,shoulder,[hand])!)
    // A one-frame jump cannot displace the torso.
    depth=[Float](repeating:0.68,count:mapSize)
    check(observe(1+1.0/60,shoulder)!)
    depth=original
    check(observe(1+2.0/60,shoulder)!)
    check(observe(1.17,nil)!)
    precondition(observe(1.39,nil)==nil)
    q=[UInt8](repeating:0,count:mapSize)
    precondition(observe(1.41,shoulder)==nil)
    q=[UInt8](repeating:2,count:mapSize)
    check(observe(2,shoulder)!)
    let translation=V(135,-42)
    let moved=ShoulderFrame(center:shoulder.center+translation,axis:axis,span:span)
    depth=plane(origin+translation,0.97,0.14)
    let after=observe(2+1.0/60,moved)!
    let target=k.unproject(origin+translation,0.97)
    precondition(distance(after.front,target)>0.01)
    var body=after
    for frame in 2...55 {body=observe(2+Double(frame)/60,moved)!}
    precondition(distance(body.front,target)<0.002 && body.right.z < -0.17)
    let loss=[Float](repeating:.nan,count:mapSize)
    depth=loss
    precondition(observe(3,moved) != nil && observe(3.4,moved)==nil)
    print("PASS synthetic chest position, shoulder width, mirrored yaw, roll, hand exclusion, transient depth errors, movement and bounded loss")
}
