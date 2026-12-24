import CoreVideo
import Foundation
import simd

/// Draw has no fixed leading hand. Keep the two contact tracks in their
/// initial order through crossings, even when only the second is visible.
struct SnowHands {
    private var tracks=[Track(),Track()]
    private var mask=HandShield()
    private var hasMask=false
    private var time:Double = -10
    private(set) var raw=[Hand]()
    private(set) var refined=[Hand]()
    private(set) var poses=[PalmFit?]()
    private(set) var pinchZ=[Float?]()
    private(set) var measuredJoints=0
    var shield:[Float]? {hasMask ? mask.values:nil}

    private struct Track {
        var role=CrystalRole()
        var lastRange:Double = -10
        var pending:Float?
        var offset:Float?
        var tipTime:Double = -10

        // Screen motion and Z are filtered separately. A crossing object
        // cannot change a pinch depth on a single anomalous depth image.
        mutating func accept(_ fit:PalmFit?,_ t:Double)->PalmFit? {
            guard let fit else {pending=nil;return nil}
            let z=fit.center.z,dt=Float(t-lastRange)
            if dt<0.15,let old=role.distanceZ,abs(z-old)>0.046+dt*1.6,
               pending.map({abs(z-$0)>0.04}) ?? true {
                pending=z
                return nil
            }
            pending=nil
            lastRange=t
            return fit
        }

        // Smooth only the offset of the pinch from its current palm.
        // A whole-hand approach therefore changes the output immediately.
        mutating func pinch(_ h:Hand,_ fit:PalmFit,_ joints:[Float],_ k:MetricK,_ t:Double)->Float {
            let z=fit.center.z
            let base=(h.z[0]+h.z[5]+h.z[9]+h.z[13]+h.z[17])*0.2
            func relative(_ i:Int)->Float {
                if joints[i]>0 {return joints[i]-z}
                return max(-0.13,min(0.115,(h.z[i]-base)*z/k.fx))
            }
            let target=0.5*(relative(4)+relative(8))
            let elapsed=Float(t-tipTime)
            if joints[4]>0 || joints[8]>0 {
                let old=offset ?? target
                let alpha:Float=elapsed>0.10 ? 1:1-exp(-max(0,elapsed)*65)
                offset=old+(target-old)*alpha
                tipTime=t
            } else if elapsed>0.085 {offset=nil}
            return max(0.135,z+(offset ?? target))
        }
    }

    private func assignments(_ hands:[Hand],_ fits:[PalmFit?],_ t:Double)->[(Int,Int)] {
        guard let first=hands.first else{return []}
        let fresh=tracks.allSatisfy{t-$0.role.time>=0.42}
        func cost(_ slot:Int,_ index:Int)->Float {
            let track=tracks[slot]
            let z=t-track.lastRange<0.24 ? fits[index]?.center.z:nil
            return track.role.cost(hands[index],z,t)
        }
        if hands.count==1 {
            let firstSlot=fresh ? first.wrist.x<960:cost(0,0)<=cost(1,0)
            return [(firstSlot ? 0:1,0)]
        }
        let direct=fresh ? first.wrist.x<hands[1].wrist.x:
            cost(0,0)+cost(1,1)<=cost(0,1)+cost(1,0)
        return direct ? [(0,0),(1,1)]:[(0,1),(1,0)]
    }

    mutating func update(_ hands:[Hand],_ t:Double,_ image:CVPixelBuffer?,_ k:MetricK,
                         _ map:UnsafePointer<Float>,_ q:UnsafePointer<UInt8>?,_ rapid:Bool) {
        if t<=time || t-time>0.42 {tracks=[Track(),Track()]}
        time=t
        raw.removeAll(keepingCapacity:true)
        refined.removeAll(keepingCapacity:true)
        poses.removeAll(keepingCapacity:true)
        pinchZ.removeAll(keepingCapacity:true)
        measuredJoints=0
        hasMask=false
        let valid=Array(hands.lazy.filter { h in
            h.p.count==21 && h.z.count==21 && h.p.allSatisfy{abs($0.x)<8192 && abs($0.y)<8192}
                && h.z.allSatisfy{$0.isFinite} && h.width>12
        }.prefix(2))
        guard !valid.isEmpty else{return}
        let fits=valid.map { h -> PalmFit? in
            var fallback=WholeHand()
            let body=fallback.read(h,k,map,q,h.palm.x<k.principal.x ? 1:-1)
            let plane=fitPalm(h,k,map,q)
            var best=plane ?? body
            if let a=plane,let b=body,b.center.z+0.070<a.center.z {best=b}
            guard let best,best.quality>0.12,(0.018...0.21).contains(h.width*best.center.z/k.fx) else{return nil}
            return best
        }
        let pixels=image.flatMap { CVPixelBufferLockBaseAddress($0,.readOnly)==kCVReturnSuccess ? $0:nil }
        defer {if let pixels {CVPixelBufferUnlockBaseAddress(pixels,.readOnly)}}
        for (slot,index) in assignments(valid,fits,t) {
            let h=valid[index]
            if t-tracks[slot].role.time>0.15 {tracks[slot]=Track()}
            let fit=tracks[slot].accept(fits[index],t)
            let shown=tracks[slot].role.refine(h,fit,k,t,pixels,rapid)
            let pose=tracks[slot].role.foldMask(shown,fit,k,t)
            raw.append(h)
            refined.append(shown)
            poses.append(pose)
            guard let pose else {pinchZ.append(nil);continue}
            let joints=CrystalTracking.sampleJoints(shown,pose,k,map,q)
            measuredJoints+=joints.filter{$0>0}.count
            pinchZ.append(tracks[slot].pinch(shown,pose,joints,k,t))
            if !hasMask {mask.clear();hasMask=true}
            let v=avg([shown.p[5],shown.p[9],shown.p[13],shown.p[17]])-shown.wrist
            let ratio=abs(dot(shown.p[5]-shown.p[17],V(-v.y,v.x)))/max(1,length_squared(v))
            mask.add(shown,pose,k,side:1-smooth((ratio-0.24)/0.39),jointZ:joints,folding:true)
        }
    }
}
