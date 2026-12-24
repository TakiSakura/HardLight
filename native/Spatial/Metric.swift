import Foundation
import simd

typealias XYZ=SIMD3<Float>

// The camera and depth buffers are raw. Hand landmarks, overlay and local
// camera frame all use mirrored X. ARKit sceneDepth is optical Z in metres.
struct MetricK {
    let fx,fy:Float
    let principal:V
    init?(_ raw:SIMD4<Float>) {
        guard (300...5000).contains(raw.x),(300...5000).contains(raw.y),
              (0...1920).contains(raw.z),(0...1440).contains(raw.w) else{return nil}
        fx=raw.x;fy=raw.y;principal=V(1920-raw.z,raw.w)
    }
    func unproject(_ p:V,_ z:Float)->XYZ {
        let a=(p-principal)/V(fx,fy)
        return XYZ(a.x*z,a.y*z,z)
    }
    func project(_ p:XYZ)->V {principal+V(fx,fy)*V(p.x,p.y)/p.z}
}

private struct FollowPalm {
    var pose:PalmFit?
    var time:Double = -10
    var rejected:XYZ?
    mutating func step(_ fit:PalmFit?,_ t:Double)->Bool {
        let dt=t-time
        if dt>0.22 {pose=nil;rejected=nil}
        guard let x=fit,x.quality>0.12 else{return false}
        guard let old=pose else{pose=x;time=t;return true}
        // Ignore a solitary jump to the background. Require two consistent
        // positions to reacquire after a sudden large displacement.
        let dist=distance(x.center,old.center)
        if dist>0.075+Float(dt)*2.4 {
            if let candidate=rejected,distance(candidate,x.center)<0.075 {
                pose=x;time=t;rejected=nil;return true
            }
            rejected=x.center
            return false
        }
        rejected=nil;time=t
        let delta=Float(max(0.001,min(dt,0.09)))
        let rate:Float=31+60*smooth(dist/0.034)
        let center=old.center+(x.center-old.center)*(1-exp(-rate*delta))
        // A pitch about the knuckle axis leaves across unchanged.
        let rotation=max(1-dot(old.normal,x.normal),1-dot(old.up,x.up))
        let r=(15+39*smooth(rotation/0.075))*(0.65+0.35*x.quality)
        let alpha=1-exp(-r*delta)
        let normal=normalize(old.normal+alpha*(x.normal-old.normal))
        let v=old.up+alpha*(x.up-old.up)
        let a=cross(v,normal)
        guard length(a)>0.08 else {pose=x;return true}
        let axis=normalize(a)
        let up=normalize(cross(normal,axis))
        pose=PalmFit(center:center,across:axis.x<0 ? -axis:axis,up:up,normal:normal,quality:x.quality)
        return true
    }
}

struct SpaceBezier {
    let a,b,c,d:XYZ
    init(_ start:XYZ,_ left:XYZ,_ right:XYZ,_ end:XYZ) {
        a=start;b=left;c=right;d=end
    }
    var controls:[XYZ] {[a,b,c,d]}
    func point(_ t:Float)->XYZ {
        let u=1-t
        return a*(u*u*u)+b*(3*u*u*t)+c*(3*u*t*t)+d*(t*t*t)
    }
    func tangent(_ t:Float)->XYZ {
        let u=1-t
        return (b-a)*(3*u*u)+(c-b)*(6*u*t)+(d-c)*(3*t*t)
    }
    var advance:Float {(a.z+d.z)*0.5-point(0.5).z}
    init?(_ l:PalmFit,_ r:PalmFit,_ k:MetricK,_ gain:Float,_ enhanced:Bool=false,_ leftBack:Float=0,_ rightBack:Float=0,
          _ leftSide:Float=0,_ rightSide:Float=0,_ seatL:PalmContact?=nil,_ seatR:PalmContact?=nil,
          cards:Bool=false) {
        let p=l.center,q=r.center
        let span=distance(p,q)
        let chord=k.project(q)-k.project(p)
        guard span>0.045,length(chord)>65,chord.x>0,
              min(p.z,q.z)>0.16,max(p.z,q.z)<3.4 else{return nil}
        let along=normalize(chord)
        func control(_ h:PalmFit,_ side:Float)->XYZ {
            // Follow the palm's transverse axis in its measured 3D plane.
            // Select the sign that points into the gap after projection.
            let origin=h.center
            var v=h.across
            let px=k.project(origin+0.025*v)-k.project(origin)
            if dot(px,along)*side<0 {v = -v}
            if enhanced {
                // A hand pointing squarely at the lens is neutral at any
                // image location. Compensate for the local viewing ray.
                let turn=asin(max(-1,min(1,-dot(v,normalize(origin)))))
                let projected=k.project(origin+0.025*v)-k.project(origin)
                let screen=length(projected)>0.01 ? normalize(projected):along*side
                let roll=dot(screen,V(along.y,-along.x))
                let open=max(0,roll-0.08)
                let positive=max(max(0,turn-0.04)*1.85,open*1.40)
                let response=positive+min(0,turn+0.12)*0.65
                let angle=max(-0.68,min(1.27,gain*response))
                v=XYZ(screen.x*cos(angle),screen.y*cos(angle),-sin(angle))
                if cards {
                    // Near a perpendicular wrist the sign of the projected
                    // cross-palm axis is ambiguous. Ease through the chord
                    // so sub-degree noise cannot reverse the entire handle.
                    let alignment=abs(dot(px,along))/max(length(px),0.012*k.fx/origin.z)
                    let weight=smooth((alignment-0.055)/0.32)
                    v=normalize(XYZ(along*side,0)*(1-weight)+v*weight)
                }
            }
            let reach=enhanced ? span*min(0.64,0.31+0.25*gain):min(0.49*gain*span,0.66*span)
            var handle=min(reach,0.64*origin.z)
            let hidden=side>0 ? leftBack:rightBack
            if hidden>0 {
                // A hidden emitter must launch on the *far* side. Its
                // derivative follows the estimated palmar normal. Shorten
                // the handle so the rest of the curve can rejoin the gap.
                let n=dot(h.normal,h.center)>0 ? h.normal : -h.normal
                let blend=smooth(hidden)
                let turn=v*(1-blend)+n*blend
                v=length(turn)>0.10 ? normalize(turn):n
                let stub=min(0.17,span*0.30)*min(1,gain)
                handle+=(stub-handle)*blend
            }
            // When the palm is edge-on its transverse axis points down
            // the viewing ray. Launch from the palm along its signed normal.
            let edgeWeight=side>0 ? leftSide:rightSide
            if edgeWeight>0,let seat=(side>0 ? seatL:seatR) {
                let target=min(0.4*span,0.52*origin.z)*min(1,gain)
                let arm=v*handle*(1-edgeWeight)+seat.normal*(target*edgeWeight)
                handle=length(arm)
                v=handle>0.0001 ? arm/handle:seat.normal
            }
            // Keep the control polygon away from the lens and constrain
            // excessive overhang without bending the measured end tangents.
            if v.z<0 {handle=min(handle,(origin.z-0.135)/(-v.z))}
            // Analytic perspective limit rather than discrete 20% steps.
            let ray=k.project(origin)-k.principal
            let direction=V(k.fx*v.x,k.fy*v.y)-ray*v.z
            let bound=0.60*length(chord)
            let divisor=dot(direction,along)*side-bound*v.z
            if divisor>0 {handle=min(handle,bound*origin.z/divisor)}
            return origin+v*max(0,handle)
        }
        a=p;d=q;b=control(l,1);c=control(r,-1)
    }

    // Uniform sampling in metres, with smooth insertion of new flakes by
    // the original Stack rig. Interpolate the full frame by arc fraction.
    func render(_ art:inout SnowArt,_ k:MetricK,_ blend:PalmBlend,_ turns:inout CardTurns)->Bool {
        guard art.ice.count>2,let first=art.ice.first,let last=art.ice.last,
              first.isPlate,last.isPlate else{return false}
        let base=last.center-first.center
        let span2=dot(base,base)
        guard span2>1 else{return false}
        var table=[Float](repeating:0,count:49)
        var prior=a
        for i in 1...48 {
            let s=point(Float(i)/48)
            table[i]=table[i-1]+distance(s,prior);prior=s
        }
        // Continuous virtual pitch follows the actual StackRig spacing;
        // it does not jump when the count crosses an integer.
        let pitch=table[48]*Float(185*0.61*0.74)/sqrt(span2)
        let zRef=max(0.25,first.isCard ? (blend.left.point.z+blend.right.point.z)*0.5:(a.z+d.z)/2)
        let planes=first.isCard ? CardPlanes(blend.left,blend.right):nil
        for i in art.ice.indices where art.ice[i].isPlate {
            let fraction=clip(dot(art.ice[i].center-first.center,base)/span2)
            let target=fraction*table[48]
            var j=1
            while j<48 && table[j]<target {j+=1}
            let part=(target-table[j-1])/max(0.000001,table[j]-table[j-1])
            let t=clip((Float(j-1)+part)/48)
            let p=point(t)
            var contact=blend.pose(fraction,p,pitch)
            if let planes {
                contact=turns.orient(contact,Int(art.ice[i].handoff.y),planes,fraction)
                // Preserve wrist roll at the two floating endpoints.
                let r=blend.left.radius+(blend.right.radius-blend.left.radius)*fraction
                PalmContact(point:p,normal:contact.normal,up:contact.up,
                            radius:min(p.z*0.19,r)).place(&art.ice[i],k,zRef)
            } else {contact.place(&art.ice[i],k,zRef)}
        }
        return true
    }
}

// Filter the two camera-space anchors separately from the two handles.
// A steady hand needs more damping than a deliberate sweep. A median on
// relative handles rejects a one-frame normal reversal without delaying XY.
private struct FilterPoint {
    var value:XYZ?
    var trend=XYZ.zero,previous=XYZ.zero
    mutating func run(_ x:XYZ,_ dt:Float,_ handle:Bool)->XYZ {
        guard let old=value else {value=x;previous=x;return x}
        // Dampen uncorrelated changes more strongly than sustained motion.
        // Work with signed velocity: rapid reversals cancel instead of
        // making a noisy depth estimate look like a fast hand.
        var delta=(x-previous)/dt
        delta*=min(1,1.8/max(0.0001,length(delta)))
        previous=x
        trend+=(delta-trend)*(1-exp(-dt*13))
        let diff=x-old
        let m=length(diff)
        let speed=max(0,dot(trend,diff)/max(0.001,m))
        let follow=smooth((speed-0.09)/0.52)
        let rate:Float=handle ? 8+14*follow:17+39*follow
        let cap:Float=handle ? 1.06:2.45
        let alpha=min(1-exp(-rate*dt),cap*dt/max(0.00001,m))
        var step=alpha*diff
        // Preserve fast screen-plane motion while softening Z excursions.
        if !handle {step.z*=(0.60+0.40*follow)}
        let y=old+step
        value=y;return y
    }
}

private struct ControlFilter {
    var point=FilterPoint()
    var p:XYZ?,q:XYZ?
    mutating func run(_ x:XYZ,_ dt:Float)->XYZ {
        var target=x
        if let p,let q {
            target=simd_min(simd_max(x,p),simd_max(q,simd_min(x,p)))
        }
        q=p;p=x
        return point.run(target,dt,true)
    }
}

private struct CurveFilter {
    var a=FilterPoint(),d=FilterPoint(),b=ControlFilter(),c=ControlFilter()
    var time:Double = -10
    mutating func update(_ x:SpaceBezier,_ t:Double)->SpaceBezier {
        if t-time>0.38 {self=CurveFilter()}
        let dt=Float(max(0.002,min(0.035,t-time)))
        let start=a.run(x.a,dt,false),end=d.run(x.d,dt,false)
        var l=b.run(x.b-x.a,dt)
        var r=c.run(x.c-x.d,dt)
        l.z=max(l.z,0.135-start.z)
        r.z=max(r.z,0.135-end.z)
        return SpaceBezier(start,start+l,end+r,end)
    }
}

// Never feed extrapolation into the next measurement. Limit travel and
// make velocity decay towards zero during short occlusions.
private struct HandTrack {
    var surface=FollowPalm(),whole=WholeHand(),origin=PalmOrigin()
    var last:PalmFit?,time:Double = -10
    var velocity=XYZ.zero
    var fresh=false,assisted=false,predicted=false
    var usedBack=false,usedEdge=false
    var pendingDepth:Float?,agree=0
    private mutating func plausible(_ z:Float,_ old:PalmFit,_ dt:Double)->Bool {
        let expected=old.center.z+velocity.z*Float(min(dt,0.040))
        let gate:Float=0.037+min(0.045,Float(dt)*0.62)
        if abs(z-expected)<gate {pendingDepth=nil;agree=0;return true}
        if let pendingDepth,abs(z-pendingDepth)<0.035 {agree+=1}
        else {agree=1}
        pendingDepth=z
        let ok=agree >= (abs(z-expected)>0.16 ? 5:3)
        if ok {pendingDepth=nil;agree=0}
        return ok
    }
    mutating func read(_ h:Hand?,_ k:MetricK,_ z:UnsafePointer<Float>,_ q:UnsafePointer<UInt8>?,_ side:Float,_ t:Double)->PalmFit? {
        fresh=false;assisted=false;predicted=false;usedBack=false;usedEdge=false
        let elapsed=t-time
        if elapsed>0.38 {last=nil;velocity = .zero;whole=WholeHand();surface=FollowPalm();origin=PalmOrigin();pendingDepth=nil;agree=0}
        if let h {
            let full=whole.read(h,k,z,q,side)
            usedBack=whole.resolved && whole.reversed;usedEdge=whole.edge
            var plane=fitPalm(h,k,z,q)
            var backup=full
            if let old=last,elapsed<0.32 {
                // If a narrow palm patch landed on scenery, prefer the
                // hand-wide foreground cluster only when it agrees in time.
                if let a=plane,let b=backup,abs(a.center.z-b.center.z)>0.058,
                   abs(b.center.z-old.center.z)+0.030<abs(a.center.z-old.center.z) {plane=nil}
                if let sample=plane ?? backup,!plausible(sample.center.z,old,elapsed) {
                    plane=nil;backup=nil
                }
            }
            fresh=surface.step(plane,t)
            var value=fresh ? surface.pose:backup
            if fresh,let p=value,let old=last,elapsed<0.12,usedEdge {
                // Near edge-on, favour the previous broadside orientation.
                let v=dot(p.across,old.across)<0 ? -p.across:p.across
                let across=normalize(old.across*0.77+v*0.23)
                value=PalmFit(center:p.center,across:across,up:p.up,normal:p.normal,quality:p.quality)
            }
            if !fresh,let raw=backup,let old=last,elapsed<0.25 {
                if abs(raw.center.z-old.center.z)>0.09+Float(elapsed)*0.75 {
                    value=nil
                } else {
                    let dir=dot(old.across,raw.across)<0 ? -raw.across:raw.across
                    let axis=normalize(old.across*0.78+dir*0.22)
                    value=PalmFit(center:raw.center,across:axis,up:raw.up,normal:raw.normal,quality:raw.quality)
                }
            }
            if let p=value {
                if let old=last,elapsed>0.001,elapsed<0.07 {
                    var v=(p.center-old.center)/Float(elapsed)
                    v*=min(1,1.25/max(0.001,length(v)))
                    velocity=velocity*0.65+v*0.35
                } else {velocity = .zero}
                time=t;last=p;assisted = !fresh
                return p
            }
        }
        guard let last,elapsed<0.235 else{return nil}
        let tau:Float=0.060
        var p=last.center+velocity*(tau*(1-exp(-Float(min(0.13,elapsed))/tau)))
        if let h,distance(k.project(p),h.palm)<h.width*0.85 {
            p=k.unproject(h.palm,p.z)
        }
        predicted=true;usedBack=whole.resolved && whole.reversed;usedEdge=whole.edge
        return PalmFit(center:p,across:last.across,up:last.up,normal:last.normal,quality:0)
    }
}

struct SpatialTracker {
    private var left=HandTrack(),right=HandTrack()
    private var filter=CurveFilter()
    private var k:MetricK?
    var path:SpaceBezier?
    var fresh=0,rendered=false,enhanced=true,assisted=false,predicted=false
    var reversed=false,edge=false
    var backL=false,backR=false
    var zRef:Float=0
    private var edgeL=EdgePalm(),edgeR=EdgePalm()
    var leftSide:Float=0,rightSide:Float=0
    var rimRead=false
    var gapCount=0
    private var history=BlendHistory()
    private var turns=CardTurns()
    private var cardTime:Double=0
    private var guide=DisplayGuide()
    var cardSpan:Float? {guide.cardSpan}
    var rapid=true
    var flakeScale:Float=1.25
    private var motionL=PalmMotion(),motionR=PalmMotion()
    var liveEnds:(V,V)? {
        guard let path,let k else{return nil}
        return (k.project(path.a),k.project(path.d))
    }
    private var blend:PalmBlend?
    private var leftFilter=ContactFilter(),rightFilter=ContactFilter()
    var seatL:PalmContact?,seatR:PalmContact?
    var coverL:(Hand,PalmFit)?,coverR:(Hand,PalmFit)?
    mutating func update(_ hands:[Hand],_ pair:DuoPair?,_ camera:MetricK?,_ z:UnsafePointer<Float>,_ q:UnsafePointer<UInt8>?,_ t:Double,_ gain:Float,cards:Bool=false){
        path=nil;rendered=false;fresh=0;assisted=false;predicted=false;reversed=false;edge=false;k=camera
        blend=nil;seatL=nil;seatR=nil
        backL=false;backR=false;coverL=nil;coverR=nil
        leftSide=0;rightSide=0;rimRead=false
        gapCount=0
        guard let camera else{return}
        var l=pair?.left,r=pair?.right
        if hands.count==1,let hand=hands.first,let a=left.last,let d=right.last {
            let u=distance(camera.project(a.center),hand.palm)
            let v=distance(camera.project(d.center),hand.palm)
            if min(u,v)<max(130,1.65*hand.width) {
                if u+0.15*hand.width<v {l=hand}
                else if v+0.15*hand.width<u {r=hand}
            }
        }
        let u=left.read(l,camera,z,q,1,t)
        let v=right.read(r,camera,z,q,-1,t)
        fresh=(left.fresh ? 1:0)+(right.fresh ? 1:0)
        assisted=left.assisted || right.assisted
        predicted=left.predicted || right.predicted
        reversed=left.usedBack || right.usedBack
        edge=left.usedEdge || right.usedEdge
        guard let u,let v else{return}
        backL=left.usedBack;backR=right.usedBack
        let a=left.origin.estimate(u,l,camera,t,backL,left.usedEdge,left.predicted)
        let b=right.origin.estimate(v,r,camera,t,backR,right.usedEdge,right.predicted)
        var la=leftFilter.update(u,a,l,camera,t,backL,left.usedEdge,left.assisted,left.predicted,cards:cards)
        var rb=rightFilter.update(v,b,r,camera,t,backR,right.usedEdge,right.assisted,right.predicted,cards:cards)
        let gap=camera.project(v.center)-camera.project(u.center)
        la=edgeL.correct(la,u,l,camera,z,q,1,left.origin.thickness,t,left.predicted,
                         gap:gap,direct:left.fresh,back:backL)
        rb=edgeR.correct(rb,v,r,camera,z,q,-1,right.origin.thickness,t,right.predicted,
                         gap:-gap,direct:right.fresh,back:backR)
        leftSide=edgeL.strength;rightSide=edgeR.strength
        rimRead=(leftSide>0.5 && edgeL.rimSupported) || (rightSide>0.5 && edgeR.rimSupported)
        guard let raw=SpaceBezier(a,b,camera,gain,enhanced,left.origin.weight,right.origin.weight,
                                  leftSide,rightSide,la,rb,cards:cards) else{return}
        let output=cards ? raw:filter.update(raw,t)
        let weakL=left.predicted || ((left.assisted || left.usedEdge) && leftSide<0.6)
        let weakR=right.predicted || ((right.assisted || right.usedEdge) && rightSide<0.6)
        let ml=rapid ? motionL.read(l,la,leftFilter.pixel,leftSide,camera,t,left.predicted,cards:cards):nil
        let mr=rapid ? motionR.read(r,rb,rightFilter.pixel,rightSide,camera,t,right.predicted,cards:cards):nil
        let (fa,fb,shown)=guide.update(la,rb,output,t,weakL,weakR,ml,mr,cards:cards)
        seatL=fa;seatR=fb;path=shown
        // Cards finalize the contacts after any tracking-gap transition.
        if !cards {blend=history.make(fa,fb,t)}
        if l != nil && !left.predicted && edgeL.inwardWeight>0.75 {gapCount+=1}
        if r != nil && !right.predicted && edgeR.inwardWeight>0.75 {gapCount+=1}
        let p=shown.a,q=shown.d
        let chord=camera.project(q)-camera.project(p)
        if length(chord)>5 {
            // Smooth handles can preserve a stale dorsal launch even if
            // the new seat is correct. Limit only the gap component in
            // the actual projected view, retaining roll and bending.
            func steer(_ origin:XYZ,_ control:XYZ,_ toward:V,_ amount:Float)->XYZ {
                guard amount>0 else{return control}
                let offset=camera.project(control)-camera.project(origin)
                let forward=dot(offset,toward)
                let minimum=min(length(chord)*0.16,0.18*camera.fx)
                let delta=max(0,minimum-forward)*smooth((amount-0.22)/0.52)
                return camera.unproject(camera.project(control)+delta*toward,control.z)
            }
            let dir=normalize(chord)
            let b=steer(p,shown.b,dir,edgeL.inwardWeight)
            let c=steer(q,shown.c,-dir,edgeR.inwardWeight)
            path=SpaceBezier(p,b,c,q)
        }
        if let l,backL || left.usedEdge || left.origin.weight>0.20 || leftSide>0.40 {coverL=(l,u)}
        if let r,backR || right.usedEdge || right.origin.weight>0.20 || rightSide>0.40 {coverR=(r,v)}
    }

    mutating func placeCards(_ layout:CardLayout,_ k:MetricK,_ gain:Float,_ t:Double) {
        seatL=layout.left;seatR=layout.right
        cardTime=t
        blend=history.make(layout.left,layout.right,t,cards:true)
        path=layout.path.cardPath(k,gain,heldSpan:layout.span)
    }

    mutating func draw(_ art:inout SnowArt) {
        let cards=art.ice.first?.isCard==true
        guard let path,let k,let blend else{return}
        if cards {turns.begin(cardTime,art.ice.count)}
        guard path.render(&art,k,blend,&turns) else{return}
        rendered=true
        zRef=max(0.25,cards ? (blend.left.point.z+blend.right.point.z)*0.5:(path.a.z+path.d.z)*0.5)
        // Apply the final crystal scale to both its image footprint and
        // the optical radius used by Metal's perspective calculation.
        for i in art.ice.indices where art.ice[i].isPlate {
            art.ice[i].pose.z*=flakeScale
            art.ice[i].surface.z*=flakeScale
        }
    }
}
