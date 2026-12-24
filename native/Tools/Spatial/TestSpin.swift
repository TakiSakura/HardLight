import Foundation
import simd

func testSpin() {
    let k=MetricK(SIMD4<Float>(1550,1550,960,720))!
    // Recover the actual plane normal using the same convention as Metal.
    func normal(_ s:SnowSprite)->XYZ {
        let v=s.surface.lowHalf*sin(s.style.z)
        return XYZ(v,cos(s.style.z))
    }
    func upright(_ s:SnowSprite) {
        precondition(s.isPlate && s.orbit.w<0 && s.surface.lowHalf==V(1,0))
        precondition(abs(normal(s).y)<0.0001 && abs(s.pose.w + .pi/2)<0.0001)
    }
    for i in -72...72 {
        let a=Float(i)*Float.pi/36
        let s=SpinPreview.crystal(V(400,350),225,a,1550,k.principal)
        upright(s)
        let aligned=SpinPreview.alignedSpoke(a,1)
        precondition(abs(aligned-a)<=Float.pi/6+0.0001 && abs(cos(3*aligned))<0.0001)
    }
    // The left rim must come towards the camera on the first quarter turn.
    precondition(normal(SpinPreview.crystal(V(960,720),225,-.pi/2,1550,k.principal)).x < -0.99)
    var previewYaw:Float=0
    for tick in 0..<1080 {
        if let flake=SpinPreview.scene(Double(tick)/120).ice.first,flake.isPlate {
            precondition(flake.style.z<=previewYaw+0.0001)
            previewYaw=flake.style.z
        }
    }
    precondition(previewYaw < -10)
    for fps in [30,60,120] {
        let dt=1/Float(fps)
        func trial(_ strokes:Int)->(duration:Float,turn:Float) {
            var rotor=SpinMomentum()
            func tick(_ v:Float?) {
                let old=rotor.angle
                rotor.advance(v,dt)
                precondition(rotor.angle<=old && (0...15).contains(rotor.speed))
            }
            for j in 0..<strokes {
                if j>0 {for _ in 0..<(fps/10) {tick(nil)}}
                for _ in 0..<(fps/5) {tick(j%2==0 ? 10:-10)}
            }
            let start=rotor.angle
            if strokes==1 {precondition(abs(rotor.speed-9.918)<0.01)}
            var count=0
            while rotor.speed>0 {
                let prior=rotor.speed
                tick(nil)
                count+=1
                precondition(rotor.speed<prior && count<fps*7)
            }
            let stopped=rotor.angle
            tick(nil)
            precondition(rotor.angle==stopped)
            return (Float(count)*dt,start-stopped)
        }
        let a=trial(1),b=trial(2),c=trial(3),d=trial(4),many=trial(40)
        precondition(abs(a.duration-2.63)<0.04 && abs(a.turn-4.82)<0.03)
        precondition(a.duration<b.duration && b.duration<c.duration && c.duration<d.duration)
        precondition(a.turn<b.turn && b.turn<c.turn && c.turn<d.turn && d.turn>2*a.turn)
        precondition(many.duration<6)
        print("Spin coast",fps,"Hz",a,b,c,d,"saturated",many)
        var slow=SpinMomentum()
        slow.advance(13,0.20)
        let initial=slow.speed
        slow.advance(-6,0.28)
        precondition(slow.speed>initial)
        var noise=SpinMomentum()
        noise.advance(10,0.2)
        var idle=noise
        idle.advance(nil,1.2)
        for _ in 0..<12 {noise.advance(-2,0.05);noise.advance(2,0.05)}
        precondition(abs(noise.speed-idle.speed)<0.001)
    }
    var snow=SpatialSnow(),frame=0,scene=Scene(faces:[])
    let z=[Float](repeating:0.72,count:256*192),q=[UInt8](repeating:2,count:z.count)
    func hand(_ y:Float,_ spread:Float=1,pinch:Bool=false,fist:Bool=false)->Hand {
        let c=V(960,y)
        var p=[V](repeating:c,count:21)
        p[0]=c+V(0,104)
        for j in 0..<4 {
            let b=5+4*j,x=(Float(j)-1.5)*43*spread
            for m in 0..<4 {p[b+m]=c+V(x,-26-39*Float(m))}
            if fist {p[b+3]=c+V(x*0.45,32)}
        }
        p[2]=c+V(-70*spread,40)
        p[4]=c+V(-110*spread,0)
        if pinch {p[4]=c-V(3,0);p[8]=c+V(3,0)}
        if fist {p[4]=c}
        return Hand(p:p,z:Array(repeating:0,count:21))
    }
    var still=WristDrive()
    for i in 0..<240 {
        still.update(hand(600,i%2==0 ? 0.28:0.30),Double(i)/60)
        precondition(still.angle==0)
    }
    func step(_ hands:[Hand],_ n:Int) {
        z.withUnsafeBufferPointer { map in q.withUnsafeBufferPointer { confidence in
            for _ in 0..<n {
                frame+=1
                scene=snow.step(hands,Double(frame)/60,nil,map.baseAddress!,k,confidence.baseAddress,
                                SpatialOptions(mode:.spin))
                precondition(snow.controls.isEmpty && snow.body==nil && snow.spinSpeed>=0)
                for s in scene.ice where s.isPlate {upright(s)}
            }
        }}
    }
    step([hand(550,pinch:true),hand(630,pinch:true)],14)
    precondition(snow.phase == .draw && scene.faces.count==1)
    step([hand(320,pinch:true),hand(860,pinch:true)],18)
    precondition(snow.phase == .bloom && scene.snowMesh.count==110)
    // The palm is wholly below the seed. Only the fingertips reach it.
    step([hand(1010)],32)
    precondition(snow.phase == .sweep && scene.ice.count==1 && scene.ice[0].isPlate && snow.spinSpeed==0)
    func checkGap(_ y:Float) {
        let s=scene.ice[0]
        let gap=y-143-s.center.y-s.radius
        precondition(abs(s.center.x-960)<2 && s.center.y-s.radius>=15 && (6...30).contains(gap))
    }
    checkGap(1010)
    let full=scene.ice[0].radius
    for i in 1...30 {step([hand(1010-410*Float(i)/30)],1)}
    step([hand(600)],16)
    checkGap(600)
    precondition(scene.ice[0].radius<full)
    for i in 1...12 {step([hand(600,1-Float(i)/6)],1)}
    let first=snow.spinAngle
    precondition(snow.phase == .chain && first < -0.4 && snow.spinSpeed>3)
    step([hand(600,-1)],20)
    precondition(snow.spinAngle<first-0.4 && snow.spinSpeed>0)
    for i in 1...12 {
        let previous=snow.spinAngle
        step([hand(600,Float(i)/6-1)],1)
        precondition(snow.spinAngle<=previous)
        precondition(scene.ice[0].style.z==snow.spinAngle)
    }
    precondition(snow.spinSpeed>3)
    step([],5)
    precondition(snow.lost && scene.ice.count==1)
    step([hand(600)],8)
    precondition(!snow.lost && snow.phase == .chain)
    step([hand(600,fist:true)],22)
    precondition(snow.phase == .burst && !scene.ice.isEmpty)
    step([],100)
    precondition(snow.phase == .pinch && scene.ice.isEmpty && snow.spinSpeed==0)
    print("PASS Spin screen axis, hover gap, counterclockwise strokes, accumulated inertia at 30/60/120 Hz, pickup, hold, recovery, shatter and reset")
}
