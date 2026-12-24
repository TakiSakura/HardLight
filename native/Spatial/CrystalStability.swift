import Foundation

struct CrystalSurface {
    var z=[Float](repeating:0,count:256*192)
    var q=[UInt8](repeating:0,count:256*192)
}

// Smooth optical Z within one observed surface. Never average foreground
// Z with the background. A moving silhouette is replaced this frame.
struct CrystalStability {
    private var last:Double = -1
    private var filtered=CrystalSurface()
    private var ages=[UInt8](repeating:0,count:256*192)
    private var priorHand:[Float]?
    private var slow:Float=1
    private var continuity=false

    @inline(__always) private func adapt(_ old:Float,_ new:Float)->Float {
        let delta=abs(new-old)
        guard old>0.15,delta<0.032 else{return new}
        let a=slow+(1-slow)*smooth((delta-0.010)/0.022)
        return old+(new-old)*a
    }
    mutating func update(_ z:UnsafePointer<Float>,_ q:UnsafePointer<UInt8>?,_ t:Double)->CrystalSurface {
        let dt=t-last
        continuity=dt>0 && dt<0.050
        slow=continuity ? 1-exp(-Float(dt)*13):1
        if !continuity {priorHand=nil}
        last=t
        var next=CrystalSurface()
        for i in 0..<(256*192) {
            let value=z[i],conf=q?[i] ?? 2
            let old=filtered.z[i]
            if conf>0 && conf<=2 && value>0.16 && value<3.8 {
                next.z[i]=continuity ? adapt(old,value):value
                next.q[i]=conf
                ages[i]=0
            } else if continuity && old>0.16 && ages[i]<2 && i>=256 && i<256*191 && i%256>0 && i%256<255 {
                // Missing depth may borrow its previous measurement for
                // two frames, only with current support on adjacent pixels.
                var agree=0,other=0
                for j in [i-1,i+1,i-256,i+256] {
                    let d=z[j],c=q?[j] ?? 2
                    if c>0 && c<=2 && d>0.16 && d<3.8 {
                        if abs(d-old)<0.022 {agree+=1} else {other+=1}
                    }
                }
                if agree>=2 && other==0 {
                    next.z[i]=old;next.q[i]=1;ages[i]+=1
                }
            }
        }
        filtered=next
        return next
    }

    mutating func hand(_ current:[Float]?)->[Float]? {
        guard var next=current else {priorHand=nil;return nil}
        if continuity,let prev=priorHand,prev.count==next.count {
            for i in next.indices where next[i]>0.15 && prev[i]>0.15 {
                next[i]=adapt(prev[i],next[i])
            }
        }
        priorHand=next
        return next
    }
}
