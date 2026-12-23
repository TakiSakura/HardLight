import Foundation
import CoreVideo
import simd

enum Mode:String,CaseIterable {case crystal="Crystal",snow="Snowflake"}
enum SnowPhase:Int,CaseIterable {
    case pinch,draw,bloom,sweep,chain,burst
    var title:String {["Pinch","Draw","Bloom","Sweep","Chain","Shatter"][rawValue]}
    var tip:String {[
        "Pinch with both hands close together.",
        "Pull apart to grow the snowflake. Bring the pinches closer to shrink it.",
        "Center an open palm behind the snowflake.",
        "Sweep past either edge to start the chain.",
        "Move out to extend, back to retract. Close your hand into a fist to shatter.",
        "Pinch again with both hands to start over."
    ][rawValue]}
}

// Matched by Ice in Light.metal. A sprite draws a whole sixfold crystal.
struct SnowSprite {
    var pose,style:SIMD4<Float>
    var surface=SIMD4<Float>.zero // direction, baseline slope, link center, length
    var orbit=SIMD4<Float>.zero
    var handoff=SIMD4<Float>.zero // seed basis, bend, rotation. For links: thread blend, axis, 0, side growth
    init(_ center:V,_ r:Float,_ angle:Float,_ growth:Float=1,_ opacity:Float=1,_ tilt:Float=1,_ kind:Float=0) {
        pose=SIMD4(lowHalf:center,highHalf:V(r,angle))
        style=SIMD4(growth,opacity,tilt,kind)
    }
    var center:V {pose.lowHalf}
    var radius:Float {pose.z}
    var screenRadius:Float {
        guard surface.w>0 else {return radius}
        return radius*style.z
    }
}

private func smooth(_ x:Float)->Float {let t=clip(x);return t*t*(3-2*t)}
private func angleOf(_ v:V)->Float {atan2(v.y,v.x)}
struct SnowArt {
    var thread=[Face]()
    var ice=[SnowSprite]()
    static func bloom(_ center:V,_ radius:Float,_ angle:Float,_ growth:Float)->SnowArt {
        SnowArt(ice:[SnowSprite(center,radius,angle,growth)])
    }
    // Freeze the palm scale at pinch entry. Time, frame rate and subsequent
    // wrist rotations cannot advance a stationary draw.
    static let sprout:Float=0.65,fullSpan:Float=4
    // The seed and every link use the same thread lead and crystal fade.
    static func opening(_ fraction:Float)->(growth:Float,fade:Float) {
        let growth=clip((fraction*fullSpan-sprout)/(fullSpan-sprout))
        return (growth,smooth(growth/0.20))
    }
    static func draw(_ p:V,_ q:V,_ unit:Float)->SnowArt {
        let delta=p-q,len=length(delta)
        let span=len/max(1,unit)
        let (growth,fade)=opening(span/fullSpan)
        guard growth>0 else {return SnowArt(thread:[Face(p,q)])}
        var art=SnowArt.bloom((p+q)*0.5,len*0.5,angleOf(delta),growth)
        // Hand off the thread to the axial spoke over the first part of
        // the pull. Reversing through the threshold uses the same weights.
        if fade<1 {
            art.thread=[Face(p,q,nil,1-fade*fade)]
            art.ice[0].style.y=fade
        }
        return art
    }
    func shatter(_ t:Float)->SnowArt {
        guard t>=0,t<1.55,let head=ice.last else {return SnowArt()}
        var out=SnowArt()
        out.ice.reserveCapacity(180)
        var seed:UInt32=98765
        func random()->Float {
            seed=seed &* 1664525 &+ 1013904223
            return Float(seed>>8)/16777216
        }
        // A partly drawn link can have its geometric center beyond the palm.
        // Keep the flash and debris on the visible part of the chain.
        let front=SnowSurface(ice[0])
        let impact=head.style.x<1 ? front.screen(head.surface.z-1+2*head.style.x):head.center
        let radius=max(head.screenRadius,10)
        for (i,flake) in ice.enumerated() {
            let fraction=flake.style.x
            let fragmentRadius=max(flake.screenRadius*fraction,1)
            let center=fraction<1 ? front.screen(flake.surface.z-1+fraction):flake.center
            let delay=Float(ice.count-1-i)*0.018
            let age=t-delay
            let intact=1-smooth(age/0.075)
            if intact>0 {
                var copy=flake;copy.style.y*=intact;out.ice.append(copy)
            }
            // Stable seeds keep paths continuous at any camera frame rate.
            let count=Int(Float(12+102/ice.count)*fraction)
            for j in 0..<count {
                let a=random()*2*Float.pi
                let ray=V(cos(a),sin(a))
                let start=center+ray*fragmentRadius*(0.12+random()*0.76)
                let speed=0.85+random()*4.15
                let size=0.073+0.212*random()*random()
                let spin=random()*8-4,depth=random()*1.1-0.48
                let life=0.7+random()*0.67
                let phase=random()*6.28
                guard age>=0 && age<life else {continue}
                let travel=(1-exp(-5.8*age))*0.68+age*0.32
                let scale=1/max(0.48,1-depth*travel)
                let gravity=V(sin(phase+age*4)*age*0.23,age*age*1.45)
                let p=start+(ray*speed*travel+gravity)*fragmentRadius*scale
                let alpha=smooth(age/0.05)*smooth((life-age)/0.43)
                let tilt=0.42+0.58*abs(cos(phase+age*spin))
                out.ice.append(SnowSprite(p,fragmentRadius*size*scale,a+age*spin,1,alpha,tilt,j%8==0 ? 2:0))
            }
        }
        if t<0.42 {
            out.ice.append(SnowSprite(impact,radius*(1.6+2.5*t),0,1,exp(-6*t)*smooth((0.42-t)/0.14),1,1))
        }
        return out
    }

    // Use exactly the same distance mapping as a live palm. Demonstrate
    // unwinding past the pickup gate and extending again without a reset.
    static func preview(_ time:Double)->SnowArt {
        let t=Float(time.truncatingRemainder(dividingBy:7.2))
        let root=V(1090,276),r:Float=148
        if t<1.7 {
            let span=0.64*smooth(t/0.72)-0.16*smooth((t-0.83)/0.24)+0.52*smooth((t-1.07)/0.48)
            let ray=V(0,-r*span)
            return .draw(root+ray,root-ray,2*r/fullSpan)
        }
        // Pause partway through the turn, then fully retract after lock.
        let reach=1.30*smooth((t-1.7)/0.52)+2.82*smooth((t-2.48)/0.63)
                  - 3.89*smooth((t-3.19)/0.97)+6.83*smooth((t-4.24)/1.06)
        let seed=SnowSprite(root,r,-Float.pi/2)
        if t<2.48 && reach<=SnowTrail.start {return SnowArt(ice:[seed])}
        var trail=SnowTrail(seed,entry:V(-r,0),bodyX:640,viewport:V(1280,720))
        if t>=3.19 {trail.updateLock(-4.12*r)}
        let finish=SnowTrail.endPull*smooth((t-5.30)/0.20)
        let row=trail.pull(-(reach+finish)*r)
        return t<5.55 ? row:row.shatter(t-5.55)
    }
}

// Two perspective-projected circular arcs meet in front of the torso.
// The same normalized depth drives foreshortening and the projected dip.
// Each side has its own horizontal radius so an off-center person can
// stay at the front while the first center remains pinned.
struct SnowSurface {
    let base:V
    let radius:Float
    let sign:Float
    let length:Float
    let orbit:SIMD4<Float> // torso fraction, curvature, width, projected depth
    let slope:Float
    static let maxLength:Float=17
    static let pullScale:Float=0.61

    static func reach(_ length:Float)->Float {
        length<=1 ? length:1+(length-1)*pullScale
    }
    // Solve the whole arc once, when Sweep becomes Chain. The total length
    // always ends on a tip. It is independent of the current reveal distance.
    init(_ seed:SnowSprite,entry:V,bodyX:Float?,viewport:V?) {
        base=seed.center;radius=seed.radius
        let direction:Float=entry.x<0 ? -1:1
        sign=direction
        let roomX=viewport.map{direction>0 ? $0.x-seed.center.x:seed.center.x}
        let span=roomX.map{$0/seed.radius-0.32} ?? Self.reach(9)
        let width=min(Self.reach(Self.maxLength),max(1.85,span))
        let links=max(1,((width-1)/(2*Self.pullScale)).rounded())
        length=min(Self.maxLength,1+2*links)
        let wrap=smooth((length-1)/4.6)
        let pivot=bodyX.map{($0-seed.center.x)*direction/(width*seed.radius)} ?? 0.5
        let middle=0.5+wrap*min(0.16,max(-0.16,pivot-0.5))
        // Limit the effect of an off-center pickup on the far end of a long arc.
        let tilt=wrap*min(0.09,max(-0.09,entry.y/max(1,abs(entry.x))))
        slope=tilt
        let room=viewport.map{max(0,($0.y-seed.center.y)/seed.radius-0.68-width*max(0,tilt))} ?? width
        orbit=SIMD4(middle,0.405*smooth((length-0.92)/2.8),width,min(room,width*0.165*wrap))
    }
    // Invert the monotone projected X coordinate. In either direction a
    // given hand position exposes exactly the same portion of the strip.
    func reveal(_ displacement:Float)->Float {
        let x=sign*displacement/radius
        if x<=0 {return 0}
        if x>=orbit.z {return length}
        var lo:Float=0,hi=length
        for _ in 0..<21 {
            let mid=(lo+hi)*0.5
            if column(mid).x<x {lo=mid} else {hi=mid}
        }
        return (lo+hi)*0.5
    }
    init(_ first:SnowSprite) {
        base=first.center;radius=first.radius;sign=first.surface.x
        length=first.surface.w;orbit=first.orbit;slope=first.surface.y
    }
    // Project a column of the strip. Continue along the end tangents for
    // overhanging tips so the mesh never folds back through itself.
    func column(_ s:Float)->SIMD3<Float> {
        let u=s/length-orbit.x,side=u<0 ? orbit.x:1-orbit.x
        let t=abs(u)/side,v=min(1,t),k=orbit.y
        let f=(1+k)/(1+k*v*v),extra=(t-v)/(1+k)
        let x=v*f+extra*(1-k),depth=v*v*f+2*extra
        let dx=orbit.z*(orbit.x+(u<0 ? -side:side)*x)
        return SIMD3(dx,dx*slope+orbit.w*(1-depth),orbit.z/length*f*(1+0.18*k*v*v))
    }
    func screen(_ s:Float)->V {
        if s==0 {return base}
        let c=column(s)
        return base+V(sign*c.x,c.y)*radius
    }
    func place(_ original:SnowSprite,_ s:Float)->SnowSprite {
        var sprite=original
        sprite.pose.lowHalf=screen(s)
        sprite.surface=SIMD4(sign,slope,s,length)
        sprite.orbit=orbit
        sprite.style.z=column(s).z
        return sprite
    }
}

struct SnowTrail {
    let surface:SnowSurface
    let flakes:[SnowSprite]
    static let start:Float=0.90
    static let finish:Float=2.25
    let turnEnd:Float
    // Branches start just before this axis is full and finish exactly
    // when the following axis reaches its far tip, in either direction.
    static let sideStart:Float=0.82
    // Use part of the 0.32-radius screen margin for the last flake.
    // Its axis stays pinned to the final tip throughout the extra pull.
    static let endPull:Float=0.24
    private(set) var locked=false
    private let arcAngle:Float
    private let turnAngle:Float

    init(_ first:SnowSprite,entry:V,bodyX:Float?=nil,viewport:V?=nil) {
        let arc=SnowSurface(first,entry:entry,bodyX:bodyX,viewport:viewport)
        surface=arc
        // Leave room to finish on short arcs close to the viewport edge.
        turnEnd=min(Self.finish,arc.orbit.z-0.16)
        // Match the nearest of six equivalent orientations to the rotation
        // of the local projected basis, including the left-sweep reflection.
        let tip=arc.column(1)
        arcAngle=atan2(tip.y,tip.x+arc.column(0).z)
        turnAngle=(arc.sign*first.pose.w-arcAngle).remainder(dividingBy:Float.pi/3)
        var row=[arc.place(first,0)]
        for index in 1...Int(arc.length/2) {
            let sprite=SnowSprite(first.center,first.radius,angleOf(V(arc.sign,0)),1,1,1,-1)
            row.append(arc.place(sprite,2*Float(index)))
        }
        flakes=row
    }

    // Signed travel, not accumulated path length. Only a complete turn
    // latches: a pause or short reversal before that is fully reversible.
    fileprivate mutating func updateLock(_ displacement:Float) {
        if surface.sign*displacement>=surface.radius*turnEnd {locked=true}
    }
    mutating func pull(_ displacement:Float)->SnowArt {
        updateLock(displacement)
        let span=surface.sign*displacement/surface.radius
        let u=locked ? 1:clip((span-Self.start)/(turnEnd-Self.start))
        return frame(displacement,progress:u)
    }
    func frame(_ displacement:Float,progress u:Float=1)->SnowArt {
        // Separate rotation and scale from the projected bend. Scale leads
        // slightly so the flake turns into depth without a straight squash.
        var first=flakes[0]
        var shift=V.zero
        if u<1 {
            let turn=smooth(u)
            let lead=0.44*turn*(1-turn)
            let bend=turn-lead
            let size=1+(first.style.z-1)*(turn+lead)
            let residual=turnAngle*(1-turn)
            let angle=arcAngle+residual
            let spoke=V(cos(angle),sin(angle))*size
            first.handoff=SIMD4(spoke.x,spoke.y,1-bend,residual)
            // Match the vertex shader at the shared tip, including the
            // reflection for a leftward sweep.
            let tip=surface.column(1)
            let rotated=V(tip.x*cos(residual)-tip.y*sin(residual),
                          tip.x*sin(residual)+tip.y*cos(residual))*(size/first.style.z)
            let offset=mix(spoke,rotated,bend)-V(tip.x,tip.y)
            shift=V(surface.sign*offset.x,offset.y)*first.radius
            first.style.z=size
        }
        let pull=displacement-shift.x
        let reveal=surface.reveal(pull)
        var art=SnowArt(ice:[first])
        if u==0 {return art}
        for var sprite in flakes.dropFirst() {
            let travel=(reveal-sprite.surface.z+1)*0.5
            guard travel>0.00001 else {break}
            sprite.style.x=travel>0.99999 ? 1:travel
            let axis=SnowArt.opening(sprite.style.x)
            // The final tip has no successor. Map the short end pull to
            // the same progress range without moving the finished axis.
            let last=sprite.surface.z+1==surface.length
            let next=last
                ? max(0,(surface.sign*pull/surface.radius-surface.orbit.z)/Self.endPull)
                : max(0,travel-1)
            let uSide=clip((sprite.style.x+next-Self.sideStart)/(2-Self.sideStart))
            // Counter the shader's fast initial reach. Snap at the same
            // tolerance as the successor's axis after arc inversion.
            let sides:Float=next>0.99999 ? 1:uSide*(0.72+0.28*uSide)
            sprite.handoff=SIMD4(axis.fade,axis.growth,0,sides)
            if u<1 {
                sprite.pose.lowHalf+=shift
                sprite.style.y*=smooth(u/0.40)
            }
            art.ice.append(sprite)
        }
        return art
    }
}

// Stabilize the displayed coordinates only. A fast vertical pull should
// not turn off horizontal damping, or change any gesture confidence.
private struct SnowAxis {
    private var time:Double?
    private var value:Float=0,previous:Float=0,speed:Float=0
    mutating func track(_ sample:Float,_ t:Double,_ unit:Float)->Float {
        let dt=Float(t-(time ?? t))
        defer {time=t;previous=sample}
        guard dt>0,dt<0.10 else {value=sample;speed=0;return value}
        let delta=sample-previous,error=sample-value
        // Keep a signed speed estimate so alternating jitter cancels.
        // Large pulls and reversals bypass smoothing in the current frame.
        let scale=max(1,unit)
        let velocity=delta/(scale*max(0.008,dt))
        speed+=(max(-5,min(5,velocity))-speed)*(1-exp(-dt*24))
        let offset=abs(error)/scale
        // A fast pull can end abruptly. Do not carry its speed into
        // tiny fluctuations at the stopping point.
        let moving=speed*delta>0 ? smooth((abs(speed)-0.55)/2.3):0
        let follow=max(smooth((offset-0.022)/0.075),moving*smooth((offset-0.016)/0.032))
        if follow>=1 || abs(error)<0.001*scale {value=sample}
        else {value+=error*(1-(1-follow)*exp(-dt*13.5))}
        return value
    }
}

private struct SnowEndpoint {
    private var x=SnowAxis(),y=SnowAxis()
    mutating func track(_ point:V,_ t:Double,_ unit:Float)->V {
        V(x.track(point.x,t,unit),y.track(point.y,t,unit))
    }
}

// A side-on grip narrows the measured palm and can hide the index
// behind the thumb. Compare that pose to the same hand when open.
private struct SnowGrip {
    private var openWidth:Float=0,openReach:Float=0
    private var lastOpen:Double?
    private var start:Double?
    private var samples=0
    mutating func interrupt() {start=nil;samples=0}
    mutating func closed(_ h:Hand,_ t:Double)->Bool {
        let p=h.p,center=h.palm,w=h.width
        if h.closed==0 && h.gap>0.90 {
            // Motion blur can briefly label a closing hand as open.
            // Do not replace a fresh reference with a collapsed palm.
            if w>=openWidth*0.80 || t-(lastOpen ?? t)>0.25 {
                openWidth=w;openReach=distance(p[8],h.wrist);lastOpen=t
            }
            return false
        }
        let recent=lastOpen.map{t-$0<0.65} ?? false
        let scale=recent ? max(w,min(1.65*w,openWidth)):w
        // The thumb can lie across the index knuckle instead of the
        // palm center. Never accept a loose thumb pointing away.
        let tucked=h.gap<0.85 && distance(p[4],center)<0.78*w
        let across=distance(p[4],p[5])<0.62*scale && distance(p[4],p[8])<0.80*scale
        guard tucked || across else {return false}
        func curled(_ i:Int)->Bool {
            distance(p[i],center)<0.82*scale &&
            distance(p[i],h.wrist)+0.085*w<distance(p[i-2],h.wrist)
        }
        guard curled(12),curled(16),curled(20) else {return false}
        if curled(8) {
            let total=distance(p[8],center)+distance(p[12],center)+distance(p[16],center)+distance(p[20],center)
            return total<4*0.58*scale
        }
        // A hidden index may be reported as straight. Require the open
        // hand to have contracted, with the index shortened and pinned
        // to the thumb. An extended index or a simple pinch cannot pass.
        return recent && w<0.86*openWidth && across &&
            distance(p[8],p[4])<0.36*scale && distance(p[8],p[5])<0.65*scale &&
            distance(p[8],h.wrist)<0.66*openReach
    }
    mutating func confirmed(_ candidate:Bool,_ t:Double)->Bool {
        guard candidate else {interrupt();return false}
        if start==nil {start=t}
        samples+=1
        return samples>=3 && t-(start ?? t)>=0.050
    }
}

struct SnowSequence {
    private(set) var phase=SnowPhase.pinch
    private(set) var art=SnowArt()
    private var origin=V.zero,radius:Float=0,unit:Float=1
    private var born:Double=0,since:Double?,lastSeen:Double?
    private(set) var control=SnowPalm()
    private var trail:SnowTrail?
    private(set) var lastPull:Float=0
    private var shoulderX:Float?
    private var frozen=SnowArt()
    private var contacts:DrawContacts?
    private var firstTip=SnowEndpoint(),secondTip=SnowEndpoint(),pullAxis=SnowAxis()
    private mutating func draw(_ a:V,_ b:V,_ t:Double) {
        let p=firstTip.track(a,t,unit),q=secondTip.track(b,t,unit)
        art = .draw(p,q,unit)
    }
    private mutating func reveal(_ dx:Float,_ t:Double) {
        lastPull=pullAxis.track(dx,t,unit)
        if let row=trail?.pull(lastPull) {art=row}
    }
    private var grip=SnowGrip()
    private mutating func bridgeDraw(_ tips:[Hand],_ t:Double,_ frame:CVPixelBuffer?) {
        guard let (a,b)=contacts?.bridge(tips,t,frame) else {return}
        // Only a confirmed pair can enter Bloom or refresh the timeout.
        draw(a,b,t)
    }
    var requiresPair:Bool {phase == .pinch || phase == .draw}
    private mutating func held(_ yes:Bool,_ t:Double,_ duration:Double)->Bool {
        if !yes {since=nil;return false}
        if since==nil {since=t}
        return t-(since ?? t)>=duration
    }
    mutating func step(_ hands:[Hand],_ tips:[Hand],_ t:Double,bodyX:Float?=nil,viewport:V?=nil,frame:CVPixelBuffer?=nil) {
        if phase == .burst {
            art=frozen.shatter(Float(t-born))
            if t-born>=1.55 {self=SnowSequence()}
            return
        }
        let dt=t-(lastSeen ?? t)
        if dt>0.14 {since=nil}
        if phase != .chain && phase != .sweep && hands.count<(requiresPair ? 2:1) {
            since=nil
            if phase == .draw && hands.count==1 {bridgeDraw(tips,t,frame)}
            if dt>(requiresPair ? 0.4:2.4) {self=SnowSequence()}
            return
        }
        lastSeen=t
        if phase == .pinch {
            guard held(max(hands[0].gap,hands[1].gap)<0.56,t,0.075) else {return}
            unit=(hands[0].width+hands[1].width)*0.5
            phase = .draw;since=nil
        }
        if phase == .draw || phase == .bloom {
            let gap=max(hands[0].gap,hands.last!.gap)
            if phase == .draw {
                if held(gap>1,t,0.25) {self=SnowSequence();return}
                if gap>0.76 {
                    if gap<=1 && min(hands[0].gap,hands[1].gap)<=0.76 {bridgeDraw(tips,t,frame)}
                    return
                }
            }
            // A confirmed re-pinch can still reverse a completed draw.
            if hands.count==2 && gap<=0.76 {
                draw(tips[0].pinch,tips[1].pinch,t)
                guard let flake=art.ice.first,flake.style.x>=1 else {
                    contacts=DrawContacts(tips,t,frame,contacts)
                    phase = .draw;since=nil
                    return
                }
                phase = .bloom;since=nil;contacts=nil
                origin=flake.center;radius=flake.radius
            }
            // With the other hand lowered, a relaxed thumb can sit close
            // to the index finger even though the palm is clearly open.
            guard phase == .bloom else {since=nil;return}
            let open=hands.filter{$0.closed<=1 && $0.gap>(hands.count==1 ? 0.50:0.68) &&
                distance($0.palm,origin)<radius*0.72}
            guard let h=open.min(by:{distance($0.palm,origin)<distance($1.palm,origin)}) else {since=nil;return}
            if held(true,t,0.085) {
                phase = .sweep;since=nil
                control.catchHand(h,t);unit=h.width
                shoulderX=bodyX
            }
            return
        }
        // Optical recovery only moves the reveal on an already locked arc.
        // Keep the real landmark timestamp for timeouts and reacquisition.
        guard let h=control.follow(hands,t,gap:dt,unit:unit,frame:frame,locked:trail?.locked==true) else {
            lastSeen=t-dt;since=nil;grip.interrupt()
            if control.bridging {
                reveal(control.position.x-origin.x,t)
            }
            if dt>2.4 {self=SnowSequence()}
            return
        }
        let delta=control.position-origin
        if phase == .sweep {
            let outside=abs(delta.x)>SnowTrail.start*radius
            let aiming=outside && h.closed<=1 && abs(delta.y)<abs(delta.x)
            guard held(aiming,t,0.045) || (aiming && abs(delta.x)>1.12*radius) else {return}
            guard let first=art.ice.first else {return}
            trail=SnowTrail(first,entry:delta,bodyX:shoulderX,viewport:viewport)
            phase = .chain;since=nil
        }
        guard phase == .chain else {return}
        let ready=trail?.locked==true && art.ice.count>1 && art.ice[1].style.x>=0.5
        let armed=ready && !control.moving
        // Never count a gap in observations as time spent making a fist.
        if dt>0.075 {grip.interrupt()}
        let fist=grip.closed(h,t)
        if grip.confirmed(armed && fist,t) {
            phase = .burst;born=t;since=nil;frozen=art
            art=frozen.shatter(0)
        } else if !fist {
            reveal(delta.x,t)
        }
    }
}
