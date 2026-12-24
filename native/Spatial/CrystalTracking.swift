import CoreVideo
import Foundation
import simd

// Maintain a distinct track for the leading and supporting hand. The
// left/right screen order is only used to acquire the initial pair.
struct CrystalRole {
    var time:Double = -10
    var last:Hand?
    var velocity=V.zero
    var distanceZ:Float?
    private var maskSample:(pose:PalmFit,center:V,width:Float,time:Double)?

    mutating func foldMask(_ h:Hand,_ fit:PalmFit?,_ k:MetricK,_ t:Double)->PalmFit? {
        if let fit {
            maskSample=(fit,h.palm,h.width,t)
            return fit
        }
        // Only carry the range, and only on a still observed, matched
        // hand. Rebuild the silhouette from this frame's 21 landmarks.
        guard let s=maskSample,t>=s.time,t-s.time<CrystalDepth.foldRangeLifetime,
              distance(s.center,h.palm)<0.75*s.width,
              abs(h.width-s.width)<0.32*s.width else {return nil}
        return PalmFit(center:k.unproject(h.palm,s.pose.center.z),across:s.pose.across,
                       up:s.pose.up,normal:s.pose.normal,quality:s.pose.quality)
    }
    var contact=ContactTrack()
    var movement=PalmMotion()
    var spring=GuideSpring()
    var drive:Float=0

    func cost(_ hand:Hand,_ range:Float?,_ t:Double)->Float {
        guard let last,t-time<0.42 else{return 2.4}
        let width=max(36,(hand.width+last.width)*0.5)
        // A fast closing movement can stop at the seal. Even at low frame
        // rates, extrapolation must not jump into the opposite wrist.
        let travel=velocity*Float(min(0.05,max(0,t-time)))
        let predicted=travel*min(1,0.55*width/max(0.001,length(travel)))
        let wrist=distance(last.wrist+predicted,hand.wrist)
        let palm=distance(last.palm+predicted,hand.palm)
        var score=(wrist*0.59+palm*0.41)/width
        score+=0.20*abs(log(max(0.1,hand.width/last.width)))
        if let z=distanceZ,let d=range {score+=min(1.65,abs(z-d)*8)}
        return score
    }

    mutating func refine(_ h:Hand,_ fit:PalmFit?,_ k:MetricK,_ t:Double,
                         _ image:CVPixelBuffer?,_ rapid:Bool)->Hand {
        let gap=t-time
        if gap>0.15 || gap<=0 {self=CrystalRole()}
        let dt=Float(min(0.05,max(0.001,t-time)))
        if let last {
            let delta=h.palm-last.palm
            // An isolated reacquisition jump conveys position but not
            // velocity. Do not carry a spurious crossing into the next frame.
            if length(delta)>max(1.1*last.width,4800*dt) {
                velocity = .zero
            } else {
                var v=delta/dt
                v*=min(1,4800/max(1,length(v)))
                velocity=dot(v,velocity)<0 ? v:mix(velocity,v,1-exp(-dt*52))
            }
        }
        last=h;time=t
        if let z=fit?.center.z {distanceZ=z}
        var shown=contact.refine(h,frame:image,dt:dt)
        // Use the same translation estimator as the Spatial endpoints.
        // The motion cue only moves the common palm frame. Individual tip
        // deformations still follow the unmirrored RGB texture patches.
        let center=h.palm
        let r=distanceZ ?? 0.7
        let proxy=PalmContact(point:k.unproject(center,r),normal:fit?.normal ?? XYZ(0,0,-1),
                              up:fit?.up ?? XYZ(0,-1,0),radius:0.03)
        let cue=movement.read(h,proxy,nil,0,k,t,false)
        drive=rapid ? cue?.drive ?? 0:0
        let chart=k.unproject(center,1)
        let rate=68+110*drive-113*(rapid ? cue?.steady ?? 0:0)
        let filtered=spring.push(chart,dt,max(52,rate),4.0,rapid ? cue?.transport:nil)
        let shift=k.project(filtered)-shown.palm
        let bounded=shift*min(1,0.13*h.width/max(0.1,length(shift)))
        for i in shown.p.indices {
            let w:Float=i>0 && i%4==0 ? 0.48+0.45*drive:1
            shown.p[i]+=bounded*w
        }
        return shown
    }
}

struct CrystalTracking {
    private(set) var gesture=Gesture()
    private var roles=[CrystalRole(),CrystalRole()]
    private var depth=CrystalDepth()
    private var lastGood:Double = -10
    private(set) var shield=HandShield()
    private(set) var covered=false
    private(set) var reference:Float=0
    private(set) var handCount=0
    private(set) var measuredJoints=0
    private(set) var fast:Float=0
    init(swap:Bool=false) {gesture=Gesture(swap:swap,mode:.crystal)}

    // Only fill a fine finger capsule with scene depth when a local
    // cluster agrees with that finger's anatomical depth estimate.
    static func sampleJoints(_ h:Hand,_ fit:PalmFit,_ k:MetricK,
                              _ map:UnsafePointer<Float>,_ q:UnsafePointer<UInt8>?)->[Float] {
        var result=[Float](repeating:0,count:21)
        let base=(h.z[0]+h.z[5]+h.z[9]+h.z[13]+h.z[17])*0.2
        for i in 1...20 {
            let p=h.p[i],z=fit.center.z
            guard p.x>=0,p.x<1920,p.y>=0,p.y<1440 else{continue}
            let x=255-Int(p.x/7.5),y=Int(p.y/7.5)
            let expected=z+min(0.12,max(-0.12,(h.z[i]-base)*z/k.fx))
            var votes=[Float]()
            for j in max(0,y-1)...min(191,y+1) {
                for u in max(0,x-1)...min(255,x+1) {
                    let index=j*256+u,v=map[index]
                    guard (1...2).contains(q?[index] ?? 2),v>0.16,v<3.8,
                          abs(v-expected)<0.066 else{continue}
                    votes.append(v)
                }
            }
            if votes.count>=3 {
                votes.sort()
                let mid=votes[votes.count/2]
                if votes.filter({abs($0-mid)<0.016}).count>=3 {result[i]=mid}
            }
        }
        return result
    }
    mutating func step(_ observations:[Hand],_ t:Double,_ video:CVPixelBuffer?,
                       _ map:UnsafePointer<Float>,_ k:MetricK,_ q:UnsafePointer<UInt8>?,
                       _ options:SpatialOptions)->Scene {
        let hands=Array(observations.filter{$0.p.count==21 && $0.z.count==21 &&
            $0.p.allSatisfy{$0.x.isFinite && $0.y.isFinite} && $0.z.allSatisfy{$0.isFinite}}.prefix(2))
        var fits=[PalmFit?]()
        for h in hands {
            var whole=WholeHand()
            let side:Float=h.palm.x<k.principal.x ? 1:-1
            let body=whole.read(h,k,map,q,side)
            let plane=fitPalm(h,k,map,q)
            let chosen:PalmFit?
            if let body,let plane,body.center.z+0.070<plane.center.z {chosen=body}
            else {chosen=plane ?? body}
            // Reject depth votes on a wall seen through the finger gaps.
            if let f=chosen,(0.018...0.21).contains(h.width*f.center.z/k.fx) {fits.append(f)}
            else {fits.append(nil)}
        }
        handCount=hands.count
        let single=gesture.stage == .hold || gesture.stage == .transfer
        var owners=[Int]()
        var freeOnly=false
        if hands.count==2 {
            let direct=roles[0].cost(hands[0],fits[0]?.center.z,t)+roles[1].cost(hands[1],fits[1]?.center.z,t)
            let flip=roles[0].cost(hands[1],fits[1]?.center.z,t)+roles[1].cost(hands[0],fits[0]?.center.z,t)
            let firstLeading=(hands[0].wrist.x<hands[1].wrist.x)==gesture.swap
            let initial=roles.allSatisfy {t-$0.time>=0.42}
            owners=(initial ? firstLeading:direct<=flip) ? [0,1]:[1,0]
        } else if single,let h=hands.first {
            let range=fits[0]?.center.z
            let a=roles[0].cost(h,range,t),b=roles[1].cost(h,range,t)
            // The free hand may wave across the held object. When it is
            // the only hand detected, keep it as an occluder, not an owner.
            freeOnly=t-roles[1].time<0.33 && b+0.38<a
            if !freeOnly {owners=[0]}
        }
        var raw=[Hand](),refined=[Hand]()
        var masking=hands
        let pixels=video.flatMap{CVPixelBufferLockBaseAddress($0,.readOnly)==kCVReturnSuccess ? $0:nil}
        if freeOnly {
            // Maintain the free hand's identity while the owner is hidden.
            // Do not time out and promote an unchanged occluder to owner.
            masking[0]=roles[1].refine(hands[0],fits[0],k,t,pixels,options.rapid)
        }
        for (role,i) in owners.enumerated() {
            let h=roles[role].refine(hands[i],fits[i],k,t,pixels,options.rapid)
            raw.append(hands[i]);refined.append(h);masking[i]=h
        }
        if let pixels {CVPixelBufferUnlockBaseAddress(pixels,.readOnly)}
        fast=roles[0].drive
        if !owners.isEmpty {lastGood=t}
        gesture.update(raw,t,tracked:refined,fastFollow:fast)
        let folding=gesture.stage == .fold
        let depths=depth.update(gesture,k,map,q,t)
        var shapes=depth.projected
        if gesture.lost {
            let fade=1-smooth((Float(t-lastGood)-0.12)/0.20)
            if fade<=0 {shapes=[]}
            else {for i in shapes.indices {shapes[i].info.w*=fade}}
        }
        let valid = !shapes.isEmpty && depths.count==shapes.count && depths.contains{$0.w>0}
        reference=valid ? depths.first(where:{$0.w>0})!.x:0
        covered=false;measuredJoints=0
        if options.occlude && valid {
            shield.clear()
            for (i,h) in masking.enumerated() {
                let role=owners.firstIndex(of:i)
                var current=fits[i]
                if folding,let role {current=roles[role].foldMask(h,current,k,t)}
                guard let fit=current else{continue}
                let v=avg([h.p[5],h.p[9],h.p[13],h.p[17]])-h.wrist
                let ratio=abs(dot(h.p[5]-h.p[17],V(-v.y,v.x)))/max(1,length_squared(v))
                var joints=Self.sampleJoints(h,fit,k,map,q)
                measuredJoints+=joints.filter{$0>0}.count
                if folding,let role,depths.count==6 {
                    // Share the exact three contact depths between each fan
                    // and its finger capsules. Preserve a nearer occluder.
                    for (j,id) in [4,12,20].enumerated() {
                        let grip=depths[role*3+j].y
                        if joints[id]==0 || abs(joints[id]-grip)<0.025 {joints[id]=grip}
                    }
                }
                shield.add(h,fit,k,side:1-smooth((ratio-0.24)/0.39),jointZ:joints,folding:folding)
                covered=true
            }
        }
        return Scene(video:video,faces:shapes,facetDepth:valid ? depths:[],folding:folding)
    }
}
