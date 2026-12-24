import CoreVideo
import simd
import Foundation

// A small patch is sufficient for local flow. No prior camera buffer is retained.
private struct Pixels {
    let bytes:UnsafePointer<UInt8>
    let width,height,stride:Int
    init(_ frame:CVPixelBuffer) {
        bytes=UnsafePointer(CVPixelBufferGetBaseAddress(frame)!.assumingMemoryBound(to:UInt8.self))
        width=CVPixelBufferGetWidth(frame);height=CVPixelBufferGetHeight(frame)
        stride=CVPixelBufferGetBytesPerRow(frame)
    }
    @inline(__always) func luma(_ x:Int,_ y:Int)->Float {
        let i=y*stride+(width-1-x)*4
        return (Float(bytes[i])+2*Float(bytes[i+1])+Float(bytes[i+2]))*0.25
    }
    func fits(_ p:V,_ margin:Int)->Bool {
        p.x>=Float(margin) && p.y>=Float(margin) &&
        p.x<Float(width-margin-1) && p.y<Float(height-margin-1)
    }
}

private struct Patch {
    let position:V
    let step:Int
    var samples=[Float]()
    let contrast:Float
    init?(_ image:Pixels,_ p:V,_ width:Float) {
        step=max(1,min(6,Int((width*0.036).rounded())))
        position=p
        guard image.fits(p,3*step+1) else {return nil}
        let x=Int(p.x.rounded()),y=Int(p.y.rounded())
        var lo:Float=255,hi:Float=0
        samples.reserveCapacity(49)
        for j in -3...3 {for i in -3...3 {
            let v=image.luma(x+i*step,y+j*step)
            lo=min(lo,v);hi=max(hi,v);samples.append(v)
        }}
        contrast=hi-lo
    }
    func follow(_ image:Pixels,_ prediction:V,_ width:Float)->(V,Float)? {
        guard contrast>16 else {return nil}
        let search=max(2,min(10,Int(width*0.055)))
        let ref=V(position.x.rounded(),position.y.rounded())
        var best=ref,score=Float.infinity
        func visit(_ center:V,_ spacing:Int,_ radius:Int) {
            for y in -radius...radius {for x in -radius...radius {
                let q=center+V(Float(x*spacing),Float(y*spacing))
                guard image.fits(q,step*3) else {continue}
                let ix=Int(q.x),iy=Int(q.y)
                var error:Float=0,k=0
                for j in -3...3 {for i in -3...3 {
                    error+=min(55,abs(samples[k]-image.luma(ix+i*step,iy+j*step)))
                    k+=1
                }}
                let value=error/49+min(0.44,1.8*distance(q,prediction)/width)
                if value<score {score=value;best=q}
            }}
        }
        let center=V(prediction.x.rounded(),prediction.y.rounded())
        // Test small translations even when one landmark jumps between two
        // solutions. A near-exact match must win over the motion prior.
        visit(ref,1,3)
        if score<0.5 {return (position+(best-ref),1)}
        visit(center,search,2)
        if distance(center,ref)>Float(search) {visit(ref,search,1)}
        if search>3 {visit(best,search/2,1)}
        visit(best,1,2)
        let confidence=clip((0.29-score/max(40,contrast))*5)*clip((contrast-16)/35)
        return confidence>0 ? (position+(best-ref),confidence):nil
    }
}

// A reliable pair is the only source of Draw recovery. Never feed a
// recovered point back into tracking, pinch recognition or the next patch.
struct DrawContacts {
    private let time:Double
    private let hands:[Hand]
    private var patches=[Patch?]()
    private var velocity=[V](repeating:.zero,count:2)

    init(_ tips:[Hand],_ t:Double,_ frame:CVPixelBuffer?,_ previous:DrawContacts?) {
        time=t;hands=tips
        if let prev=previous,t>prev.time,t-prev.time<0.08 {
            for i in 0..<2 {
                velocity[i]=(tips[i].pinch-prev.hands[i].pinch)/Float(t-prev.time)
            }
        }
        if let frame,CVPixelBufferLockBaseAddress(frame,.readOnly)==kCVReturnSuccess {
            defer {CVPixelBufferUnlockBaseAddress(frame,.readOnly)}
            let image=Pixels(frame)
            patches=tips.map{Patch(image,$0.pinch,$0.width)}
        }
    }

    func bridge(_ tips:[Hand],_ t:Double,_ frame:CVPixelBuffer?)->(V,V)? {
        let age=t-time
        guard age>0,age<=0.080,!tips.isEmpty else {return nil}
        if tips.count==2 {
            // When one pinch score flickers, trust coherent tip motion.
            // Bound any isolated finger excursion relative to its palm.
            func contact(_ i:Int)->V? {
                let h=tips[i],old=hands[i],motion=h.palm-old.palm
                guard length(motion)<old.width*0.95 else {return nil}
                let expected=old.pinch+motion
                let residual=h.pinch-expected
                return expected+residual*min(1,old.width*0.21/max(0.01,length(residual)))
            }
            guard let a=contact(0),let b=contact(1) else {return nil}
            return (a,b)
        }
        let h=tips[0]
        let d0=distance(h.palm,hands[0].palm),d1=distance(h.palm,hands[1].palm)
        guard h.gap<=0.76,min(d0,d1)<h.width*0.85,abs(d0-d1)>h.width*0.24 else {return nil}
        let missing=d0<d1 ? 1:0
        let old=hands[missing]
        var point=old.pinch
        // Velocity centers the search only. Without a confident image
        // match, hold the missing end while the visible end keeps moving.
        if patches.count==2,let patch=patches[missing],let frame,
           CVPixelBufferLockBaseAddress(frame,.readOnly)==kCVReturnSuccess {
            defer {CVPixelBufferUnlockBaseAddress(frame,.readOnly)}
            let shift=velocity[missing]*Float(age)
            let target=point+shift*min(1,0.50*old.width/max(0.01,length(shift)))
            let image=Pixels(frame)
            if let (match,score)=patch.follow(image,target,old.width),
               score>0.62,distance(match,target)<old.width*0.19,
               let current=Patch(image,match,old.width),
               current.contrast>max(16,patch.contrast*0.4) {point=match}
        }
        return missing==0 ? (point,h.pinch):(h.pinch,point)
    }
}

// Visual contact points are independent from the gesture state machine.
// During motion carry the previous contact with measured local image flow.
// In low texture use knuckle displacement and the current landmark instead.
struct ContactTrack {
    private var patches=[Int:Patch]()
    private var previous:Hand?
    private var visual:Hand?
    private var rejected=Set<Int>()
    mutating func refine(_ hand:Hand,frame:CVPixelBuffer?,dt:Float)->Hand {
        var out=hand
        let width=hand.width
        let image=frame.map(Pixels.init)
        let continuous=previous.map{dt>0 && dt<0.085 && distance($0.palm,hand.palm)<width*1.25} ?? false
        if !continuous {rejected.removeAll();patches.removeAll()}
        if continuous, let prev=previous,let old=visual {
            let baseline=hand.filtered(old,dt:dt)
            let palmMotion=hand.palm-prev.palm
            let palmSpeed=length(palmMotion)/width/dt
            for i in hand.p.indices {
                let raw=hand.p[i],delta=raw-prev.p[i]
                let local=length(delta)/width
                let speed=max(palmSpeed,local/dt)
                let moving=clip((speed-0.55)/3.2)
                let alpha=1-exp(-(13+145*moving)*dt)
                let depthWeight=1-exp(-(19+44*moving)*dt)
                out.z[i]=old.z[i]+(hand.z[i]-old.z[i])*depthWeight
                out.p[i]=mix(old.p[i],raw,alpha)
                guard i>0,i%4==0 else {continue}
                let joint=hand.p[i-1]-prev.p[i-1]
                let expected=old.p[i]+mix(palmMotion,joint,0.75)
                let isolated=distance(delta,joint)>width*0.26 && length(joint)<width*0.14
                let spike=isolated && !rejected.contains(i)
                if spike {rejected.insert(i)} else {rejected.remove(i)}
                let prediction=spike ? expected:mix(expected,raw,0.62)
                if let image,let (flow,confidence)=patches[i]?.follow(image,prediction,width),
                   (distance(flow,expected)<width*0.28 || (confidence>0.96 && distance(flow,old.p[i])<width*0.16)) {
                    let residual=distance(flow,raw)/width
                    // A sharp background patch can remain stationary as the hand
                    // moves away. Trust a coherent tip and knuckle in that case.
                    let coherent=distance(delta,joint)<width*0.065 && length(joint)>width*0.035
                    let drift=clip((residual-0.14)/0.16)
                    let mismatch=clip((residual-0.055)/0.17)*(1-confidence)
                    let gain=9+78*max(mismatch,coherent ? drift:0)
                    let correct=1-exp(-gain*dt)
                    let fused=mix(flow,raw,spike ? 0.035:correct)
                    out.p[i]=mix(spike ? expected:baseline.p[i],fused,confidence)
                } else if spike {
                    out.p[i]=mix(expected,raw,0.06)
                } else if local>0.05 && dot(delta,joint)>0 && distance(delta,joint)<width*0.08 {
                    out.p[i]=mix(out.p[i],raw,0.72)
                } else {
                    out.p[i]=baseline.p[i]
                }
            }
        }
        if let image {
            for i in [4,8,12,16,20] {patches[i]=Patch(image,out.p[i],width)}
        } else {patches.removeAll()}
        previous=hand;visual=out
        return out
    }
}

// A small mirrored color patch can bridge a motion-blurred palm after
// chain lock. It never supplies finger poses or confirms a gesture.
private struct PalmPatch {
    let step:Int
    let samples:[SIMD3<Float>]
    let tone:SIMD3<Float>
    static func color(_ image:Pixels,_ x:Int,_ y:Int)->SIMD3<Float> {
        let i=y*image.stride+(image.width-1-x)*4
        let b=Float(image.bytes[i]),g=Float(image.bytes[i+1]),r=Float(image.bytes[i+2])
        return SIMD3((r+2*g+b)*0.125,r-g,g-b)
    }
    init?(_ image:Pixels,_ center:V,_ size:Float,previous:PalmPatch?) {
        step=max(2,Int(size/8))
        guard image.fits(center,3*step+2) else {return nil}
        var colors=[SIMD3<Float>]()
        for j in -3...3 {for i in -3...3 {
            colors.append(Self.color(image,Int(center.x)+i*step,Int(center.y)+j*step))
        }}
        samples=colors
        // Learn the local color in this lighting. A median limits contamination
        // by background pixels when the hand is nearly edge-on.
        var median=SIMD3<Float>.zero
        for c in 0..<3 {median[c]=colors.map{$0[c]}.sorted()[24]}
        if let previous {
            let delta=median-previous.tone
            tone=previous.tone+delta*min(0.20,3/max(1,length(delta)))
        } else {tone=median}
    }
    func match(_ image:Pixels,_ predicted:V,_ range:Float)->V? {
        var best=predicted,score=Float.infinity,worst:Float=0
        func visit(_ pivot:V,_ stride:Int,_ nx:Int,_ ny:Int) {
            for j in -ny...ny {for i in -nx...nx {
                let p=pivot+V(Float(i*stride),Float(j*stride))
                guard image.fits(p,3*step+2) else {continue}
                var error:Float=0,k=0
                for y in -3...3 {for x in -3...3 {
                    let color=Self.color(image,Int(p.x)+x*step,Int(p.y)+y*step)
                    let d=abs(color-samples[k]),c=abs(color-tone)
                    let texture=min(50,d.x+d.y+d.z)
                    let chroma=min(50,0.4*c.x+c.y+c.z)
                    error+=0.32*texture+0.68*chroma
                    k+=1
                }}
                worst=max(worst,error/49)
                let cost=error/49+distance(p,predicted)*0.40/Float(step)
                if cost<score {score=cost;best=p}
            }}
        }
        let n=min(26,max(4,Int(range/Float(step))))
        visit(predicted,step,n,max(5,n))
        visit(best,max(1,step/3),2,2)
        // Reject a uniform search window even if its color matches.
        return score<35 && worst>score+4 ? best:nil
    }
}

struct SnowPalm {
    private var wrist=V.zero,velocity=V.zero
    private var pending:V?,other:V?
    private var patch:PalmPatch?
    private var lastUpdate:Double=0
    private(set) var position=V.zero
    private(set) var moving=false
    private(set) var bridging=false
    mutating func catchHand(_ h:Hand,_ t:Double) {
        position=h.palm;wrist=h.wrist;lastUpdate=t
    }
    // Palm center is more stable than the wrist as the hand turns edge-on.
    // Use speed to predict the next search region, never to move a stationary chain.
    mutating func follow(_ hands:[Hand],_ t:Double,gap:Double,unit:Float,
                         frame:CVPixelBuffer?,locked:Bool)->Hand? {
        bridging=false
        let dt=Float(max(0.001,t-lastUpdate))
        let predicted=position+velocity*min(dt,0.060)
        func score(_ h:Hand)->Float {
            distance(h.palm,predicted)+0.23*distance(h.wrist,wrist)+0.25*abs(h.width-unit)
        }
        // A second hand left in view must not become the new controller
        // simply because the sweeping hand went missing for two frames.
        let candidates=hands.filter { h in
            guard let other,gap<0.5 else {return true}
            return distance(h.wrist,other)>0.85*unit || distance(h.palm,predicted)<0.8*unit
        }
        let candidate=candidates.min{score($0)<score($1)}
        let gate=unit*min(3.5,1.60+12*dt)
        func update(_ p:V) {
            let delta=p-position
            let v=delta/max(0.012,dt)
            let clipped=v*min(1,unit*38/max(1,length(v)))
            velocity=dt>0.12 ? .zero:mix(velocity,clipped,0.64)
            moving=abs(velocity.x)>unit*4
            position=p;lastUpdate=t
        }
        let image=locked ? frame.flatMap{CVPixelBufferLockBaseAddress($0,.readOnly)==kCVReturnSuccess ? $0:nil}:nil
        defer {if let image {CVPixelBufferUnlockBaseAddress(image,.readOnly)}}
        if let h=candidate {
            let nearby=distance(h.palm,predicted)<gate || distance(h.palm,position)<unit*1.35
            let confirmed=pending.map{distance(h.palm,$0)<unit*1.55} ?? false
            if nearby || (gap>0.055 && confirmed && h.closed<=2) {
                pending=nil
                other=hands.first{distance($0.wrist,h.wrist)>unit}?.wrist
                update(h.palm)
                wrist=h.wrist
                patch=image.flatMap{PalmPatch(Pixels($0),h.palm,max(unit*0.72,h.width),previous:patch)}
                return h
            }
        }
        pending=candidate?.palm
        if let image,let patch,gap<=0.32,dt<0.135,
           let match=patch.match(Pixels(image),predicted,unit*(0.88+dt*37)),
           distance(position,match)<unit*(1.1+dt*46) {
            wrist+=match-position
            update(match)
            bridging=true
        }
        return nil
    }
}

// Two independent, short-lived motion tracks. These only supply coordinates
// for rendering. A bridge cannot catch, arm, or shatter the chain.
struct DuoPalms {
    private struct Track {
        var wrist=V.zero,point=V.zero,velocity=V.zero
        private var sample=V.zero,correction=V.zero
        private var recovery:Float=1,window:Float=1
        private var patch:PalmPatch?
        private var seen:Double?,stamp:Double?
        private var width:Float=1
        private var missing=false

        func cost(_ hand:Hand)->Float {
            (distance(wrist,hand.wrist)+distance(point,hand.palm))/max(width,hand.width)
        }

        mutating func step(_ hand:Hand?,_ t:Double,_ image:Pixels?) {
            let dt=Float(min(0.08,max(0.001,t-(stamp ?? t))))
            let age=Float(t-(seen ?? t))
            stamp=t
            if let h=hand {
                let target=h.palm
                width=h.width
                if seen != nil && age>0 && age<0.16 {
                    let measured=(target-sample)/age
                    let limited=measured*min(1,40*width/max(1,length(measured)))
                    velocity=mix(velocity,limited,1-exp(-dt*72))
                } else {velocity = .zero}
                if missing {
                    // Ease the error only. A fresh hand movement still
                    // reaches the renderer immediately during recovery.
                    let residual=point+velocity*min(dt,0.022)-target
                    let error=length(residual)/max(width,1)
                    correction=residual*smooth((error-0.08)/0.40)
                    // Blend large discrepancies over several frames. The
                    // lost interval itself must not advance the blend.
                    window=min(0.158,0.038+0.017*error)
                    recovery=min(dt,1/60)/window
                } else if recovery<1 {
                    recovery+=dt/window
                }
                point=target+correction*(1-smooth(recovery))
                seen=t;missing=false;wrist=h.wrist;sample=target
                patch=image.flatMap{PalmPatch($0,target,width,previous:patch)}
                return
            }
            missing=true
            guard seen != nil,age<=0.185 else {velocity = .zero;return}
            // Keep momentum across a few missed frames. Fade to a hold
            // quickly when the local texture cannot corroborate it.
            let coast=1-smooth((age-0.045)/0.075)
            let expected=point+velocity*dt
            var next=point+velocity*(dt*coast)
            if let image,let patch,let match=patch.match(image,expected,0.76*width),
               distance(match,expected)<width*0.61,
               distance(match,sample)<width*min(5.5,0.30+age*43) {
                let step=match-point
                if dot(step,velocity)>=0 || length(velocity)<width*3 {
                    next=mix(expected,match,0.46)
                    velocity=mix(velocity,step/max(dt,0.012),0.30)
                }
            }
            let d=next-sample
            next=sample+d*min(1,width*5.5/max(1,length(d)))
            wrist+=next-point
            point=next
        }
    }

    private var left=Track(),right=Track()
    mutating func sample(_ pair:DuoPair?,single:Hand?,time:Double,frame:CVPixelBuffer?)->(V,V) {
        var l=pair?.left,r=pair?.right
        if let h=single {
            let a=left.cost(h),b=right.cost(h)
            if a<3.5 && a+0.55<b {l=h}
            if b<3.5 && b+0.55<a {r=h}
        }
        let locked=frame.flatMap{CVPixelBufferLockBaseAddress($0,.readOnly)==kCVReturnSuccess ? $0:nil}
        defer {if let locked {CVPixelBufferUnlockBaseAddress(locked,.readOnly)}}
        let image=locked.map(Pixels.init)
        left.step(l,time,image)
        right.step(r,time,image)
        var a=left.point,b=right.point
        // Never let two predicted palms reverse the direction of the arc.
        if b.x<a.x {
            if l != nil {b=a} else if r != nil {a=b}
            else {a=(a+b)*0.5;b=a}
        }
        return (a,b)
    }
}
