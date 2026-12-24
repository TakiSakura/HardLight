import Foundation
import CoreVideo
import simd

func testSnowHands() {
    let k=MetricK(SIMD4(1550,1550,960,720))!
    let image=buffer(1920,1440)
    CVPixelBufferLockBaseAddress(image,[])
    memset(CVPixelBufferGetBaseAddress(image),0,CVPixelBufferGetBytesPerRow(image)*1440)
    CVPixelBufferUnlockBaseAddress(image,[])
    func hand(_ x:Float,_ y:Float,_ sign:Float)->Hand {
        var p=[V](repeating:V(x,y),count:21)
        p[0]=V(x,y+120)
        for i in 0..<5 {
            for j in 0..<4 {
                p[1+4*i+j]=V(x+sign*(2.5-Float(i))*40,y+12-Float(j)*40)
            }
        }
        p[4]=V(x+sign*38,y-100)
        p[8]=V(x+sign*52,y-100)
        return Hand(p:p,z:[Float](repeating:0,count:21))
    }
    // Real source Z and confidence buffers are unmirrored. Separate the
    // two subjects in Y while their X coordinates cross in opposite order.
    let good=[UInt8](repeating:2,count:256*192)
    let holes=[UInt8](repeating:0,count:good.count)
    var map=[Float](repeating:0.89,count:good.count)
    for i in 0..<(256*96) {map[i]=0.62}
    var track=SnowHands(),frames=0
    func step(_ h:[Hand],_ q:[UInt8],_ rapid:Bool=true) {
        frames+=1
        map.withUnsafeBufferPointer { z in
            q.withUnsafeBufferPointer { c in
                track.update(frames%2==0 ? h:Array(h.reversed()),Double(frames)/60,
                             image,k,z.baseAddress!,c.baseAddress,rapid)
            }
        }
        precondition(track.raw.count==track.refined.count && track.raw.count==track.poses.count)
        precondition(track.raw.count==track.pinchZ.count)
    }
    var a=hand(540,480,1),b=hand(1380,980,-1)
    for i in 0...60 {
        a=hand(540+14*Float(i),480,1)
        b=hand(1380-14*Float(i),980,-1)
        let single=(22...25).contains(i)
        step(single ? [b]:[a,b],good)
        precondition(track.raw.count==(single ? 1:2))
        precondition(track.raw.last!.wrist==b.wrist && abs(track.pinchZ.last!!-0.89)<0.003)
        if !single {
            precondition(track.raw[0].wrist==a.wrist && abs(track.pinchZ[0]!-0.62)<0.003)
            precondition(distance(track.refined[0].pinch,a.pinch)<20)
            precondition(track.measuredJoints==40 && track.shield != nil)
        }
    }
    step([a],good,false)
    precondition(track.measuredJoints==20 && track.raw[0].wrist==a.wrist)
    let mask=track.shield!
    func z(_ v:V)->Float {mask[Int(v.y/3)*640+Int(v.x/3)]}
    precondition(z(a.palm)>0.55 && z(a.p[12])>0.55 && z(b.palm)==0)
    // Two measured fingertip patches are 4 cm in front of the palm.
    for tip in [4,8] {
        let p=a.p[tip]
        let x=255-Int(p.x/7.5),y=Int(p.y/7.5)
        for j in -2...2 {for i in -2...2 {map[(y+j)*256+x+i]=0.58}}
    }
    for _ in 0..<5 {step([a],good)}
    precondition(abs(track.pinchZ[0]!-0.58)<0.001 && abs(track.poses[0]!.center.z-0.62)<0.003)
    for _ in 0..<3 {step([a],holes)}
    precondition(track.shield != nil && track.measuredJoints==0 && abs(track.pinchZ[0]!-0.58)<0.001)
    for _ in 0..<15 {step([a],holes)}
    precondition(track.shield==nil && track.poses[0]==nil && track.pinchZ[0]==nil)
    step([a],good)
    precondition(abs(track.pinchZ[0]!-0.58)<0.001)
    step([],good)
    precondition(track.raw.isEmpty && track.shield==nil && track.measuredJoints==0)
    step([Hand(p:[],z:[])],good)
    precondition(track.raw.isEmpty && track.poses.isEmpty && track.shield==nil)
    print("PASS SnowHands mirrored finger depth, crossing, single hand, fine mask, brief loss, timeout and recovery",frames)
}
